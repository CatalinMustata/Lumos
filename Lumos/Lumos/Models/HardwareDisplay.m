//
//  HardwareDisplay.m
//  Lumos
//
//  Created by Catalin Mustata on 07/04/2018.
//  Copyright © 2018 BearSoft. All rights reserved.
//
#import <CoreGraphics/CGDisplayConfiguration.h>
#import "HardwareDisplay.h"

#import "DDC.h"

// A cached brightness older than this is re-read, in case the monitor was changed by its own buttons.
#define SYNC_INTERVAL 5.0
// How long an "is the monitor on our input?" answer is reused.
#define INPUT_CHECK_INTERVAL 3.0
static NSString * const kOwnInputDefaultsKey = @"DisplayOwnInputSource"; // identifier -> VCP 0x60 value

@interface HardwareDisplay()

@property (nonatomic, assign) CGDirectDisplayID displayID;
@property (nonatomic, strong) dispatch_queue_t ddcQueue;
@property (nonatomic, assign) BOOL writeScheduled;
@property (atomic, strong) NSDate *lastSync;
/// What the monitor is currently set to; trails currentBrightness while a transition runs.
@property (nonatomic, assign) UInt8 hardwareBrightness;
@property (nonatomic, copy) NSString *EDIDserial;
@property (nonatomic, strong) NSDate *lastInputCheck;
@property (nonatomic, assign) BOOL cachedOnOwnInput;

@property (nonatomic, assign, readwrite) UInt8 maxBrightness;
@property (nonatomic, assign, readwrite) UInt8 currentBrightness;

@end

@implementation HardwareDisplay

- (instancetype)initWithDisplayID:(CGDirectDisplayID)displayID size:(NSSize)size highDPI:(BOOL)highDPI rotation:(int)rotation {
    if (self = [super init]) {
        _displayID = displayID;
        _ddcQueue = dispatch_queue_create("com.bearsoft.lumos.ddc", DISPATCH_QUEUE_SERIAL);
        _size = size;
        _isHighDPI = highDPI;
        _rotation = rotation;
        _identifier = [NSString stringWithFormat:@"%u-%u-%u",
                       CGDisplayVendorNumber(displayID),
                       CGDisplayModelNumber(displayID),
                       CGDisplaySerialNumber(displayID)];

        [self queryForHWDetails];

        if (_name.length == 0) {
            _name = [NSString stringWithFormat:@"Display %u", displayID];
        }
    }

    return self;
}

- (void)changeBrightnessBy:(int)value {
    [self refreshBrightnessIfStale];
    [self setBrightnessTo:self.currentBrightness + value];
}

- (void)refreshBrightnessIfStale {
    // Never blocks the caller (a DDC read can take a long time, or fail slowly). The caller keeps
    // working from the cached value and the next key press sees the refreshed one.
    if (self.lastSync && -[self.lastSync timeIntervalSinceNow] < SYNC_INTERVAL) return;

    self.lastSync = [NSDate date]; // claim the slot, so key repeats and failed reads don't queue more reads
    dispatch_async(self.ddcQueue, ^{
        [self readBrightness];
    });
}

// `currentBrightness` is the requested value and changes right away. A background worker walks the
// monitor towards it in shrinking steps (gradual transition, like MonitorControl) and, because it
// always aims at the latest request, held keys never queue up slow DDC writes.
- (void)setBrightnessTo:(int)targetValue {
    if (self.isAutoManaged && self.currentBrightness == targetValue) return;

    if (targetValue > self.maxBrightness) targetValue = self.maxBrightness;
    if (targetValue < 0) targetValue = 0;

    @synchronized (self) {
        self.currentBrightness = targetValue;
        if (self.writeScheduled) return;
        self.writeScheduled = YES;
    }

    dispatch_async(self.ddcQueue, ^{
        for (;;) {
            int target;
            @synchronized (self) {
                target = self.currentBrightness;
                if (target == self.hardwareBrightness) {
                    self.writeScheduled = NO;
                    break;
                }
            }

            if (![self isOnOwnInput]) {
                // The monitor is showing another computer: don't touch its brightness. Forget the request
                // so it isn't silently applied later.
                @synchronized (self) {
                    self.currentBrightness = self.hardwareBrightness;
                    self.writeScheduled = NO;
                }
                break;
            }

            int distance = target - self.hardwareBrightness;
            int stepSize = MAX(1, abs(distance) / 3);
            struct DDCWriteCommand writeCommand;
            writeCommand.control_id = BRIGHTNESS;
            writeCommand.new_value = self.hardwareBrightness + (distance > 0 ? stepSize : -stepSize);

            NSLog(@"D: setting VCP control #%u => %u", writeCommand.control_id, writeCommand.new_value);
            if (!DDCWrite(self.displayID, &writeCommand)){
                NSLog(@"E: Failed to send DDC command!");
            }
            self.hardwareBrightness = writeCommand.new_value;
            self.lastSync = [NSDate date];
        }
    });
}

