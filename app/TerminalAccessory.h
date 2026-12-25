#import <UIKit/UIKit.h>

@class TerminalView;
@class TerminalViewController;

@interface TerminalAccessory : UIInputView

- (instancetype)initWithTerminal:(TerminalView *)terminal controller:(TerminalViewController *)controller;
- (void)showSettingsBadge:(BOOL)show;
- (UIKeyModifierFlags)takeModifiers;
- (BOOL)performCommand:(NSString *)input;
- (void)reset;

@end
