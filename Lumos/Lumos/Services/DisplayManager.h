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

/// NSUserDefaults float: percentage points the user shifted brightness relative to auto mode's target.
extern NSString * const DisplayManagerAutoOffsetDefaultsKey;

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

/// Call after the user changed brightness by hand (0-100) while auto mode is on. The change becomes a
/// persistent offset on top of the sensor/lid target, so auto mode keeps tracking relative to it.
- (void)userDidSetBrightness:(float)percent;

/// YES when the light sensor board is plugged in.
- (BOOL)isLightSensorPresent;

/// Starts listening to the light sensor (idempotent); it keeps running when auto mode is off, e.g. for the menu bar icon.
- (void)startLightSensor;

/// Latest ambient readings. `hasAmbientReading` is NO when there's no sensor or its data is stale.
@property (nonatomic, readonly) BOOL hasAmbientReading;
@property (nonatomic, readonly) float ambientLux;
@property (nonatomic, readonly) float ambientColorTemperature;

/// The user's brightness offset (percentage points) on top of what auto mode asks for.
@property (nonatomic, readonly) float autoOffset;

/// Puts the monitors' colours back to normal after True Tone (also fixes leftovers from a crash).
- (void)resetWhitePoint;

@end
