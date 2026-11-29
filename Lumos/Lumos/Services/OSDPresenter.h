//
//  OSDPresenter.h
//  Lumos
//
//  Shows a brightness HUD: the native macOS one when available, otherwise Lumos' own.
//

#import <Cocoa/Cocoa.h>

@interface OSDPresenter : NSObject

/// @param percent brightness 0-100
+ (void)showBrightness:(float)percent onDisplayID:(CGDirectDisplayID)displayID;

@end
