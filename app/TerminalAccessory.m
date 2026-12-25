#import "TerminalAccessory.h"
#import "TerminalKey.h"
#import "TerminalView.h"
#import "TerminalViewController.h"

// Let a downward flick select the second symbol without panning the strip.
// Horizontal drags must cancel key tracking, including on UIControls.
@interface KeyStrip : UIScrollView
@end

@implementation KeyStrip {
    UIView *_leading, *_trailing;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.showsHorizontalScrollIndicator = NO;
        self.delaysContentTouches = NO;
        self.directionalLockEnabled = YES;
        self.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        _leading = [UIView new];
        _trailing = [UIView new];
        for (UIView *edge in @[_leading, _trailing]) {
            edge.backgroundColor = UIColor.separatorColor;
            edge.userInteractionEnabled = NO;
            [self addSubview:edge];
        }
    }
    return self;
}

// Reveal a divider only on sides with more symbols to scroll to.
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = MAX(0, CGRectGetHeight(self.bounds) - 20);
    _leading.frame = CGRectMake(CGRectGetMinX(self.bounds), 10, 1, height);
    _trailing.frame = CGRectMake(CGRectGetMaxX(self.bounds) - 1, 10, 1, height);
    _leading.hidden = CGRectGetMinX(self.bounds) < 1;
    _trailing.hidden = CGRectGetMaxX(self.bounds) >= self.contentSize.width - 1;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (recognizer == self.panGestureRecognizer) {
        CGPoint delta = [self.panGestureRecognizer translationInView:self];
        return fabs(delta.x) > fabs(delta.y);
    }
    return [super gestureRecognizerShouldBegin:recognizer];
}

- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    return YES;
}
@end

// Layout and gestures inspired by Blink's SmarterKeys (Blink/SmarterKeys).
@implementation TerminalAccessory {
    __weak TerminalView *_terminal;
    __weak TerminalViewController *_controller;
    UIVisualEffectView *_material;
    TerminalKey *_escape, *_control, *_alt, *_pad, *_command;
    TerminalKey *_tab, *_settings, *_paste, *_hide;
    UIUserInterfaceSizeClass _widthClass;
    UIView *_badge;
    KeyStrip *_symbols, *_commands;
    NSArray<TerminalKey *> *_symbolKeys, *_commandKeys;
}

- (instancetype)initWithTerminal:(TerminalView *)terminal controller:(TerminalViewController *)controller {
    if (!(self = [super initWithFrame:CGRectMake(0, 0, 320, 44) inputViewStyle:UIInputViewStyleKeyboard]))
        return nil;
    _terminal = terminal;
    _controller = controller;
    self.allowsSelfSizing = YES;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UIView *content = self;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26, *)) {
        UIGlassEffect *glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        glass.tintColor = UIColor.systemFillColor;
        glass.interactive = YES;
        _material = [[UIVisualEffectView alloc] initWithEffect:glass];
        _material.cornerConfiguration = [UICornerConfiguration capsuleConfigurationWithMaximumRadius:16];
        [self addSubview:_material];
        content = _material.contentView;
    }