- (BOOL)isOnOwnInput {
    @synchronized (self) {
        if (self.lastInputCheck && -[self.lastInputCheck timeIntervalSinceNow] < INPUT_CHECK_INTERVAL) return self.cachedOnOwnInput;
    }

    BOOL ours = YES; // unknown (the monitor doesn't answer) counts as ours, so nothing regresses
    if (CGDisplayIsAsleep(self.displayID)) {
        ours = NO;
    } else {
        struct DDCReadCommand read = { 0 };
        read.control_id = INPUT_SOURCE;
        if (DDCRead(self.displayID, &read)) {
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            NSMutableDictionary *known = [[defaults dictionaryForKey:kOwnInputDefaultsKey] mutableCopy] ?: [NSMutableDictionary dictionary];
            NSNumber *own = known[self.identifier];
            if (!own) { // first time we see this monitor: whatever it shows now is ours
                known[self.identifier] = @(read.current_value);
                [defaults setObject:known forKey:kOwnInputDefaultsKey];
                NSLog(@"I: %@ is on input %#x, remembering it as this Mac's", self.name, read.current_value);
            } else {
                ours = own.unsignedCharValue == read.current_value;
                if (!ours) NSLog(@"I: %@ shows input %#x, not ours (%#x): leaving its DDC settings alone", self.name, read.current_value, own.unsignedCharValue);
            }
        }
    }

    @synchronized (self) {
        self.cachedOnOwnInput = ours;
        self.lastInputCheck = [NSDate date];
    }
    return ours;
}

#pragma mark - Private

// EDID text descriptors hold up to 13 ASCII bytes, ended by 0x0A and padded
// with spaces. They are not NUL-terminated, so never read them as a C string.
static NSString *EDIDString(const char *data, size_t length)
{
    size_t end = 0;
    while (end < length && data[end] != '\n' && data[end] != '\0') end++;

    NSString *temp = [[NSString alloc] initWithBytes:data length:end encoding:NSASCIIStringEncoding];
    return [temp stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

- (void)queryForHWDetails {
    struct EDID edid = {};
    if (EDIDTest(self.displayID, &edid)) {
        size_t descriptorCount = sizeof(edid.descriptors) / sizeof(edid.descriptors[0]);
        for (union descriptor *des = edid.descriptors; des < edid.descriptors + descriptorCount; des++) {
            switch (des->text.type)
            {
                case 0xFF:
                    NSLog(@"I: got edid.serial: %@", EDIDString(des->text.data, sizeof(des->text.data)));
                    break;
                case 0xFC: {
                    NSString *edidName = EDIDString(des->text.data, sizeof(des->text.data));
                    if (edidName.length > 0) _name = edidName;
                    NSLog(@"I: got edid.name: %@", _name);
                    break;
                }
            }
        }
    } else {
        NSLog(@"W: could not read EDID, trying DDC anyway");
    }

    // Read brightness even when the EDID read failed: on Apple Silicon the EDID
    // EEPROM is not always reachable over I2C while DDC/CI still works.
    [self readBrightness];
}

- (void)readBrightness {
    struct DDCReadCommand readCommand = { 0 };
    readCommand.control_id = BRIGHTNESS;
    NSLog(@"D: querying VCP control: #%u =?", readCommand.control_id);

    if (DDCRead(self.displayID, &readCommand)) {
        @synchronized (self) {
            // Don't override a request that is still being applied.
            if (self.currentBrightness == self.hardwareBrightness) {
                self.currentBrightness = readCommand.current_value;
            }
            self.hardwareBrightness = readCommand.current_value;
        }
        self.lastSync = [NSDate date];
    } else {
        NSLog(@"Failed to read current brightness");
    }

    // GUESS: most monitors use 0-100. Without this, a failed read leaves the max
    // at 0 and every later write is clamped to 0, which turns the screen dark.
    if (readCommand.max_value > 0) {
        self.maxBrightness = readCommand.max_value;
    } else if (self.maxBrightness == 0) {
        self.maxBrightness = 100;
    }
}

@end
