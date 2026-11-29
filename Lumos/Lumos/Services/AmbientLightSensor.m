//
//  AmbientLightSensor.m
//  Lumos
//

#import "AmbientLightSensor.h"

#import <fcntl.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/serial/IOSerialKeys.h>
#import <sys/ioctl.h>
#import <termios.h>
#import <unistd.h>

// Espressif's built-in USB-Serial-JTAG (ESP32-C3/S3): VID 0x303A, PID 0x1001, "USB JTAG/serial debug unit".
// Any ESP board using it matches, which is fine: other samples are ignored unless they speak the protocol.
#define ESP_USB_VID 0x303A
#define ESP_USB_PID 0x1001

#define FRESH_WINDOW 5.0          // seconds without a sample before falling back
#define RECONNECT_INTERVAL 2.0
// Guesses, to be tuned by eye: lux at/below which the display sits at its floor, and at which it maxes out.
#define LUX_DARK 1.0f
#define LUX_BRIGHT 1000.0f
#define BRIGHTNESS_FLOOR 10.0f
#define SMOOTHING 0.3f            // EMA weight of each new target

@interface AmbientLightSensor ()
@property (atomic, assign) float lux;
@property (atomic, assign) float colorTemperature;
@property (atomic, strong) NSDate *lastSample;
@property (nonatomic, assign) float smoothed;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, strong) dispatch_queue_t queue;
@end

@implementation AmbientLightSensor

- (instancetype)init {
    if (self = [super init]) {
        _queue = dispatch_queue_create("com.bearsoft.lumos.lightsensor", DISPATCH_QUEUE_SERIAL);
        _smoothed = -1;
    }
    return self;
}

- (void)start {
    if (self.running) return;
    self.running = YES;
    dispatch_async(self.queue, ^{
        while (self.running) {
            NSString *path = [self findPort];
            if (path) [self readFrom:path];
            [NSThread sleepForTimeInterval:RECONNECT_INTERVAL];
        }
    });
}

- (void)stop {
    self.running = NO;
}

- (BOOL)isDevicePresent {
    return [self findPort] != nil;
}

- (BOOL)hasFreshReading {
    NSDate *last = self.lastSample;
    return last && -[last timeIntervalSinceNow] < FRESH_WINDOW;
}

- (UInt8)targetBrightness {
    float l = MAX(self.lux, LUX_DARK);
    float t = log10f(l / LUX_DARK) / log10f(LUX_BRIGHT / LUX_DARK);
    t = MIN(MAX(t, 0.f), 1.f);
    float target = BRIGHTNESS_FLOOR + t * (100.f - BRIGHTNESS_FLOOR);
    self.smoothed = self.smoothed < 0 ? target : self.smoothed + SMOOTHING * (target - self.smoothed);
#ifdef DEBUG
    NSLog(@"Light sensor: target brightness %.1f%% (smoothed %.1f%%)", target, self.smoothed);
#endif
    return (UInt8)lroundf(self.smoothed);
}

#pragma mark Private

/// Callout path (/dev/cu.*) of the first serial port whose USB parent is an Espressif USB-Serial-JTAG device.
- (NSString *)findPort {
    NSString *result = nil;
    io_iterator_t it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &it) != KERN_SUCCESS) return nil;

    io_object_t svc;
    while (!result && (svc = IOIteratorNext(it))) {
        NSNumber *vid = CFBridgingRelease(IORegistryEntrySearchCFProperty(svc, kIOServicePlane, CFSTR("idVendor"), kCFAllocatorDefault, kIORegistryIterateParents | kIORegistryIterateRecursively));
        NSNumber *pid = CFBridgingRelease(IORegistryEntrySearchCFProperty(svc, kIOServicePlane, CFSTR("idProduct"), kCFAllocatorDefault, kIORegistryIterateParents | kIORegistryIterateRecursively));
        if (vid.intValue == ESP_USB_VID && pid.intValue == ESP_USB_PID) {
            result = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR(kIOCalloutDeviceKey), kCFAllocatorDefault, 0));
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
    return result;
}

- (void)readFrom:(NSString *)path {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOCTTY);
    if (fd < 0) return;

    // On the ESP's USB-Serial-JTAG port the DTR/RTS lines drive reset and boot mode, so a plain open (which
    // asserts both) can reset the board or drop it into the bootloader. Release both in one call, and don't
    // let close() hang up (HUPCL) either.
    int modemLines = TIOCM_DTR | TIOCM_RTS;
    ioctl(fd, TIOCMBIC, &modemLines);

    struct termios t;
    if (tcgetattr(fd, &t) == 0) {
        cfmakeraw(&t);
        t.c_cflag &= ~HUPCL;
        cfsetspeed(&t, B115200);
        t.c_cc[VMIN] = 0;
        t.c_cc[VTIME] = 10; // read() returns after 1 s even with no data so we can notice stop/unplug
        tcsetattr(fd, TCSANOW, &t);
    }

    NSMutableData *buffer = [NSMutableData data];
    uint8_t chunk[256];
    while (self.running) {
        ssize_t n = read(fd, chunk, sizeof(chunk));
        if (n < 0) break; // device gone
        if (n == 0) {
            if (access(path.fileSystemRepresentation, F_OK) != 0) break;
            continue;
        }
        [buffer appendBytes:chunk length:n];
        for (;;) {
            NSRange nl = [buffer rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, buffer.length)];
            if (nl.location == NSNotFound) break;
            NSData *line = [buffer subdataWithRange:NSMakeRange(0, nl.location)];
            [buffer replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
            [self handleLine:line];
        }
        if (buffer.length > 4096) buffer.length = 0; // garbage, resync on next newline
    }
    close(fd);
}

- (void)handleLine:(NSData *)line {
    const char *bytes = line.bytes;
    if (line.length == 0 || bytes[0] != '{') return; // ESP_LOG output shares the port
    NSDictionary *msg = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if (![msg isKindOfClass:NSDictionary.class] || ![msg[@"type"] isEqual:@"sample"]) return;

    self.lux = [msg[@"lux"] floatValue];
    self.colorTemperature = [msg[@"cct"] floatValue];
    self.lastSample = [NSDate date];
#ifdef DEBUG
    NSLog(@"Light sensor: %.2f lux, %.0f K (rgbc %@/%@/%@/%@)", self.lux, self.colorTemperature, msg[@"r"], msg[@"g"], msg[@"b"], msg[@"c"]);
#endif
}

@end
