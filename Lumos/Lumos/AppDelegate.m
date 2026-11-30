//
//  AppDelegate.m
//  Lumos
//
//  Created by Catalin Mustata on 07/04/2018.
//  Copyright © 2018 BearSoft. All rights reserved.
//

#import "AppDelegate.h"

#import "DisplayManager.h"
#import "ShortcutManager.h"
#import "BrightnessManager.h"
#import "MediaKeyTap.h"
#import "OSDPresenter.h"

@interface AppDelegate () <NSMenuDelegate>

@property (nonatomic, strong) NSStatusItem *appStatusItem;

@property (nonatomic, strong) NSMenu *barMenu;
@property (nonatomic, strong) NSMenuItem *autoModeMenuItem;
@property (nonatomic, strong) NSMenuItem *brightnessKeysMenuItem;
@property (nonatomic, strong) NSMenuItem *trueToneMenuItem;
@property (nonatomic, copy) NSString *shownSymbol;   // menu bar symbol on screen; nil = the stock icon
@property (nonatomic, copy) NSString *pendingSymbol;
@property (nonatomic, assign) int pendingSymbolTicks;
@property (nonatomic, strong) MediaKeyTap *mediaKeyTap;
@property (nonatomic, strong) id optionKeyMonitor;       // watches Option while the menu is open
@property (nonatomic, strong) NSTimer *menuDetailsTimer; // keeps the raw values live while it's open

@property (nonatomic, strong) DisplayManager *displayManager;
@property (nonatomic, strong) ShortcutManager *shortcutManager;
@property (nonatomic, strong) BrightnessManager *brightnessManager;

@end

static NSString * const kEnabledDisplaysDefaultsKey = @"EnabledDisplayIdentifiers";
static NSString * const kBrightnessKeysDefaultsKey = @"BrightnessKeysEnabled";
static NSString * const kAutoModeDefaultsKey = @"AutoModeEnabled";

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)aNotification {

    self.appStatusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
    NSStatusBarButton *barButton = self.appStatusItem.button;

    if (!barButton) {
        NSLog(@"Could not create status bar button");
        abort();
    }

    barButton.image = [NSImage imageNamed:@"barButtonIcon"];

    [self checkAccesibility];

    self.displayManager = [[DisplayManager alloc] init];
    self.shortcutManager = [[ShortcutManager alloc] init];

    GlobalShortcut *increaseBrightness = [[GlobalShortcut alloc] initWithKey:GlobalPlusKey modifiers:(GlobalControlKey | GlobalShiftKey) handler:^{
        [self increaseBrightness];
    }];
    GlobalShortcut *decreaseBrightness = [[GlobalShortcut alloc] initWithKey:GlobalMinusKey modifiers:(GlobalControlKey | GlobalShiftKey) handler:^{
        [self decreaseBrightness];
    }];

    [self.shortcutManager registerShortcut:increaseBrightness];
    [self.shortcutManager registerShortcut:decreaseBrightness];

    [self buildMenu];

    [[NSNotificationCenter defaultCenter] addObserverForName:DisplayManagerAutoModeDidStopNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [self.barMenu.itemArray.firstObject setTitle:@"Enable Auto Mode"];
    }];

    self.brightnessManager = [[BrightnessManager alloc] init];
    [self.brightnessManager setDisplayManager:self.displayManager];
    self.displayManager.delegate = self.brightnessManager;

    self.appStatusItem.menu = self.barMenu;

    [self setUpBrightnessKeys];

    // The sensor runs even with auto mode off, so the menu bar icon can follow the light.
    [self.displayManager startLightSensor];
    [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
        [self updateStatusIcon];
    }];

    // Auto mode is sticky: pick up where the last run left off.
    if ([[NSUserDefaults standardUserDefaults] boolForKey:kAutoModeDefaultsKey] && [self.displayManager startAutoTrackingMode]) {
        [self.barMenu.itemArray.firstObject setTitle:@"Disable Auto Mode"];
    }
}

#pragma mark Menu bar icon

// Picks an SF Symbol for the light: moon for dark or dim warm light (evening), the sun for bright light,
// and in-between variations for dim, overcast, warm and hazy daylight. Bands are guesses, to tune by feel.
static NSString *SymbolForLight(float lux, float cct) {
    BOOL warm = cct > 0 && cct < 4200;
    if (lux < 5)    return @"moon.stars.fill";                      // dark
    if (lux < 60)   return warm ? @"moon.fill" : @"sun.min.fill";   // dim: warm evening lamp vs dim neutral
    if (lux < 1000) return warm ? @"sunset.fill" : @"cloud.sun.fill"; // indoors: warm light vs neutral/overcast
    if (lux < 10000) return warm ? @"sun.haze.fill" : @"sun.max";   // bright: hazy warm vs clear
    return @"sun.max.fill";                                          // direct daylight
}

