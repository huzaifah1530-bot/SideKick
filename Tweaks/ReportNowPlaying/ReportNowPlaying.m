//
//  ReportNowPlaying.m
//
//  A small library SideKick injects into an app when "Reopen This App from SideKick" is on.
//  While the app is playing, this writes a note (the app's bundle id, a URL scheme to reopen
//  it, and the time) to the shared keychain. Apps signed with the same single-App-ID
//  certificate share that application-identifier access group, so the matching SideKick copy
//  can read the note when a Now Playing tap opens SideKick instead of the app.
//
//  iOS tells SideKick nothing about such a tap, so the note's freshness is what stands in for
//  "this app is playing right now": it is refreshed on a timer while playing and deleted as
//  soon as playback stops.
//
//  Unlike SuppressNowPlaying, this calls the original setter, so the app's own Now Playing UI
//  keeps working. Built for iOS in CI. Needs device testing.
//

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static const NSTimeInterval kRefreshInterval = 10.0;

static IMP gOriginalSetNowPlayingInfo = NULL;
static SEL gSetSelector = NULL;
static BOOL gInstalled = NO;
static BOOL gPlaying = NO;
static NSTimeInterval gLastWrite = 0;

// The shared keychain access group SideKick wrote into the bundle at signing time. All apps
// signed with the same single-App-ID profile share this group (their application-identifier),
// which is the only group SideKick and the app both reach.
static NSString *SKKeychainAccessGroup(void)
{
    NSURL *url = [[NSBundle mainBundle] URLForResource:@"SideKickNowPlaying" withExtension:@"plist"];
    if (url == nil) { return nil; }
    NSDictionary *config = [NSDictionary dictionaryWithContentsOfURL:url];
    NSString *group = config[@"keychainGroup"];
    return [group isKindOfClass:[NSString class]] && group.length > 0 ? group : nil;
}

static NSString *SKPreferredURLScheme(void)
{
    NSArray *types = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleURLTypes"];
    if (![types isKindOfClass:[NSArray class]]) { return nil; }
    for (NSDictionary *type in types) {
        if (![type isKindOfClass:[NSDictionary class]]) { continue; }
        NSArray *schemes = type[@"CFBundleURLSchemes"];
        if ([schemes isKindOfClass:[NSArray class]]) {
            for (NSString *scheme in schemes) {
                // Skip the routing scheme SideKick adds to every app it signs.
                if ([scheme isKindOfClass:[NSString class]] && scheme.length > 0 &&
                    ![scheme hasPrefix:@"sidestore"] && ![scheme hasPrefix:@"sidekick"]) {
                    return scheme;
                }
            }
        }
    }
    return nil;
}

static NSMutableDictionary *SKQueryForGroup(NSString *group)
{
    NSMutableDictionary *query = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.sidekick.nowplaying",
        (__bridge id)kSecAttrAccount: @"current",
    } mutableCopy];
    if (group != nil) { query[(__bridge id)kSecAttrAccessGroup] = group; }
    return query;
}

static void SKWriteToGroup(NSData *data, NSString *group)
{
    NSMutableDictionary *query = SKQueryForGroup(group);
    SecItemDelete((__bridge CFDictionaryRef)query);
    NSMutableDictionary *add = [query mutableCopy];
    add[(__bridge id)kSecValueData] = data;
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    SecItemAdd((__bridge CFDictionaryRef)add, NULL);
}

static void SKDeleteFromGroup(NSString *group)
{
    SecItemDelete((__bridge CFDictionaryRef)SKQueryForGroup(group));
}

