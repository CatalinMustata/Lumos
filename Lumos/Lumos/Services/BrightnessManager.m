//
//  BrightnessManager.m
//  Lumos
//
//  Created by Catalin Mustata on 09/04/2018.
//  Copyright © 2018 BearSoft. All rights reserved.
//

#import <AppKit/AppKit.h>

#import "BrightnessManager.h"

#define BRIGHTNESS_STEP 10

@interface BrightnessManager()

@property (nonatomic, strong) DisplayManager *displayManager;

@end

@implementation BrightnessManager

- (void)setDisplayManager:(DisplayManager *)displayManager {
    _displayManager = displayManager;
}

- (void)setBrightnessTo:(int)value {
    NSArray<HardwareDisplay *> *allDisplays = [self.displayManager getDisplays];

    for (HardwareDisplay *display in allDisplays) {
        if (display.controlEnabled) {
            [display setBrightnessTo:value];
        }
    }
}

- (void)increaseBrightness {
    NSArray<HardwareDisplay *> *allDisplays = [self.displayManager getDisplays];

    for (HardwareDisplay *display in allDisplays) {
        if (display.controlEnabled) {
            [display changeBrightnessBy:BRIGHTNESS_STEP];
        }
    }
}

- (void)decreaseBrightness {
    NSArray<HardwareDisplay *> *allDisplays = [self.displayManager getDisplays];

    for (HardwareDisplay *display in allDisplays) {
        if (display.controlEnabled) {
            [display changeBrightnessBy:-BRIGHTNESS_STEP];
        }
    }
}

- (HardwareDisplay *)controlledDisplayUnderCursor {
    NSPoint mouse = NSEvent.mouseLocation;
    NSScreen *target = nil;
    for (NSScreen *screen in NSScreen.screens) {
        if (NSMouseInRect(mouse, screen.frame, NO)) { target = screen; break; }
    }
    if (!target) return nil;

    CGDirectDisplayID displayID = [target.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    for (HardwareDisplay *display in [self.displayManager getDisplays]) {
        if (display.displayID == displayID && display.controlEnabled) return display;
    }
    return nil;
}

- (float)stepDisplay:(HardwareDisplay *)display up:(BOOL)up fine:(BOOL)fine {
    [display refreshBrightnessIfStale];

    float max = display.maxBrightness;
    float step = 100.0f / 16.0f / (fine ? 4.0f : 1.0f);
    float current = display.currentBrightness * 100.0f / max;

    // A full step from where we are. (Snapping to a 6.25 grid first made presses near a grid point move only 1-2 units.)
    float target = current + (up ? step : -step);
    if (target > 100) target = 100;
    if (target < 0) target = 0;

    // Monitors with a small range (or rounding) could map the target to the current value; always move one unit.
    int raw = (int)lroundf(target * max / 100.0f);
    if (up && raw <= display.currentBrightness && display.currentBrightness < max) raw = display.currentBrightness + 1;
    if (!up && raw >= display.currentBrightness && display.currentBrightness > 0) raw = display.currentBrightness - 1;

    [display setBrightnessTo:raw];
    return raw * 100.0f / max;
}

#pragma mark DisplayManagerDelegate

- (void)displayManager:(DisplayManager *)manager didTrackBrightnessChangeTo:(UInt8)newValue {
    NSLog(@"Setting external display brightness to %u", newValue);
    [self setBrightnessTo:newValue];
}

@end
