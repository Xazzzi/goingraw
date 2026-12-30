#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

#include <signal.h>
#include <unistd.h>

#include "mirror_internal.h"

@interface GrMirrorDelegate : NSObject <NSWindowDelegate, NSApplicationDelegate>
@property gr_mirror* mirror;
@end

struct MirrorWindow {
    NSWindow* ns;
    GrMirrorDelegate* delegate;
    id<NSObject> activity;
    NSSize size;
};

static void createWindow(gr_mirror* m) {
    m->window = new MirrorWindow{};
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    m->window->delegate = [GrMirrorDelegate new];
    m->window->delegate.mirror = m;
    NSApp.delegate = m->window->delegate;
    [NSApp finishLaunching];
    // macOS slows down an app whose window is covered, and the headset's frames with it
    m->window->activity = [NSProcessInfo.processInfo
        beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                          reason:@"Streaming to the headset"];

    m->window->ns = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 648, 720)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                          NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    m->window->ns.releasedWhenClosed = NO;
    m->window->ns.title = @"goingraw: left eye";
    m->window->ns.delegate = m->window->delegate;
    CALayer* layer = [CALayer layer];
    layer.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
    layer.contentsGravity = kCAGravityResizeAspect;
    m->window->ns.contentView.layer = layer;
    m->window->ns.contentView.wantsLayer = YES;
    [m->window->ns center];
}

static void updateVisible(gr_mirror* m) {
    m->visible = m->wanted && (m->window->ns.occlusionState & NSWindowOcclusionStateVisible);
}

static void applyWanted(gr_mirror* m) {
    if (!m->window && !m->wanted) return;
    if (!m->window) createWindow(m);
    if (m->wanted) {
        // not activated, so that Ctrl-C still reaches the terminal
        [m->window->ns orderFrontRegardless];
    } else {
        [m->window->ns orderOut:nil];
    }
    updateVisible(m);
}

@implementation GrMirrorDelegate
- (BOOL)windowShouldClose:(NSWindow*)window {
    self.mirror->wanted = false;
    applyWanted(self.mirror);
    return NO;
}
- (void)windowDidChangeOcclusionState:(NSNotification*)note { updateVisible(self.mirror); }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)app {
    // ends as Ctrl-C does
    kill(getpid(), SIGINT);
    return NSTerminateCancel;
}
@end

static void showPicture(gr_mirror* m, const EyePicture& picture) {
    const auto [pixels, pitch, width, height] = picture;
    if (m->window->size.width != width || m->window->size.height != height) {
        m->window->size = NSMakeSize(width, height);
        const CGFloat shown = m->window->ns.contentView.bounds.size.height;
        m->window->ns.contentAspectRatio = m->window->size;
        [m->window->ns setContentSize:NSMakeSize(shown * width / height, shown)];
    }
    NSData* data = [NSData dataWithBytes:pixels length:pitch * height];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(width, height, 8, 32, pitch, space,
                                     CGBitmapInfo(kCGImageAlphaNoneSkipFirst) | kCGBitmapByteOrder32Little, provider,
                                     nullptr, false, kCGRenderingIntentDefault);
    [CATransaction begin];
    CATransaction.disableActions = YES;
    m->window->ns.contentView.layer.contents = (__bridge id)image;
    [CATransaction commit];
    CGImageRelease(image);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
}

gr_mirror* gr_mirror_create(void) { return new gr_mirror; }

void gr_mirror_run(gr_mirror* m) {
    while (!m->stopped) {
        @autoreleasepool {
            // no app, and no Dock icon, before the window is first wanted
            if (!m->window) {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1e9, true);
                continue;
            }
            NSEvent* event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                untilDate:NSDate.distantFuture
                                                   inMode:NSDefaultRunLoopMode
                                                  dequeue:YES];
            if (event) [NSApp sendEvent:event];
        }
    }
}

void gr_mirror_destroy(gr_mirror* m) {
    if (m->window) {
        m->window->ns.delegate = nil;
        NSApp.delegate = nil;
        [m->window->ns close];
        [NSProcessInfo.processInfo endActivity:m->window->activity];
        delete m->window;
    }
    delete m;
}

void gr_mirror_stop(gr_mirror* m) {
    dispatch_async(dispatch_get_main_queue(), ^{
        m->stopped = true;
        if (m->window)
            [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                                location:NSZeroPoint
                                           modifierFlags:0
                                               timestamp:0
                                            windowNumber:0
                                                 context:nil
                                                 subtype:0
                                                   data1:0
                                                   data2:0]
                     atStart:YES];
    });
}

void gr_mirror_show(gr_mirror* m, int on) {
    m->wanted = on != 0;
    dispatch_async(dispatch_get_main_queue(), ^{ applyWanted(m); });
}

int gr_mirror_shown(const gr_mirror* m) { return m->wanted; }

void postPicture(gr_mirror* m, EyePicture picture, std::atomic<bool>* done) {
    dispatch_async(dispatch_get_main_queue(), ^{
        showPicture(m, picture);
        *done = true;
    });
}

void waitForPictures() { dispatch_sync(dispatch_get_main_queue(), ^{}); }
