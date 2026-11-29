//
//  DisplayManager.m
//  Lumos
//
//  Created by Catalin Mustata on 07/04/2018.
//  Copyright © 2018 BearSoft. All rights reserved.
//

#import "DisplayManager.h"
#import "AmbientLightSensor.h"
#import "WhitePointController.h"
#import <AppKit/AppKit.h>
#import <CoreGraphics/CGDisplayConfiguration.h>
#import <IOKit/graphics/IOGraphicsLib.h>

#define TRACKING_UPDATE_INTERVAL 2.0f

NSString * const DisplayManagerTrueToneDefaultsKey = @"TrueToneEnabled";
NSString * const DisplayManagerAutoOffsetDefaultsKey = @"AutoModeBrightnessOffset";
NSString * const DisplayManagerAutoModeDidStopNotification =@"DisplayManagerAutoModeDidStopNotification";

@interface DisplayManager()

@property (nonatomic, strong) NSMutableArray *displays;

@property (nonatomic, assign) io_service_t lidDisplay;

@property (nonatomic, assign) BOOL autoModeOn;

@property (nonatomic, strong) NSThread *trackingThread;

@property (nonatomic, strong) AmbientLightSensor *lightSensor;
@property (nonatomic, strong) WhitePointController *whitePoint;

/// Last brightness pushed to the delegate while tracking, or -1 before the first push.
@property (nonatomic, assign) int lastTrackedBrightness;
/// What the sensor (or lid) last asked for, before the user's offset; -1 until the first tick.
@property (nonatomic, assign) int lastAutoTarget;
/// Percentage points the user moved brightness away from what auto mode asked for. Persisted.
@property (nonatomic, assign) float autoOffset;

@end

@implementation DisplayManager

- (instancetype)init {
    if (self = [super init]) {
        _displays = [[NSMutableArray alloc] initWithCapacity:3]; //who has more than 3 external displays, really?
        [self getLidDisplay];
        [self getExternalDisplays];

        _autoModeOn = NO;
        _lastAutoTarget = -1;
        _autoOffset = [[NSUserDefaults standardUserDefaults] floatForKey:DisplayManagerAutoOffsetDefaultsKey];
        _lightSensor = [[AmbientLightSensor alloc] init];
        _whitePoint = [[WhitePointController alloc] init];
        [_whitePoint restoreSavedGains:_displays]; // a previous run that crashed may have left the monitors tinted
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(resetWhitePointOnQuit) name:NSApplicationWillTerminateNotification object:nil];
    }

    return self;
}

- (void)dealloc {
    IOObjectRelease(_lidDisplay);
}

- (NSArray *)getDisplays {
    return [self.displays copy];
}

#pragma mark - Audo Tracking Mode

- (void)initAutoTrackingThread {
    __weak typeof(self) weakSelf = self;
    self.trackingThread = [[NSThread alloc] initWithBlock:^{
        NSTimer *trackingTimer = [[NSTimer alloc] initWithFireDate:[NSDate date] interval:TRACKING_UPDATE_INTERVAL repeats:YES block:^(NSTimer * _Nonnull timer) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.isAutoModeOn) {
                [NSThread exit];
            }

            [strongSelf doTracking];
        }];
        [[NSRunLoop currentRunLoop] addTimer:trackingTimer forMode:NSDefaultRunLoopMode];
        [[NSRunLoop currentRunLoop] run];
    }];
}

- (void)doTracking {
    // The light sensor is the primary source; the built-in screen is only followed when there is no sensor.
    UInt8 mainDisplayBrightness;
    if (self.lightSensor.hasFreshReading) {
        mainDisplayBrightness = [self.lightSensor targetBrightness];
        [self trackWhitePoint];
    } else if (self.lightSensor.isDevicePresent) {
        return; // sensor plugged in but no reading yet (just connected or stalled): keep the current brightness
    } else if (self.lidDisplay) {
        mainDisplayBrightness = [self readLidBrightness];
    } else {
        NSLog(@"No light sensor and no lid display, turning auto mode off");
        [self stopAutoTrackingMode];
        [[NSNotificationCenter defaultCenter] postNotificationName:DisplayManagerAutoModeDidStopNotification object:self];
        return;
    }

    // The user's manual adjustments are kept as an offset on top of what the light (or the lid) asks for.
    self.lastAutoTarget = mainDisplayBrightness;
    int target = MIN(MAX((int)lroundf(mainDisplayBrightness + self.autoOffset), 0), 100);

    // Only talk to the monitors (DDC is slow) when the target actually changed.
    if (target == self.lastTrackedBrightness) return;
    self.lastTrackedBrightness = target;

    if (self.delegate) [self.delegate displayManager:self didTrackBrightnessChangeTo:(UInt8)target];
}