#endif
    _escape = [TerminalKey symbol:@"escape" label:@"Escape"];
    _escape.repeats = YES;
    _control = [TerminalKey symbol:@"control" label:@"Control"];
    _control.modifier = UIKeyModifierControl;
    _alt = [TerminalKey symbol:@"alt" label:@"Alt"];
    _alt.modifier = UIKeyModifierAlternate;
    _command = [TerminalKey symbol:@"command" label:@"Command"];
    _command.modifier = UIKeyModifierCommand;
    _command.accessibilityHint = @"Show settings, paste, function keys and navigation";
    _pad = [TerminalKey arrowPad];
    _hide = [TerminalKey symbol:@"keyboard.chevron.compact.down" label:@"Hide Keyboard"];
    for (TerminalKey *key in @[_escape, _control, _alt, _pad, _hide, _command]) {
        [content addSubview:key];
        [key addTarget:self action:@selector(press:) forControlEvents:UIControlEventValueChanged];
    }
    _badge = [UIView new];
    _badge.backgroundColor = UIColor.systemRedColor;
    _badge.layer.cornerRadius = 4;
    _badge.userInteractionEnabled = NO;
    [_command addSubview:_badge];

    _tab = [TerminalKey symbol:@"arrow.right.to.line.alt" label:@"Tab"];
    _tab.repeats = YES;
    _symbolKeys = @[_tab,
        [TerminalKey pair:@"`" alternate:@"~"], [TerminalKey pair:@"@" alternate:@"#"],
        [TerminalKey pair:@"$" alternate:@"^"], [TerminalKey pair:@";" alternate:@":"],
        [TerminalKey pair:@"-" alternate:@"_"], [TerminalKey pair:@"=" alternate:@"+"],
        [TerminalKey pair:@"[" alternate:@"{"], [TerminalKey pair:@"]" alternate:@"}"],
        [TerminalKey pair:@"\\" alternate:@"|"], [TerminalKey pair:@"<" alternate:@"*"],
        [TerminalKey pair:@">" alternate:@"\""], [TerminalKey pair:@"/" alternate:@"?"],
        [TerminalKey pair:@"." alternate:@"!"], [TerminalKey pair:@"," alternate:@"%"],
    ];
    _settings = [TerminalKey symbol:@"gearshape" label:@"Settings"];
    UILongPressGestureRecognizer *debug = [[UILongPressGestureRecognizer alloc] initWithTarget:controller action:@selector(showAbout:)];
    debug.minimumPressDuration = 5;
    [_settings addGestureRecognizer:debug];
    _paste = [TerminalKey symbol:@"doc.on.clipboard" label:@"Paste"];
    NSMutableArray *commands = [NSMutableArray arrayWithObjects:_settings, _paste, nil];
    for (int i = 1; i <= 6; i++)
        [commands addObject:[TerminalKey pair:[NSString stringWithFormat:@"F%d", i]
                                   alternate:[NSString stringWithFormat:@"F%d", i + 6]]];
    _commandKeys = commands;
    _symbols = [self stripWithKeys:_symbolKeys];
    _commands = [self stripWithKeys:_commandKeys];
    [content addSubview:_symbols];
    [content addSubview:_commands];
    [self updateLayer];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reset)
        name:UIApplicationWillResignActiveNotification object:nil];
    return self;
}

- (KeyStrip *)stripWithKeys:(NSArray<TerminalKey *> *)keys {
    KeyStrip *strip = [KeyStrip new];
    for (TerminalKey *key in keys) {
        [strip addSubview:key];
        [key addTarget:self action:@selector(press:) forControlEvents:UIControlEventValueChanged];
    }
    return strip;
}

- (void)showSettingsBadge:(BOOL)show {
    _badge.hidden = !show;
}

- (void)updateLayer {
    BOOL command = _command.selected;
    _commands.hidden = !command;
    _symbols.hidden = command;
    _hide.hidden = !command || self.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad;
    _pad.accessibilityLabel = command ? @"Page up, Page down, Home and End" : @"Arrow keys";
    if (command)
        [_commands setContentOffset:CGPointZero animated:NO];
    [self setNeedsLayout];
}

- (CGSize)intrinsicContentSize {
    BOOL regular = self.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular;
    return CGSizeMake(UIViewNoIntrinsicMetric, regular ? 55 : 44);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_widthClass != self.traitCollection.horizontalSizeClass) {
        _widthClass = self.traitCollection.horizontalSizeClass;
        [self invalidateIntrinsicContentSize];
    }
    UIEdgeInsets insets = self.safeAreaInsets;
    // The compact Duo reserves a side column for status items above the
    // keyboard. Match the full keyboard width below it. Keep landscape insets.
    if (_widthClass == UIUserInterfaceSizeClassCompact &&
            self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassRegular)
        insets.left = insets.right = 0;
    CGRect frame = UIEdgeInsetsInsetRect(self.bounds, insets);
    _material.frame = frame;
    if (_material)
        frame = _material.contentView.bounds;
    CGFloat width = CGRectGetWidth(frame), height = CGRectGetHeight(frame);
    if (width <= 0 || height <= 0)
        return;
    CGFloat unit = MIN(height >= 50 ? 64 : 44, width / 9);
    CGFloat wide = 1.2 * unit;
    CGFloat left = CGRectGetMinX(frame), right = CGRectGetMaxX(frame);
    CGFloat y = CGRectGetMinY(frame);
    for (TerminalKey *key in @[_escape, _control, _alt]) {
        key.frame = CGRectMake(left, y, unit, height);
        left += unit;
    }
    _command.frame = CGRectMake(right - wide, y, wide, height);
    _badge.frame = CGRectMake(wide - 14, 6, 8, 8);
    right -= wide;
    if (_command.selected) {
        _pad.frame = CGRectMake(left, y, wide, height);
        left += wide;
        if (!_hide.hidden) {
            right -= unit;
            _hide.frame = CGRectMake(right, y, unit, height);
        }
    } else {
        right -= wide;
        _pad.frame = CGRectMake(right, y, wide, height);
    }

    KeyStrip *strip = _command.selected ? _commands : _symbols;
    NSArray *keys = _command.selected ? _commandKeys : _symbolKeys;
    CGFloat available = MAX(0, right - left);
    strip.frame = CGRectMake(left, y, available, height);
    // Keep full keys visible at rest even in narrow windows.
    CGFloat count = MAX(1, MIN(keys.count, round(available / unit)));
    CGFloat keyWidth = available / count;
    CGFloat x = 0;
    for (TerminalKey *key in keys) {
        key.frame = CGRectMake(x, 0, keyWidth, height);
        x += keyWidth;
    }
    strip.contentSize = CGSizeMake(x, height);
}

