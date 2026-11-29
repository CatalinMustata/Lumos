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
@property (nonatomic, strong) MediaKeyTap *mediaKeyTap;

@property (nonatomic, strong) DisplayManager *displayManager;
@property (nonatomic, strong) ShortcutManager *shortcutManager;
@property (nonatomic, strong) BrightnessManager *brightnessManager;

@end

static NSString * const kEnabledDisplaysDefaultsKey = @"EnabledDisplayIdentifiers";
static NSString * const kBrightnessKeysDefaultsKey = @"BrightnessKeysEnabled";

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

    [self.barMenu addItem:[[NSMenuItem alloc] initWithTitle:@"Enable Auto Mode" action:@selector(toggleAutoMode) keyEquivalent:@""]];

    NSMenuItem *trueToneItem = [[NSMenuItem alloc] initWithTitle:@"True Tone (needs light sensor)" action:@selector(toggleTrueTone:) keyEquivalent:@""];
    trueToneItem.state = [[NSUserDefaults standardUserDefaults] boolForKey:DisplayManagerTrueToneDefaultsKey] ? NSControlStateValueOn : NSControlStateValueOff;
    [self.barMenu addItem:trueToneItem];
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

    // A manual change would be overwritten by the next auto mode poll.
    if (self.displayManager.isAutoModeOn) {
        [self toggleAutoMode];
    }

    float level = [self.brightnessManager stepDisplay:display up:up fine:fine];
    [OSDPresenter showBrightness:level onDisplayID:display.displayID];
    return YES;
}

// Retry when the menu opens, so granting Accessibility access takes effect without a relaunch.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self updateBrightnessKeyTap];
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
    if (self.displayManager.isAutoModeOn) {
        [self.displayManager stopAutoTrackingMode];
        [self.barMenu.itemArray.firstObject setTitle:@"Enable Auto Mode"];
    } else {
        if ([self.displayManager startAutoTrackingMode]) {
            [self.barMenu.itemArray.firstObject setTitle:@"Disable Auto Mode"];
        }
    }

}

- (void)increaseBrightness {
    NSLog(@"Increasing brightness");
    [self.brightnessManager increaseBrightness];

}

- (void)decreaseBrightness {
    NSLog(@"Decrease brightness");
    [self.brightnessManager decreaseBrightness];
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
