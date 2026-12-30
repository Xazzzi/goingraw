#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>
#include <string>

#include "window.h"

@interface GrDelegate : NSObject <NSWindowDelegate>
@property BOOL closed;
@end
@implementation GrDelegate
- (void)windowWillClose:(NSNotification*)note { self.closed = YES; }
@end

struct gr_window {
    NSWindow* window;
    GrDelegate* delegate;
    CAMetalLayer* layer;
};

gr_window* gr_window_create(const char* title, uint32_t width, uint32_t height) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];

        NSWindow* window = [[NSWindow alloc]
            initWithContentRect:NSMakeRect(0, 0, width, height)
                      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                        backing:NSBackingStoreBuffered
                          defer:NO];
        window.releasedWhenClosed = NO;
        window.title = @(title);

        CAMetalLayer* layer = [CAMetalLayer layer];
        layer.contentsScale = window.backingScaleFactor;
        layer.drawableSize = [window.contentView convertSizeToBacking:NSMakeSize(width, height)];
        window.contentView.layer = layer;
        window.contentView.wantsLayer = YES;

        GrDelegate* delegate = [GrDelegate new];
        window.delegate = delegate;
        [window center];
        [window makeKeyAndOrderFront:nil];
        [NSApp activate];

        return new gr_window{window, delegate, layer};
    }
}

int gr_window_poll(gr_window* w) {
    @autoreleasepool {
        while (NSEvent* event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                   untilDate:nil
                                                      inMode:NSDefaultRunLoopMode
                                                     dequeue:YES])
            [NSApp sendEvent:event];
        return !w->delegate.closed;
    }
}

void gr_window_destroy(gr_window* w) {
    [w->window close];
    delete w;
}

void* gr_window_layer(gr_window* w) { return (__bridge void*)w->layer; }

const char* gr_app_resources(void) {
    static const std::string path = []() -> std::string {
        NSString* res = NSBundle.mainBundle.resourcePath;
        const char* rep = res ? res.fileSystemRepresentation : nullptr;
        return rep ? std::string(rep) : std::string();
    }();
    return path.c_str();
}
