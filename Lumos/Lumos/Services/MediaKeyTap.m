//
//  MediaKeyTap.m
//  Lumos
//

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <IOKit/hidsystem/IOLLEvent.h>
#import <IOKit/hidsystem/ev_keymap.h>

#import "MediaKeyTap.h"

// Brightness keys arrive as NSSystemDefined events with this subtype.
static const int16_t kSystemDefinedAuxControlSubtype = 8;

@interface MediaKeyTap()

@property (nonatomic, assign) CFMachPortRef tap;
@property (nonatomic, assign) CFRunLoopSourceRef runLoopSource;
@property (nonatomic, strong) NSTimer *watchdog;

- (CGEventRef)handleEvent:(CGEventRef)cgEvent type:(CGEventType)type;

@end

static CGEventRef tapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    MediaKeyTap *tap = (__bridge MediaKeyTap *)refcon;
    return [tap handleEvent:event type:type];
}

@implementation MediaKeyTap

- (void)dealloc {
    [self stop];
}

- (BOOL)isRunning {
    return self.tap != NULL;
}

- (BOOL)start {
    if (self.tap) return YES;

    // Listen-only tap: it observes events but can never block or delay them, so a bug or a
    // revoked permission can't freeze the system's input. Needs Accessibility access
    // (AppDelegate asks for it at launch).
    if (!AXIsProcessTrusted()) {
        NSLog(@"W: Accessibility access missing, media key tap not started");
        return NO;
    }

    CGEventMask mask = CGEventMaskBit(NX_SYSDEFINED);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                                         mask, tapCallback, (__bridge void *)self);
    if (!tap) {
        NSLog(@"W: could not create the media key event tap (Accessibility access missing?)");
        return NO;
    }

    self.tap = tap;
    self.runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), self.runLoopSource, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);

    // Drop the tap as soon as access is revoked.
    __weak typeof(self) weakSelf = self;
    self.watchdog = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        if (!AXIsProcessTrusted()) [weakSelf stop];
    }];

    return YES;
}

- (void)stop {
    [self.watchdog invalidate];
    self.watchdog = nil;
    if (self.runLoopSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), self.runLoopSource, kCFRunLoopCommonModes);
        CFRelease(self.runLoopSource);
        self.runLoopSource = NULL;
    }
    if (self.tap) {
        CGEventTapEnable(self.tap, false);
        CFRelease(self.tap);
        self.tap = NULL;
    }
}

- (CGEventRef)handleEvent:(CGEventRef)cgEvent type:(CGEventType)type {
    // macOS disables slow or "untrusted" taps; turn it back on.
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (type == kCGEventTapDisabledByUserInput || !AXIsProcessTrusted()) {
            // Access was revoked: remove the tap (outside this callback) instead of re-enabling it.
            dispatch_async(dispatch_get_main_queue(), ^{ [self stop]; });
        } else if (self.tap) {
            CGEventTapEnable(self.tap, true);
        }
        return cgEvent;
    }

    if (type != NX_SYSDEFINED) return cgEvent;

    if (!AXIsProcessTrusted()) return cgEvent;

    NSEvent *event = [NSEvent eventWithCGEvent:cgEvent];
    if (event.type != NSEventTypeSystemDefined || event.subtype != kSystemDefinedAuxControlSubtype) {
        return cgEvent;
    }

    NSInteger data = event.data1;
    int keyCode = (int)((data & 0xFFFF0000) >> 16);
    int keyFlags = (int)(data & 0x0000FFFF);
    BOOL keyDown = (((keyFlags & 0xFF00) >> 8) == 0xA);

    if (keyCode != NX_KEYTYPE_BRIGHTNESS_UP && keyCode != NX_KEYTYPE_BRIGHTNESS_DOWN) {
        return cgEvent;
    }

    if (!keyDown) return cgEvent;

    NSEventModifierFlags flags = event.modifierFlags;
    BOOL fine = (flags & NSEventModifierFlagShift) && (flags & NSEventModifierFlagOption);

    if (self.handler) self.handler(keyCode == NX_KEYTYPE_BRIGHTNESS_UP, fine);

    return cgEvent; // listen-only: the return value is ignored
}

@end