- (void)updateStatusIcon {
    NSStatusBarButton *button = self.appStatusItem.button;
    if (!button) return;

    // Without fresh sensor data, show the stock icon.
    NSString *wanted = self.displayManager.hasAmbientReading
        ? SymbolForLight(self.displayManager.ambientLux, self.displayManager.ambientColorTemperature)
        : nil;
    if ((wanted == nil && self.shownSymbol == nil) || [wanted isEqualToString:self.shownSymbol]) {
        self.pendingSymbol = nil;
        return;
    }

    // Hysteresis: only switch once the new symbol has been wanted for 3 checks (~6 s) in a row.
    if ((wanted == nil && self.pendingSymbol == nil && self.pendingSymbolTicks > 0) || [wanted isEqualToString:self.pendingSymbol]) {
        self.pendingSymbolTicks++;
    } else {
        self.pendingSymbol = wanted;
        self.pendingSymbolTicks = 1;
    }
    if (self.pendingSymbolTicks < 3) return;

    NSImage *image = nil;
    if (wanted) {
        image = [NSImage imageWithSystemSymbolName:wanted accessibilityDescription:@"Ambient light"];
        image.template = YES;
    }
    if (!image) { // no sensor data, or a symbol this macOS doesn't have
        image = [NSImage imageNamed:@"barButtonIcon"];
        wanted = nil;
    }
    button.image = image;
    self.shownSymbol = wanted;
    self.pendingSymbol = nil;
    self.pendingSymbolTicks = 0;
}

#pragma mark Private

- (BOOL)checkAccesibility {
    NSDictionary *options = @{CFBridgingRelease(kAXTrustedCheckOptionPrompt): @YES};
    BOOL accessibilityEnabled = AXIsProcessTrustedWithOptions((CFDictionaryRef)options);

    return accessibilityEnabled;
}

- (void)buildMenu {
    self.barMenu = [[NSMenu alloc] init];
    self.barMenu.delegate = self;
    self.barMenu.autoenablesItems = NO; // we grey out True Tone ourselves (menuNeedsUpdate:)

    self.autoModeMenuItem = [[NSMenuItem alloc] initWithTitle:@"Enable Auto Mode" action:@selector(toggleAutoMode) keyEquivalent:@""];
    [self.barMenu addItem:self.autoModeMenuItem];

    self.trueToneMenuItem = [[NSMenuItem alloc] initWithTitle:@"True Tone" action:@selector(toggleTrueTone:) keyEquivalent:@""];
    self.trueToneMenuItem.state = [[NSUserDefaults standardUserDefaults] boolForKey:DisplayManagerTrueToneDefaultsKey] ? NSControlStateValueOn : NSControlStateValueOff;
    [self.barMenu addItem:self.trueToneMenuItem];
    [self.barMenu addItem:[[NSMenuItem alloc] initWithTitle:@"Reset Display Colours" action:@selector(resetDisplayColours) keyEquivalent:@""]];

    [self.barMenu addItem:NSMenuItem.separatorItem];
    NSMenuItem *increaseBrightnessItem = [[NSMenuItem alloc] initWithTitle:@"Increase Brightness" action:@selector(increaseBrightness) keyEquivalent:@"="];
    increaseBrightnessItem.keyEquivalentModifierMask = NSEventModifierFlagShift | NSEventModifierFlagControl;
    [self.barMenu addItem:increaseBrightnessItem];

    NSMenuItem *decreaseBrightnessItem = [[NSMenuItem alloc] initWithTitle:@"Decrease Brightness" action:@selector(decreaseBrightness) keyEquivalent:@"-"];
    decreaseBrightnessItem.keyEquivalentModifierMask = NSEventModifierFlagShift | NSEventModifierFlagControl;
    [self.barMenu addItem:decreaseBrightnessItem];

    self.brightnessKeysMenuItem = [[NSMenuItem alloc] initWithTitle:@"Use Brightness Keys" action:@selector(toggleBrightnessKeys) keyEquivalent:@""];
    [self.barMenu addItem:self.brightnessKeysMenuItem];

    [self.barMenu addItem:NSMenuItem.separatorItem];
    NSArray<HardwareDisplay *> *displays = [self.displayManager getDisplays];
    if (displays.count == 0) {
        NSMenuItem *noDisplaysItem = [[NSMenuItem alloc] initWithTitle:@"No external displays" action:nil keyEquivalent:@""];
        noDisplaysItem.enabled = NO;
        [self.barMenu addItem:noDisplaysItem];
    } else {
        NSArray<NSString *> *enabledIDs = [[NSUserDefaults standardUserDefaults] stringArrayForKey:kEnabledDisplaysDefaultsKey] ?: @[];
        for (HardwareDisplay *hwDisplay in displays) {
            hwDisplay.controlEnabled = [enabledIDs containsObject:hwDisplay.identifier];

            NSMenuItem *displayMenuItem = [[NSMenuItem alloc] initWithTitle:hwDisplay.name action:@selector(toggleDisplayControl:) keyEquivalent:@""];
            displayMenuItem.representedObject = hwDisplay;
            displayMenuItem.state = hwDisplay.controlEnabled ? NSControlStateValueOn : NSControlStateValueOff;
            [self.barMenu addItem:displayMenuItem];
        }
    }
    [self.barMenu addItem:NSMenuItem.separatorItem];
    [self.barMenu addItem:[[NSMenuItem alloc] initWithTitle:@"Quit" action:@selector(quit) keyEquivalent:@""]];
}

