//
//  OSDPresenter.m
//  Lumos
//

#import <dlfcn.h>
#import <objc/message.h>

#import "OSDPresenter.h"

// `defaults write <bundle id> UseCustomHUD -bool YES` forces Lumos' own HUD on older macOS
// versions too (macOS 26+ always uses it).
static NSString * const kUseCustomHUDDefaultsKey = @"UseCustomHUD";

static const int kOSDChicletCount = 16;
static const long kOSDImageBrightness = 1;
static const unsigned int kOSDPriority = 0x1F4;
static const unsigned int kOSDFadeMilliseconds = 1000;

#pragma mark - Custom HUD

@interface LumosHUDBarView : NSView
@property (nonatomic, assign) float fraction;
@end

@implementation LumosHUDBarView

- (void)drawRect:(NSRect)dirtyRect {
    // Classic HUD look: a row of 16 chiclets, filled ones bright, the rest dim.
    const int count = 16;
    const CGFloat gap = 2;
    CGFloat width = (self.bounds.size.width - gap * (count - 1)) / count;
    int filled = (int)lroundf(self.fraction * count);

    // Clip to a rounded rect so only the outer corners of the first and last segments are rounded.
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:3 yRadius:3] addClip];

    for (int i = 0; i < count; i++) {
        NSRect chiclet = NSMakeRect(i * (width + gap), 0, width, self.bounds.size.height);
        [(i < filled ? [NSColor colorWithWhite:1 alpha:0.95] : [NSColor colorWithWhite:1 alpha:0.2]) setFill];
        NSRectFillUsingOperation(chiclet, NSCompositingOperationSourceOver);
    }

    [NSGraphicsContext restoreGraphicsState];
}

@end

@interface LumosHUD : NSObject
@property (nonatomic, strong) NSPanel *panel;
@property (nonatomic, strong) LumosHUDBarView *bar;
@property (nonatomic, strong) NSTimer *hideTimer;
- (void)showFraction:(float)fraction onScreen:(NSScreen *)screen;
@end

@implementation LumosHUD

- (instancetype)init {
    if (self = [super init]) {
        NSRect frame = NSMakeRect(0, 0, 200, 200);
        _panel = [[NSPanel alloc] initWithContentRect:frame
                                            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
        _panel.level = NSStatusWindowLevel + 1;
        _panel.opaque = NO;
        _panel.backgroundColor = NSColor.clearColor;
        _panel.hasShadow = YES;
        _panel.ignoresMouseEvents = YES;
        _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary;

        NSVisualEffectView *background = [[NSVisualEffectView alloc] initWithFrame:frame];
        background.material = NSVisualEffectMaterialHUDWindow;
        background.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        background.state = NSVisualEffectStateActive;
        background.wantsLayer = YES;
        background.layer.cornerRadius = 18;
        background.layer.masksToBounds = YES;
        background.alphaValue = 0.82; // glassier: let more of the screen show through
        _panel.contentView = background;

        NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(40, 58, 120, 120)];
        if (@available(macOS 11.0, *)) {
            icon.image = [NSImage imageWithSystemSymbolName:@"sun.max.fill" accessibilityDescription:@"Brightness"];
            icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:120 weight:NSFontWeightLight];
        }
        icon.imageScaling = NSImageScaleProportionallyUpOrDown;
        icon.imageAlignment = NSImageAlignCenter; // centered between the bar and the top edge
        icon.contentTintColor = NSColor.whiteColor;
        [background addSubview:icon];

        _bar = [[LumosHUDBarView alloc] initWithFrame:NSMakeRect(20, 28, 160, 7.5)];
        [background addSubview:_bar];
    }
    return self;
}

- (void)showFraction:(float)fraction onScreen:(NSScreen *)screen {
    self.bar.fraction = fraction;
    self.bar.needsDisplay = YES;

    NSRect visible = (screen ?: NSScreen.mainScreen).frame;
    NSRect frame = self.panel.frame;
    frame.origin.x = NSMidX(visible) - frame.size.width / 2;
    frame.origin.y = NSMinY(visible) + visible.size.height * 0.14; // about where Xcode's "Build Succeeded" HUD sits
    [self.panel setFrame:frame display:YES];

    [self.hideTimer invalidate];
    self.panel.alphaValue = 1;
    [self.panel orderFrontRegardless];

    self.hideTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:NO block:^(NSTimer *timer) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 0.3;
            self.panel.animator.alphaValue = 0;
        } completionHandler:^{
            if (self.panel.alphaValue == 0) [self.panel orderOut:nil];
        }];
    }];
}

@end

#pragma mark - Presenter

@implementation OSDPresenter

+ (BOOL)showNativeBrightness:(float)percent onDisplayID:(CGDirectDisplayID)displayID {
    static Class osdManagerClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/OSD.framework/OSD", RTLD_LAZY);
        if (handle) osdManagerClass = NSClassFromString(@"OSDManager");
    });
    if (!osdManagerClass) return NO;

    SEL sharedSel = NSSelectorFromString(@"sharedManager");
    SEL showSel = NSSelectorFromString(@"showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:");
    if (![osdManagerClass respondsToSelector:sharedSel]) return NO;

    id manager = ((id (*)(id, SEL))objc_msgSend)(osdManagerClass, sharedSel);
    if (!manager || ![manager respondsToSelector:showSel]) return NO;

    unsigned int filled = (unsigned int)lroundf(percent / 100.0f * kOSDChicletCount);
    ((void (*)(id, SEL, long, unsigned int, unsigned int, unsigned int, unsigned int, unsigned int, BOOL))objc_msgSend)(
        manager, showSel, kOSDImageBrightness, displayID, kOSDPriority, kOSDFadeMilliseconds, filled, (unsigned int)kOSDChicletCount, NO);
    return YES;
}

+ (NSScreen *)screenForDisplayID:(CGDirectDisplayID)displayID {
    for (NSScreen *screen in NSScreen.screens) {
        if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == displayID) return screen;
    }
    return nil;
}

+ (void)showBrightness:(float)percent onDisplayID:(CGDirectDisplayID)displayID {
    // On macOS 26+ OSDManager accepts the call and draws nothing, and there's no other public or
    // private way to make the system HUD appear for an external display, so use our own there.
    BOOL nativeHUDWorks = ![NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){26, 0, 0}];
    if (nativeHUDWorks
        && ![NSUserDefaults.standardUserDefaults boolForKey:kUseCustomHUDDefaultsKey]
        && [self showNativeBrightness:percent onDisplayID:displayID]) {
        return;
    }

    static LumosHUD *hud;
    if (!hud) hud = [[LumosHUD alloc] init];
    [hud showFraction:percent / 100.0f onScreen:[self screenForDisplayID:displayID]];
}

@end
