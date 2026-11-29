//
//  DisplayManager.h
//  Lumos
//
//  Created by Catalin Mustata on 07/04/2018.
//  Copyright © 2018 BearSoft. All rights reserved.
//

#import <Foundation/Foundation.h>

#import "HardwareDisplay.h"

@class DisplayManager;

/// NSUserDefaults bool: shift the external displays' white point towards the room light colour (needs the light sensor).
extern NSString * const DisplayManagerTrueToneDefaultsKey;

/// Posted when auto mode turns itself off because neither a light sensor nor a lid display is available.
extern NSString * const DisplayManagerAutoModeDidStopNotification;

@protocol DisplayManagerDelegate

- (void)displayManager:(DisplayManager *)manager didTrackBrightnessChangeTo:(UInt8)newValue;

@end

@interface DisplayManager : NSObject

@property (nonatomic, weak) id<DisplayManagerDelegate> delegate;

- (NSArray<HardwareDisplay *> *)getDisplays;

- (BOOL)startAutoTrackingMode;

- (void)stopAutoTrackingMode;

- (BOOL)isAutoModeOn;

/// Puts the monitors' colours back to normal after True Tone (also fixes leftovers from a crash).
- (void)resetWhitePoint;

@end
