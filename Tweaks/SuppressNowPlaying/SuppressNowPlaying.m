//
//  SuppressNowPlaying.m
//
//  A small library SideKick injects into an app when "Hide from Now Playing" is on.
//  It stops the app publishing Now Playing metadata, so iOS drops it from the lock screen
//  and the Dynamic Island. Audio playback itself is untouched; only the system media
//  surface and its remote controls go away. Needs device testing.
//
//  MPNowPlayingInfoCenter lives in MediaPlayer.framework, which apps load lazily. A library
//  constructor runs long before that, so the class lookup must force the framework in and
//  retry after launch; otherwise the hook silently never installs.
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static BOOL gInstalled = NO;

static Class SKNowPlayingInfoCenterClass(void)
{
    Class center = NSClassFromString(@"MPNowPlayingInfoCenter");
    if (center != Nil) { return center; }
    dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY);
    return NSClassFromString(@"MPNowPlayingInfoCenter");
}

// Replace -[MPNowPlayingInfoCenter setNowPlayingInfo:] with a no-op so the app can never
// publish what it is playing. Without metadata, iOS shows no Now Playing card for the app.
static BOOL SKInstallHook(void)
{
    if (gInstalled) { return YES; }
    Class center = SKNowPlayingInfoCenterClass();
    if (center == Nil) { return NO; }

    SEL selector = NSSelectorFromString(@"setNowPlayingInfo:");
    Method method = class_getInstanceMethod(center, selector);
    if (method == NULL) { return NO; }

    IMP noop = imp_implementationWithBlock(^(id _self, NSDictionary *info) {
        (void)_self;
        (void)info;
        // Intentionally does nothing: the app's Now Playing updates are dropped.
    });
    method_setImplementation(method, noop);
    gInstalled = YES;
    return YES;
}

__attribute__((constructor))
static void SKSuppressNowPlayingInit(void)
{
    @autoreleasepool {
        if (SKInstallHook()) { return; }
        // Retry once the app is running, by which point MediaPlayer is normally loaded.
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
