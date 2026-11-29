//
//  WhitePointController.h
//  Lumos
//
//  "True Tone" for external displays: shifts the white point towards the ambient light colour.
//  Uses the monitor's DDC RGB gain when it has one, otherwise a CoreGraphics gamma table.
//

#import <Foundation/Foundation.h>

#import "HardwareDisplay.h"

@interface WhitePointController : NSObject

/// Feed the latest ambient colour temperature (kelvin). Applies a shift only when it moved by more than
/// the dead band and held for a couple of calls. Safe to call from any thread.
- (void)updateWithColorTemperature:(float)kelvin displays:(NSArray<HardwareDisplay *> *)displays;

/// Immediately puts every touched display back to its original white point (no fade); used on quit.
- (void)reset;

/// Fades back to neutral over a few seconds, then restores the monitors' own settings. No-op if nothing is applied.
- (void)fadeOutAndReset;

/// Manual "put my colours back": reset(), plus restore gains saved by a session that never reset them
/// (e.g. after a crash) and clear any leftover gamma table.
- (void)restoreSavedGains:(NSArray<HardwareDisplay *> *)displays;
- (void)resetAllDisplays:(NSArray<HardwareDisplay *> *)displays;

@end
