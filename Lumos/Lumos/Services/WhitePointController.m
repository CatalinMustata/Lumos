//
//  WhitePointController.m
//  Lumos
//

#import "WhitePointController.h"

#import <CoreGraphics/CoreGraphics.h>

#import "DDC.h"

// All guesses, to be tuned/calibrated by eye and against a reference (e.g. the MacBook's True Tone).
#define CCT_MIN 1500.0f          // sensor CCT is clamped to this range before use
#define CCT_MAX 8000.0f
#define DEAD_BAND_MIRED 8.0f     // ~150 K around 4500 K; compared in mired (1e6 / K)
#define HOLD_SAMPLES 2           // a new target must be seen this many calls in a row

// DDC gains live in the monitor, so a crash would leave it tinted. The untouched gains are kept here
// (display identifier -> [r, g, b]) until they have been restored, and restored on the next launch.
static NSString * const kSavedGainsKey = @"TrueToneSavedOriginalGains";

static NSDictionary *SavedGains(void) {
    return [[NSUserDefaults standardUserDefaults] dictionaryForKey:kSavedGainsKey] ?: @{};
}

static void SaveGains(NSString *identifier, UInt8 r, UInt8 g, UInt8 b) {
    NSMutableDictionary *d = [SavedGains() mutableCopy];
    d[identifier] = @[@(r), @(g), @(b)];
    [[NSUserDefaults standardUserDefaults] setObject:d forKey:kSavedGainsKey];
}

static void ForgetGains(NSString *identifier) {
    NSMutableDictionary *d = [SavedGains() mutableCopy];
    [d removeObjectForKey:identifier];
    [[NSUserDefaults standardUserDefaults] setObject:d forKey:kSavedGainsKey];
}

typedef NS_ENUM(NSInteger, WPMethod) { WPMethodNone = 0, WPMethodDDC, WPMethodGamma };

@interface WPState : NSObject
@property (nonatomic, assign) WPMethod method;
@property (nonatomic, assign) UInt8 origR, origG, origB;
@property (nonatomic, assign) BOOL applied;
@property (nonatomic, copy) NSString *identifier;
@end
@implementation WPState
@end

@interface WhitePointController ()
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, WPState *> *states;
@property (nonatomic, assign) float appliedMired;   // 0 = nothing applied yet
@property (nonatomic, assign) float pendingMired;
@property (nonatomic, assign) int pendingCount;
@end

@implementation WhitePointController

- (instancetype)init {
    if (self = [super init]) {
        _queue = dispatch_queue_create("com.bearsoft.lumos.whitepoint", DISPATCH_QUEUE_SERIAL);
        _states = [NSMutableDictionary dictionary];
    }
    return self;
}

#pragma mark Public

- (void)updateWithColorTemperature:(float)kelvin displays:(NSArray<HardwareDisplay *> *)displays {
    if (kelvin <= 0) return;
    float mired = 1e6f / MIN(MAX(kelvin, CCT_MIN), CCT_MAX);

    dispatch_async(self.queue, ^{
        if (self.appliedMired > 0 && fabsf(mired - self.appliedMired) <= DEAD_BAND_MIRED) {
            self.pendingCount = 0; // back inside the dead band: forget any pending change
            return;
        }
        if (self.pendingCount > 0 && fabsf(mired - self.pendingMired) <= DEAD_BAND_MIRED) {
            self.pendingCount++;
        } else {
            self.pendingMired = mired;
            self.pendingCount = 1;
        }
        if (self.pendingCount < HOLD_SAMPLES) return;

        self.appliedMired = self.pendingMired;
        self.pendingCount = 0;
        float gains[3];
        [self gainsForKelvin:1e6f / self.appliedMired out:gains];
        for (HardwareDisplay *display in displays) {
            if (display.controlEnabled) [self apply:gains toDisplay:display];
        }
    });
}

- (void)reset {
    dispatch_sync(self.queue, ^{
        for (NSNumber *key in self.states) {
            WPState *s = self.states[key];
            if (!s.applied) continue;
            if (s.method == WPMethodDDC) {
                [self writeDDC:key.unsignedIntValue r:s.origR g:s.origG b:s.origB];
                ForgetGains(s.identifier);
            } else if (s.method == WPMethodGamma) {
                CGDisplayRestoreColorSyncSettings();
            }
            s.applied = NO;
        }
        self.appliedMired = 0;
        self.pendingCount = 0;
    });
}

- (void)restoreSavedGains:(NSArray<HardwareDisplay *> *)displays {
    dispatch_sync(self.queue, ^{
        // Anything a previous (crashed) session left behind: put the monitor's own gains back.
        for (HardwareDisplay *display in displays) {
            NSArray<NSNumber *> *saved = SavedGains()[display.identifier];
            if (saved.count != 3) continue;
            NSLog(@"True Tone: restoring saved RGB gains for %@", display.name);
            [self writeDDC:display.displayID r:saved[0].unsignedCharValue g:saved[1].unsignedCharValue b:saved[2].unsignedCharValue];
            ForgetGains(display.identifier);
        }
    });
}

- (void)resetAllDisplays:(NSArray<HardwareDisplay *> *)displays {
    [self reset];
    [self restoreSavedGains:displays];
    CGDisplayRestoreColorSyncSettings(); // also clears a leftover gamma table
}