/// Writes the note while playing, or removes it so SideKick stops offering a stopped app.
/// Written to the named group and this app's default group; only groups the app's signature
/// permits will succeed, and SideKick reads whichever one lands.
static void SKPublish(BOOL playing, BOOL force)
{
    if (!playing) {
        SKDeleteFromGroup(SKKeychainAccessGroup());
        SKDeleteFromGroup(nil);
        gLastWrite = 0;
        return;
    }

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    // Playback updates are frequent; throttle unless the timer is refreshing the note.
    if (!force && now - gLastWrite < 3.0) { return; }
    gLastWrite = now;

    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    NSString *scheme = SKPreferredURLScheme();
    if (bundleID.length == 0 || scheme.length == 0) { return; }

    NSDictionary *note = @{ @"b": bundleID, @"s": scheme, @"t": @(now) };
    NSData *data = [NSJSONSerialization dataWithJSONObject:note options:0 error:NULL];
    if (data == nil) { return; }

    SKWriteToGroup(data, SKKeychainAccessGroup());
    SKWriteToGroup(data, nil);
}

/// MPNowPlayingInfoPropertyPlaybackRate, resolved at runtime because MediaPlayer isn't linked.
static NSString *SKPlaybackRateKey(void)
{
    static NSString *key = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *symbol = dlsym(RTLD_DEFAULT, "MPNowPlayingInfoPropertyPlaybackRate");
        if (symbol != NULL) { key = *(NSString *__unsafe_unretained *)symbol; }
    });
    return key;
}

static BOOL SKIsPlaying(NSDictionary *info)
{
    if (![info isKindOfClass:[NSDictionary class]] || info.count == 0) { return NO; }
    NSString *key = SKPlaybackRateKey();
    id rate = key != nil ? info[key] : nil;
    if ([rate respondsToSelector:@selector(doubleValue)]) { return [rate doubleValue] != 0.0; }
    // Without the rate, any published metadata counts as playing.
    return YES;
}

/// Keeps the note's timestamp current while playing, so SideKick can treat a fresh note as
/// "playing right now" rather than guessing from a long staleness window.
static void SKStartRefreshTimer(void)
{
    static dispatch_source_t timer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRefreshInterval * NSEC_PER_SEC)),
                                  (uint64_t)(kRefreshInterval * NSEC_PER_SEC),
                                  (uint64_t)(2 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(timer, ^{
            @autoreleasepool { SKPublish(gPlaying, YES); }
        });
        dispatch_resume(timer);
    });
}

static Class SKNowPlayingInfoCenterClass(void)
{
    Class center = NSClassFromString(@"MPNowPlayingInfoCenter");
    if (center != Nil) { return center; }
    dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY);
    return NSClassFromString(@"MPNowPlayingInfoCenter");
}

static BOOL SKInstallHook(void)
{
    if (gInstalled) { return YES; }
    Class center = SKNowPlayingInfoCenterClass();
    if (center == Nil) { return NO; }

    SEL selector = NSSelectorFromString(@"setNowPlayingInfo:");
    Method method = class_getInstanceMethod(center, selector);
    if (method == NULL) { return NO; }

    gSetSelector = selector;
    gOriginalSetNowPlayingInfo = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^(id _self, NSDictionary *info) {
        if (gOriginalSetNowPlayingInfo != NULL) {
            ((void (*)(id, SEL, NSDictionary *))gOriginalSetNowPlayingInfo)(_self, gSetSelector, info);
        }
        @autoreleasepool {
            gPlaying = SKIsPlaying(info);
            SKPublish(gPlaying, NO);
        }
    });
    method_setImplementation(method, replacement);
    gInstalled = YES;
    SKStartRefreshTimer();
    return YES;
}

__attribute__((constructor))
static void SKReportNowPlayingInit(void)
{
    @autoreleasepool {
        if (SKInstallHook()) { return; }
        // MediaPlayer.framework loads lazily, usually after launch; retry once the app is up.
        NSArray<NSString *> *names = @[@"UIApplicationDidFinishLaunchingNotification",
                                       @"UIApplicationDidBecomeActiveNotification"];
        for (NSString *name in names) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name
                                                              object:nil
                                                               queue:nil
                                                          usingBlock:^(NSNotification *note) {
                (void)note;
                SKInstallHook();
            }];
        }
    }
}