- (UIKeyModifierFlags)takeModifiers {
    return [_control takeModifier] | [_alt takeModifier] | [_command takeModifier];
}

- (BOOL)performCommand:(NSString *)input {
    if ([input.lowercaseString isEqualToString:@"v"]) {
        [_terminal paste:self];
    } else if ([input.lowercaseString isEqualToString:@"c"]) {
        [_terminal copy:self];
    } else {
        for (UIKeyCommand *command in _controller.keyCommands) {
            if (command.modifierFlags == UIKeyModifierCommand && [command.input isEqualToString:input])
                return [UIApplication.sharedApplication sendAction:command.action to:_controller from:command forEvent:nil];
        }
        return NO;
    }
    return YES;
}

- (void)press:(TerminalKey *)key {
    if (key == _command) {
        [self updateLayer];
    } else if (key.modifier) {
        return;
    } else if (key == _settings) {
        [self reset];
        [_controller showAbout:key];
    } else if (key == _paste) {
        [self reset];
        [_terminal paste:key];
    } else if (key == _hide) {
        [_terminal resignFirstResponder];
    } else if (key == _pad || [_commandKeys containsObject:key]) {
        [self sendSpecialKey:key];
    } else {
        NSString *text = key == _escape ? @"\033" : key == _tab ? @"\t" : key.value;
        [_terminal insertText:text];
    }
}

- (void)sendSpecialKey:(TerminalKey *)key {
    // Keep the pad in place and the modifier active for a held direction.
    UIKeyModifierFlags flags = key.repeating ?
        ((_control.selected ? UIKeyModifierControl : 0) |
         (_alt.selected ? UIKeyModifierAlternate : 0) |
         (_command.selected ? UIKeyModifierCommand : 0)) : [self takeModifiers];
    // xterm modifier parameter: Alt adds 2, Control adds 4.
    int modifier = 1 + ((flags & UIKeyModifierAlternate) ? 2 : 0) + ((flags & UIKeyModifierControl) ? 4 : 0);
    NSString *suffix = modifier == 1 ? @"" : [NSString stringWithFormat:@";%d", modifier];
    NSString *text;
    if (key == _pad) {
        char direction = [key.value characterAtIndex:0];
        if (flags & UIKeyModifierCommand) {
            if (direction == 'A' || direction == 'B') {
                [_terminal sendText:[NSString stringWithFormat:@"\033[%d%@~", direction == 'A' ? 5 : 6, suffix]];
                return;
            }
            direction = direction == 'D' ? 'H' : 'F';
        }
        text = modifier == 1 ? [_terminal.terminal arrow:direction] :
            [NSString stringWithFormat:@"\033[1%@%c", suffix, direction];
    } else {
        NSInteger f = [[key.value substringFromIndex:1] integerValue];
        if (f < 1 || f > 12)
            return;
        if (f <= 4) {
            NSString *prefix = modifier == 1 ? @"O" : [@"[1" stringByAppendingString:suffix];
            text = [NSString stringWithFormat:@"\033%@%c", prefix, (int)('P' + f - 1)];
        } else {
            const int codes[] = {15, 17, 18, 19, 20, 21, 23, 24};
            text = [NSString stringWithFormat:@"\033[%d%@~", codes[f - 5], suffix];
        }
    }
    [_terminal sendText:text];
}

- (void)reset {
    for (TerminalKey *key in @[_control, _alt, _command, _pad, _escape, _tab])
        [key reset];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window)
        [self reset];
}

@end