#pragma mark Colour maths

// Gains that make this monitor's white follow the MacBook's True Tone, as a function of the room's colour
// temperature in mired (1e6 / K). Points come from the MacBook's ColorRampWhitePointTarget (xy converted
// to linear sRGB gains) next to this sensor's reading at the same moment:
//   ~1870 K room -> target xy (0.3359, 0.3478);  ~4790 K room -> target xy (0.3315, 0.3467).
// The 6500 K point (no shift) is an assumption. Interpolated linearly in mired, clamped at both ends.
static const float kGainTable[][4] = {
    {154.0f, 1.0f, 1.000f, 1.000f},  // 6500 K and cooler: no shift (guess)
    {214.0f, 1.0f, 0.875f, 0.770f},  // ~4700 K (measured 0.899/0.756; nudged by eye: looked too green)
    {535.0f, 1.0f, 0.890f, 0.760f},  // ~1900 K and warmer (measured 0.859/0.712; nudged by eye: looked too red)
};
#define GAIN_TABLE_N ((int)(sizeof(kGainTable) / sizeof(kGainTable[0])))

/// Per-channel multipliers (max 1.0) to apply to the monitor's own gains for a room at `kelvin`.
- (void)gainsForKelvin:(float)kelvin out:(float[3])out {
    float mired = 1e6f / kelvin;
    if (mired <= kGainTable[0][0]) {
        for (int c = 0; c < 3; c++) out[c] = kGainTable[0][1 + c];
        return;
    }
    for (int i = 1; i < GAIN_TABLE_N; i++) {
        if (mired <= kGainTable[i][0] || i == GAIN_TABLE_N - 1) {
            float t = (mired - kGainTable[i - 1][0]) / (kGainTable[i][0] - kGainTable[i - 1][0]);
            t = MIN(MAX(t, 0.0f), 1.0f);
            for (int c = 0; c < 3; c++) out[c] = kGainTable[i - 1][1 + c] + t * (kGainTable[i][1 + c] - kGainTable[i - 1][1 + c]);
            return;
        }
    }
}

#pragma mark Applying

- (void)writeDDC:(CGDirectDisplayID)displayID r:(UInt8)r g:(UInt8)g b:(UInt8)b {
    struct DDCWriteCommand w;
    w.control_id = RED_GAIN;   w.new_value = r; DDCWrite(displayID, &w);
    w.control_id = GREEN_GAIN; w.new_value = g; DDCWrite(displayID, &w);
    w.control_id = BLUE_GAIN;  w.new_value = b; DDCWrite(displayID, &w);
}

static BOOL ReadGain(CGDirectDisplayID displayID, UInt8 control, UInt8 *value) {
    struct DDCReadCommand r = { 0 };
    r.control_id = control;
    if (!DDCRead(displayID, &r) || r.max_value == 0) return NO;
    *value = r.current_value;
    return YES;
}

/// Decides once per display whether DDC RGB gain works; remembers the original gains to restore.
- (WPState *)stateFor:(HardwareDisplay *)display {
    CGDirectDisplayID displayID = display.displayID;
    WPState *s = self.states[@(displayID)];
    if (s) return s;

    s = [[WPState alloc] init];
    s.identifier = display.identifier;
    UInt8 r, g, b;
    if (ReadGain(displayID, RED_GAIN, &r) && ReadGain(displayID, GREEN_GAIN, &g) && ReadGain(displayID, BLUE_GAIN, &b)) {
        s.method = WPMethodDDC;
        // The current gains may already be tinted by a session that never reset them: prefer the saved originals.
        NSArray<NSNumber *> *saved = SavedGains()[display.identifier];
        if (saved.count == 3) {
            r = saved[0].unsignedCharValue;
            g = saved[1].unsignedCharValue;
            b = saved[2].unsignedCharValue;
        }
        s.origR = r;
        s.origG = g;
        s.origB = b;
    } else {
        s.method = WPMethodGamma;
    }
    NSLog(@"True Tone: display %u uses %@", displayID, s.method == WPMethodDDC ? @"DDC RGB gain" : @"CoreGraphics gamma");
    self.states[@(displayID)] = s;
    return s;
}

- (void)apply:(const float[3])gains toDisplay:(HardwareDisplay *)display {
    CGDirectDisplayID displayID = display.displayID;
    WPState *s = [self stateFor:display];
    NSLog(@"True Tone: %.0f K -> gains %.3f %.3f %.3f", 1e6f / self.appliedMired, gains[0], gains[1], gains[2]);

    if (s.method == WPMethodDDC) {
        if (!s.applied) SaveGains(s.identifier, s.origR, s.origG, s.origB); // until reset, in case we crash
        // Scale the monitor's own gains down from where the user had them.
        [self writeDDC:displayID r:(UInt8)lroundf(s.origR * gains[0]) g:(UInt8)lroundf(s.origG * gains[1]) b:(UInt8)lroundf(s.origB * gains[2])];
    } else {
        CGGammaValue table[3][256];
        for (int c = 0; c < 3; c++) {
            for (int i = 0; i < 256; i++) table[c][i] = (i / 255.0f) * gains[c];
        }
        CGSetDisplayTransferByTable(displayID, 256, table[0], table[1], table[2]);
    }
    s.applied = YES;
}

@end
