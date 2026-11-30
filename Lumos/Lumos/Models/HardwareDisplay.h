//
//  HardwareDisplay.h
//  Lumos
//
//  Created by Catalin Mustata on 07/04/2018.
//  Copyright © 2018 BearSoft. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <CoreGraphics/CGDirectDisplay.h>

@interface HardwareDisplay : NSObject

@property (nonatomic, strong, readonly) NSString *name;
/// Stable key for this monitor (vendor-model-serial), used to remember settings across launches.
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, assign, readonly) NSSize size;
@property (nonatomic, assign, readonly) BOOL isHighDPI;
@property (nonatomic, assign, readonly) int rotation;

@property (nonatomic, assign, readonly) CGDirectDisplayID displayID;
/// Last known/requested brightness and the display's maximum, in raw DDC units.
@property (nonatomic, assign, readonly) UInt8 currentBrightness;
@property (nonatomic, assign, readonly) UInt8 maxBrightness;

@property (nonatomic, assign) BOOL controlEnabled;
@property (nonatomic, assign) BOOL isAutoManaged;

- (instancetype)initWithDisplayID:(CGDirectDisplayID)displayID size:(NSSize)size highDPI:(BOOL)highDPI rotation:(int)rotation;

- (void)changeBrightnessBy:(int)value;

- (void)setBrightnessTo:(int)value;

/// Re-reads the brightness over DDC when it's unknown or hasn't been synced for a few seconds,
/// e.g. after the user used the monitor's own buttons. Call before stepping from the cached value.
- (void)refreshBrightnessIfStale;

/// NO while the monitor is showing another computer's input (or is asleep). DDC settings such as brightness
/// and RGB gain belong to the monitor, not the input, so writing them then would change the other computer's
/// picture. Based on the monitor's input-source setting (VCP 0x60); the input it was on when Lumos first saw
/// it counts as "ours" and is remembered. Cached for a few seconds, so cheap to call. Unknown counts as ours.
- (BOOL)isOnOwnInput;

@end
