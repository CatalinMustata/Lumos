//
//  BrightnessManager.h
//  Lumos
//
//  Created by Catalin Mustata on 09/04/2018.
//  Copyright © 2018 BearSoft. All rights reserved.
//

#import <Foundation/Foundation.h>

#import "DisplayManager.h"

@interface BrightnessManager : NSObject<DisplayManagerDelegate>

- (void)setDisplayManager:(DisplayManager *)displayManager;

- (void)increaseBrightness;
- (void)decreaseBrightness;

- (void)setBrightnessTo:(int)value;

/// The enabled external display the mouse cursor is on, or nil (built-in screen, uncontrolled display).
- (HardwareDisplay *)controlledDisplayUnderCursor;

/// Steps one display like the system brightness keys do (1/16 steps, quarter steps when `fine`).
/// Returns the new level, 0-100.
- (float)stepDisplay:(HardwareDisplay *)display up:(BOOL)up fine:(BOOL)fine;

@end