#pragma mark Brightness keys

- (void)setUpBrightnessKeys {
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{kBrightnessKeysDefaultsKey: @YES}];

    self.mediaKeyTap = [[MediaKeyTap alloc] init];
    __weak typeof(self) weakSelf = self;
    self.mediaKeyTap.handler = ^BOOL(BOOL up, BOOL fine) {
        return [weakSelf handleBrightnessKeyUp:up fine:fine];
    };

    [self updateBrightnessKeyTap];
}

// Starts or stops the tap to match the saved preference, and refreshes the menu item.
- (void)updateBrightnessKeyTap {
    BOOL wanted = [[NSUserDefaults standardUserDefaults] boolForKey:kBrightnessKeysDefaultsKey];

    if (wanted) {
        [self.mediaKeyTap start];
    } else {
        [self.mediaKeyTap stop];
    }

    BOOL needsAccess = wanted && !self.mediaKeyTap.isRunning;
    self.brightnessKeysMenuItem.title = needsAccess ? @"Use Brightness Keys (grant Accessibility access)" : @"Use Brightness Keys";
    self.brightnessKeysMenuItem.state = wanted ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)toggleBrightnessKeys {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    // Enabled but not running means Accessibility access is missing: take them to the settings pane.
    if ([defaults boolForKey:kBrightnessKeysDefaultsKey] && !self.mediaKeyTap.isRunning) {
        NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
        [[NSWorkspace sharedWorkspace] openURL:url];
        return;
    }

    [defaults setBool:![defaults boolForKey:kBrightnessKeysDefaultsKey] forKey:kBrightnessKeysDefaultsKey];
    [self updateBrightnessKeyTap];
}

// Returns YES when Lumos adjusted an enabled external display under the cursor.
- (BOOL)handleBrightnessKeyUp:(BOOL)up fine:(BOOL)fine {
    HardwareDisplay *display = [self.brightnessManager controlledDisplayUnderCursor];
    if (!display) return NO;

    float level = [self.brightnessManager stepDisplay:display up:up fine:fine];
    [self.displayManager userDidSetBrightness:level]; // with auto mode on, this moves the baseline
    [OSDPresenter showBrightness:level onDisplayID:display.displayID];
    return YES;
}

#pragma mark Option-key details

// While the menu is open and Option is held, the Auto Mode entry shows the raw sensor values and each
// display shows its current brightness. Updated live: on Option changes and twice a second.
- (void)menuWillOpen:(NSMenu *)menu {
    __weak typeof(self) weakSelf = self;
    self.optionKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^NSEvent *(NSEvent *event) {
        [weakSelf refreshMenuDetailsWithOption:(event.modifierFlags & NSEventModifierFlagOption) != 0];
        return event;
    }];
    self.menuDetailsTimer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        [weakSelf refreshMenuDetailsWithOption:(NSEvent.modifierFlags & NSEventModifierFlagOption) != 0];
    }];
    [[NSRunLoop currentRunLoop] addTimer:self.menuDetailsTimer forMode:NSRunLoopCommonModes]; // menus track in their own run loop mode
    [self refreshMenuDetailsWithOption:(NSEvent.modifierFlags & NSEventModifierFlagOption) != 0];
}

- (void)menuDidClose:(NSMenu *)menu {
    if (self.optionKeyMonitor) [NSEvent removeMonitor:self.optionKeyMonitor];
    self.optionKeyMonitor = nil;
    [self.menuDetailsTimer invalidate];
    self.menuDetailsTimer = nil;
    [self refreshMenuDetailsWithOption:NO];
}

