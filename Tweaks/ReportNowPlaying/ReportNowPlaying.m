//
//  ReportNowPlaying.m
//
//  A small library SideKick injects into an app when "Redirect Now Playing taps here" is on.
//  Whenever the app reports what it is playing, this writes a note (the app's bundle id, a URL
//  scheme to reopen it, and the time) to the shared keychain. Apps signed with the same
//  single-App-ID certificate share a default keychain group, so the matching SideKick copy can
//  read the note when a Dynamic Island tap opens SideKick instead of the app, and reopen the app.
//
//  Unlike SuppressNowPlaying, this calls the original setter, so the app's own Now Playing UI
//  keeps working. Built for iOS in CI. Needs device testing.
//

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/runtime.h>

static IMP gOriginalSetNowPlayingInfo = NULL;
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

static void SKWriteToGroup(NSData *data, NSString *group)
{
    NSMutableDictionary *match = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"com.sidekick.nowplaying",
        (__bridge id)kSecAttrAccount: @"current",
    } mutableCopy];
    if (group != nil) { match[(__bridge id)kSecAttrAccessGroup] = group; }
    SecItemDelete((__bridge CFDictionaryRef)match);
    NSMutableDictionary *add = [match mutableCopy];
    add[(__bridge id)kSecValueData] = data;
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    SecItemAdd((__bridge CFDictionaryRef)add, NULL);
}

static void SKWriteNowPlayingNote(void)
{
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (now - gLastWrite < 3.0) { return; }   // Playback updates are frequent; throttle writes.
    gLastWrite = now;

    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    NSString *scheme = SKPreferredURLScheme();
    if (bundleID.length == 0 || scheme.length == 0) { return; }

    NSDictionary *note = @{ @"b": bundleID, @"s": scheme, @"t": @(now) };
    NSData *data = [NSJSONSerialization dataWithJSONObject:note options:0 error:NULL];
    if (data == nil) { return; }

    // Write to the shared group SideKick named, and also to this app's default group. Only the
    // groups this app's signature permits will succeed; SideKick reads whichever one lands.
    SKWriteToGroup(data, SKKeychainAccessGroup());
    SKWriteToGroup(data, nil);
}

__attribute__((constructor))
static void SKReportNowPlayingInit(void)
{
    @autoreleasepool {
        Class center = NSClassFromString(@"MPNowPlayingInfoCenter");
        if (center == Nil) { return; }
        SEL selector = NSSelectorFromString(@"setNowPlayingInfo:");
        Method method = class_getInstanceMethod(center, selector);
        if (method == NULL) { return; }

        gOriginalSetNowPlayingInfo = method_getImplementation(method);
        IMP replacement = imp_implementationWithBlock(^(id _self, NSDictionary *info) {
            if (gOriginalSetNowPlayingInfo != NULL) {
                ((void (*)(id, SEL, NSDictionary *))gOriginalSetNowPlayingInfo)(_self, selector, info);
            }
            if (info.count > 0) { SKWriteNowPlayingNote(); }
        });
        method_setImplementation(method, replacement);
    }
}