// True Tone: follow the room light colour. Colour is meaningless in near darkness, so ignore very low light.
- (void)trackWhitePoint {
    if (![[NSUserDefaults standardUserDefaults] boolForKey:DisplayManagerTrueToneDefaultsKey]) {
        [self.whitePoint fadeOutAndReset]; // switched off while running: fade the white point back
        return;
    }
    if (self.lightSensor.lux < 3.0f) return;
    [self.whitePoint updateWithColorTemperature:self.lightSensor.colorTemperature displays:self.displays];
}

- (BOOL)startAutoTrackingMode {
    if (!self.lidDisplay && !self.lightSensor.isDevicePresent) {
        NSLog(@"No light sensor or lid display available, cannot start auto mode");
        return NO;
    }

    self.autoModeOn = YES;
    self.lastTrackedBrightness = -1;
    self.lastAutoTarget = -1;
    for (HardwareDisplay *display in self.displays) {
        display.isAutoManaged = YES;
    }

    [self.lightSensor start];
    [self initAutoTrackingThread];
    [self.trackingThread start];

    return YES;
}

- (void)stopAutoTrackingMode {
    self.autoModeOn = NO;
    for (HardwareDisplay *display in self.displays) {
        display.isAutoManaged = NO;
    }

    self.trackingThread = nil;
    [self.whitePoint fadeOutAndReset]; // the sensor keeps running: the menu bar icon still follows it
}

- (void)userDidSetBrightness:(float)percent {
    if (!self.autoModeOn || self.lastAutoTarget < 0) return;
    self.autoOffset = percent - self.lastAutoTarget;
    [[NSUserDefaults standardUserDefaults] setFloat:self.autoOffset forKey:DisplayManagerAutoOffsetDefaultsKey];
    self.lastTrackedBrightness = (int)lroundf(percent); // the display is already there; don't write it again
}

- (BOOL)isLightSensorPresent {
    return self.lightSensor.isDevicePresent;
}

- (void)startLightSensor {
    [self.lightSensor start];
}

- (BOOL)hasAmbientReading {
    return self.lightSensor.hasFreshReading;
}

- (float)ambientLux {
    return self.lightSensor.lux;
}

- (float)ambientColorTemperature {
    return self.lightSensor.colorTemperature;
}

- (void)resetWhitePoint {
    [self.whitePoint resetAllDisplays:self.displays];
}

- (void)resetWhitePointOnQuit {
    [self.whitePoint reset];
}

- (BOOL)isAutoModeOn {
    return _autoModeOn;
}

#pragma mark Private

- (void)getLidDisplay {
    CFMutableDictionaryRef matching = IOServiceMatching("IODisplayConnect");
    _lidDisplay = IOServiceGetMatchingService(kIOMainPortDefault, matching);

    if (!_lidDisplay) {
        NSLog(@"Failed to find a MacBook lid display");
    }

    IOObjectRetain(_lidDisplay);
}

- (UInt8)readLidBrightness {
    @synchronized (self) {
        if (!self.lidDisplay) {
            return 0;
        }

        float brightness;
        IODisplayGetFloatParameter(self.lidDisplay, 0, CFSTR(kIODisplayBrightnessKey), &brightness);

        return (UInt8)(brightness * 100);
    }
}

- (void)getExternalDisplays {
    for (NSScreen *screen in NSScreen.screens)
    {
        NSDictionary *description = [screen deviceDescription];
        if ([description objectForKey:NSDeviceIsScreen]) {
            CGDirectDisplayID screenNumber = [[description objectForKey:@"NSScreenNumber"] unsignedIntValue];
            if (CGDisplayIsBuiltin(screenNumber)) continue; // ignore MacBook screens because we're only looking at external displays now

            CGSize displayPhysicalSize = CGDisplayScreenSize(screenNumber); // dspPhySz only valid if EDID present!
            BOOL highDPI = ([screen backingScaleFactor] > 1);
            int rotation = (int)CGDisplayRotation(screenNumber);

            HardwareDisplay *display = [[HardwareDisplay alloc] initWithDisplayID:screenNumber size:displayPhysicalSize highDPI:highDPI rotation:rotation];
            [_displays addObject:display];
        }
    }
}

@end
