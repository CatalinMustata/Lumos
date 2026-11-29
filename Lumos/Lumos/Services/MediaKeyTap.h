//
//  MediaKeyTap.h
//  Lumos
//
//  Intercepts the system brightness keys (F1/F2, Touch Bar, external keyboards).
//

#import <Foundation/Foundation.h>

/// Called on the main thread for every brightness key-down (including auto-repeat).
/// @param up    YES for brightness up, NO for brightness down.
/// @param fine  YES when Shift+Option is held (quarter steps, like macOS).
/// @return whether Lumos adjusted a display. The event is never swallowed (listen-only tap).
typedef BOOL (^MediaKeyHandler)(BOOL up, BOOL fine);

@interface MediaKeyTap : NSObject

@property (nonatomic, copy) MediaKeyHandler handler;
@property (nonatomic, assign, readonly) BOOL isRunning;

/// Returns NO if the event tap could not be created (usually missing Accessibility / Input Monitoring access).
- (BOOL)start;
- (void)stop;

@end
