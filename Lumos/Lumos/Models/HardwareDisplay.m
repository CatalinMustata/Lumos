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

@interface HardwareDisplay()

@property (nonatomic, assign) CGDirectDisplayID displayID;
@property (nonatomic, copy) NSString *EDIDserial;

@property (nonatomic, assign) UInt8 maxBrightness;
@property (nonatomic, assign) UInt8 currentBrightness;

@end

@implementation HardwareDisplay

- (instancetype)initWithDisplayID:(CGDirectDisplayID)displayID size:(NSSize)size highDPI:(BOOL)highDPI rotation:(int)rotation {
    if (self = [super init]) {
        _displayID = displayID;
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
    struct DDCReadCommand readCommand = { 0 };
    readCommand.control_id = BRIGHTNESS;
    NSLog(@"D: querying VCP control: #%u =?", readCommand.control_id);

    if (DDCRead(self.displayID, &readCommand)) {
        self.currentBrightness = readCommand.current_value;
    } else {
        // Keep the last known value instead of jumping to 0 + step.
        NSLog(@"Failed to read current brightness, using last known %u", self.currentBrightness);
    }

    [self setBrightnessTo:self.currentBrightness + value];
}

- (void)setBrightnessTo:(int)targetValue {
    if (self.isAutoManaged && self.currentBrightness == targetValue) return;

    struct DDCWriteCommand writeCommand;
    writeCommand.control_id = BRIGHTNESS;

    if (targetValue > self.maxBrightness) targetValue = self.maxBrightness;
    if (targetValue < 0) targetValue = 0;

    writeCommand.new_value = targetValue;

    NSLog(@"D: setting VCP control #%u => %u", writeCommand.control_id, writeCommand.new_value);
    if (!DDCWrite(self.displayID, &writeCommand)){
        NSLog(@"E: Failed to send DDC command!");
    }

    self.currentBrightness = targetValue;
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
    struct DDCReadCommand readCommand = { 0 };
    readCommand.control_id = BRIGHTNESS;
    NSLog(@"D: querying VCP control: #%u =?", readCommand.control_id);

    if (!DDCRead(self.displayID, &readCommand)) {
        NSLog(@"Failed to read current brightness");
    }

    self.currentBrightness = readCommand.current_value;
    // GUESS: most monitors use 0-100. Without this, a failed read leaves the max
    // at 0 and every later write is clamped to 0, which turns the screen dark.
    self.maxBrightness = readCommand.max_value > 0 ? readCommand.max_value : 100;
}

@end
