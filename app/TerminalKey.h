#import <UIKit/UIKit.h>

// Sends ValueChanged for each keystroke, or when a modifier changes state.
@interface TerminalKey : UIControl

+ (instancetype)symbol:(NSString *)symbol label:(NSString *)label;
+ (instancetype)pair:(NSString *)primary alternate:(NSString *)alternate;
+ (instancetype)arrowPad;

@property (nonatomic) BOOL repeats;
@property (nonatomic, readonly) BOOL repeating;
@property (nonatomic) UIKeyModifierFlags modifier;
@property (nonatomic, readonly) NSString *value;
- (UIKeyModifierFlags)takeModifier;
- (void)reset;

@end
