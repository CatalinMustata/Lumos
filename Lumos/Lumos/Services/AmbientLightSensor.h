//
//  AmbientLightSensor.h
//  Lumos
//
//  Reads ambient light from the hwlightsensed ESP32-C3 + TCS34725 board over USB serial.
//  Protocol: newline-delimited JSON, see hwlightsensed/lightsensed/docs/PLAN.md.
//

#import <Foundation/Foundation.h>

@interface AmbientLightSensor : NSObject

/// Starts looking for /dev/cu.usbmodem* and keeps reconnecting if the board is unplugged.
- (void)start;
- (void)stop;

/// YES when the sensor board is plugged in (an Espressif USB-Serial-JTAG device, VID 303A / PID 1001, exposes a serial port), even before its first sample.
@property (nonatomic, readonly) BOOL isDevicePresent;

/// YES when a sample arrived within the last few seconds.
@property (atomic, readonly) BOOL hasFreshReading;
@property (atomic, readonly) float lux;
@property (atomic, readonly) float colorTemperature;

/// Smoothed, perceptually mapped display brightness for the current light, 0-100.
- (UInt8)targetBrightness;

@end