- (void)refreshMenuDetailsWithOption:(BOOL)option {
    NSString *autoTitle = self.displayManager.isAutoModeOn ? @"Disable Auto Mode" : @"Enable Auto Mode";
    if (option) {
        NSString *light = self.displayManager.hasAmbientReading
            ? [NSString stringWithFormat:@"%.1f lux, %.0f K", self.displayManager.ambientLux, self.displayManager.ambientColorTemperature]
            : (self.displayManager.isLightSensorPresent ? @"no reading yet" : @"no sensor");
        float offset = self.displayManager.autoOffset;
        NSString *offsetText = (self.displayManager.isAutoModeOn && fabsf(offset) >= 0.5f) ? [NSString stringWithFormat:@", offset %+.0f%%", offset] : @"";
        autoTitle = [NSString stringWithFormat:@"%@ — %@%@", autoTitle, light, offsetText];
    }
    self.autoModeMenuItem.title = autoTitle;

    for (NSMenuItem *item in self.barMenu.itemArray) {
        HardwareDisplay *display = [item.representedObject isKindOfClass:HardwareDisplay.class] ? item.representedObject : nil;
        if (!display) continue;
        if (option) [display refreshBrightnessIfStale];
        item.title = (option && display.maxBrightness > 0)
            ? [NSString stringWithFormat:@"%@ — %ld%%", display.name, lroundf(display.currentBrightness * 100.0f / display.maxBrightness)]
            : display.name;
    }
}

// Retry when the menu opens, so granting Accessibility access takes effect without a relaunch.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self updateBrightnessKeyTap];

    // True Tone needs the light sensor: grey it out, and say why, when the board isn't plugged in.
    BOOL sensorPresent = self.displayManager.isLightSensorPresent;
    self.trueToneMenuItem.enabled = sensorPresent;
    self.trueToneMenuItem.title = sensorPresent ? @"True Tone" : @"True Tone (no sensor detected)";
}

- (void)quit {
    [NSApp terminate:self];
}

- (void)resetDisplayColours {
    [self.displayManager resetWhitePoint];
}

- (void)toggleTrueTone:(NSMenuItem *)sender {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL on = ![defaults boolForKey:DisplayManagerTrueToneDefaultsKey];
    [defaults setBool:on forKey:DisplayManagerTrueToneDefaultsKey];
    sender.state = on ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)toggleAutoMode {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (self.displayManager.isAutoModeOn) {
        [self.displayManager stopAutoTrackingMode];
        [self.barMenu.itemArray.firstObject setTitle:@"Enable Auto Mode"];
        [defaults setBool:NO forKey:kAutoModeDefaultsKey];
    } else {
        if ([self.displayManager startAutoTrackingMode]) {
            [self.barMenu.itemArray.firstObject setTitle:@"Disable Auto Mode"];
            [defaults setBool:YES forKey:kAutoModeDefaultsKey];
        }
    }

}

- (void)increaseBrightness {
    NSLog(@"Increasing brightness");
    [self.brightnessManager increaseBrightness];
    [self noteManualBrightnessChange];
}

- (void)decreaseBrightness {
    NSLog(@"Decrease brightness");
    [self.brightnessManager decreaseBrightness];
    [self noteManualBrightnessChange];
}

// With auto mode on, a manual change becomes the new baseline (read back from the first controlled display).
- (void)noteManualBrightnessChange {
    for (HardwareDisplay *display in [self.displayManager getDisplays]) {
        if (display.controlEnabled && display.maxBrightness > 0) {
            [self.displayManager userDidSetBrightness:display.currentBrightness * 100.0f / display.maxBrightness];
            return;
        }
    }
}

- (void)toggleDisplayControl:(NSMenuItem *)sender {
    if (!sender.representedObject || ![sender.representedObject isKindOfClass:[HardwareDisplay class]]) {
        return;
    }

    HardwareDisplay *display = (HardwareDisplay *)sender.representedObject;

    display.controlEnabled = !display.controlEnabled;
    [sender setState:(display.controlEnabled ? NSControlStateValueOn : NSControlStateValueOff)];

    [self saveEnabledDisplay:display];
}

// Updates the saved list for this one display only, so displays that are
// unplugged right now keep their remembered choice.
- (void)saveEnabledDisplay:(HardwareDisplay *)display {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableArray<NSString *> *enabledIDs = [[defaults stringArrayForKey:kEnabledDisplaysDefaultsKey] mutableCopy] ?: [NSMutableArray array];

    [enabledIDs removeObject:display.identifier];
    if (display.controlEnabled) {
        [enabledIDs addObject:display.identifier];
    }

    [defaults setObject:enabledIDs forKey:kEnabledDisplaysDefaultsKey];
}


@end
