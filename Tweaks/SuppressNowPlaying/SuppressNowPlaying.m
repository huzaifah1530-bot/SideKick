//
//  SuppressNowPlaying.m
//
//  A small library SideKick injects into an app when "Hide from Now Playing" is on.
//  It stops the app publishing Now Playing metadata, so iOS drops it from the lock screen
//  and the Dynamic Island. Audio playback itself is untouched; only the system media
//  surface and its remote controls go away. Needs device testing.
//
//  Built for iOS by scripts in CI. Loaded at launch via an LC_LOAD_DYLIB command that
//  SideKick's Mach-O injector adds to the app's main executable.
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Replace -[MPNowPlayingInfoCenter setNowPlayingInfo:] with a no-op so the app can never
// publish what it is playing. Without metadata, iOS shows no Now Playing card for the app.
__attribute__((constructor))
static void SKSuppressNowPlayingInit(void)
{
    @autoreleasepool {
        Class center = NSClassFromString(@"MPNowPlayingInfoCenter");
        if (center == Nil) { return; }

        SEL selector = NSSelectorFromString(@"setNowPlayingInfo:");
        Method method = class_getInstanceMethod(center, selector);
        if (method == NULL) { return; }

        IMP noop = imp_implementationWithBlock(^(id _self, NSDictionary *info) {
            (void)_self;
            (void)info;
            // Intentionally does nothing: the app's Now Playing updates are dropped.
        });
        method_setImplementation(method, noop);
    }
}
