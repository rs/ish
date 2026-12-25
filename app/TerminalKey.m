#import "TerminalKey.h"

@implementation TerminalKey {
    UIView *_highlight;
    UIImageView *_icon;
    UILabel *_primary, *_alternate;
    NSArray<UIImageView *> *_arrows;
    BOOL _verticalAxis;
    BOOL _latchOnRelease;
    CGPoint _origin;
    CGFloat _progress;
    NSTimer *_timer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitKeyboardKey;
        self.clipsToBounds = YES;
        _highlight = [UIView new];
        _highlight.layer.cornerRadius = 10;
        _highlight.layer.cornerCurve = kCACornerCurveContinuous;
        _highlight.userInteractionEnabled = NO;
        [self addSubview:_highlight];
        self.tintColor = UIColor.labelColor;
    }
    return self;
}

+ (instancetype)symbol:(NSString *)symbol label:(NSString *)label {
    TerminalKey *key = [self new];
    key.accessibilityLabel = label;
    key->_icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol]];
    key->_icon.contentMode = UIViewContentModeCenter;
    [key addSubview:key->_icon];
    return key;
}

+ (instancetype)pair:(NSString *)primary alternate:(NSString *)alternate {
    TerminalKey *key = [self new];
    key.accessibilityLabel = primary;
    key->_primary = [UILabel new];
    key->_alternate = [UILabel new];
    key->_primary.text = primary;
    key->_alternate.text = alternate;
    for (UILabel *label in @[key->_primary, key->_alternate]) {
        label.textAlignment = NSTextAlignmentCenter;
        [key addSubview:label];
    }
    __weak TerminalKey *weakKey = key;
    key.accessibilityCustomActions = @[
        [[UIAccessibilityCustomAction alloc] initWithName:alternate actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            [weakKey typeValue:alternate];
            return YES;
        }]
    ];
    return key;
}

+ (instancetype)arrowPad {
    TerminalKey *key = [self new];
    key->_verticalAxis = YES;
    key.accessibilityLabel = @"Arrow keys";
    key.accessibilityValue = @"Up and down";
    key.accessibilityHint = @"Double tap to change axis";
    key.accessibilityTraits |= UIAccessibilityTraitAdjustable;
    NSMutableArray *images = [NSMutableArray array];
    for (NSString *direction in @[@"up", @"down", @"right", @"left"]) {
        NSString *name = [NSString stringWithFormat:@"arrowtriangle.%@.fill", direction];
        UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:name]];
        image.contentMode = UIViewContentModeCenter;
        [key addSubview:image];
        [images addObject:image];
    }
    key->_arrows = images;
    return key;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    CGFloat size = h >= 50 ? 19 : 16;
    _highlight.frame = CGRectInset(self.bounds, 2, 4);
    _icon.frame = self.bounds;
    _icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:size];

    if (_primary) {
        CGFloat fontSize = h >= 50 ? 18 : 16;
        _primary.font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightMedium];
        _primary.frame = CGRectOffset(self.bounds, 0, 4 + 0.3 * h * _progress);
        _primary.alpha = 1 - _progress;
        _alternate.font = [UIFont systemFontOfSize:fontSize * (0.62 + 0.38 * _progress) weight:UIFontWeightMedium];
        _alternate.frame = CGRectOffset(self.bounds, 0, -0.26 * h * (1 - _progress));
        _alternate.alpha = 0.5 + 0.5 * _progress;
    }
    // The positions follow the terminal's A/B/C/D direction codes.
    const CGPoint centers[] = {{.5, .34}, {.5, .66}, {.76, .5}, {.24, .5}};
    for (NSUInteger i = 0; i < _arrows.count; i++) {
        UIImageView *image = _arrows[i];
        BOOL active = _value && [_value characterAtIndex:0] == 'A' + i;
        image.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:size * (active ? .85 : .65)];
        image.frame = CGRectOffset(self.bounds, w * (centers[i].x - .5), h * (centers[i].y - .5));
        image.alpha = active ? 1 : .45;
    }
}

- (void)setSelected:(BOOL)selected {
    if (self.selected == selected)
        return;
    [super setSelected:selected];
    self.tintColor = selected ? UIColor.blackColor : UIColor.labelColor;
    _highlight.backgroundColor = selected ? UIColor.whiteColor : UIColor.clearColor;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

// A tap latches for one key. Holding a modifier while typing keeps it down
// until release, even if a different finger types several keys.
- (UIKeyModifierFlags)takeModifier {
    if (!self.selected)
        return 0;
    _latchOnRelease = NO;
    if (!self.tracking)
        self.selected = NO;
    return self.modifier;
}

- (void)typeValue:(NSString *)value {
    _value = value;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)startRepeating:(NSTimeInterval)interval {
    [_timer invalidate];
    __weak TerminalKey *weakSelf = self;
    _timer = [NSTimer timerWithTimeInterval:interval repeats:YES block:^(NSTimer *timer) {
        TerminalKey *key = weakSelf;
        if (!key || !key.tracking || !key.window) {
            [timer invalidate];
            return;
        }
        key->_repeating = YES;
        [key typeValue:key.value];
    }];
    if (!_repeating)
        _timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:.5];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)trackArrows:(CGPoint)point {
    CGFloat x = point.x - CGRectGetMidX(self.bounds);
    CGFloat y = point.y - CGRectGetMidY(self.bounds);
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    NSString *direction = nil;
    if (fabs(x) >= .2 * w || fabs(y) >= .15 * h)
        direction = fabs(x) > fabs(y) ? (x > 0 ? @"C" : @"D") : (y > 0 ? @"B" : @"A");
    if (direction != _value && ![direction isEqualToString:_value]) {
        [_timer invalidate];
        _timer = nil;
        _value = direction;
        _repeating = NO;
        [self setNeedsLayout];
    }
    if (direction) {
        NSTimeInterval interval = fabs(x) > 2 * w || fabs(y) > 4 * h ? .05 :
                                  fabs(x) > .9 * w || fabs(y) > 3 * h ? .08 : .1;
        if (_timer.timeInterval != interval)
            [self startRepeating:interval];
    }
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    _origin = [touch locationInView:self];
    if (self.modifier) {
        _latchOnRelease = !self.selected;
        self.selected = YES;
    } else {
        _highlight.backgroundColor = UIColor.secondarySystemFillColor;
        if (_arrows)
            [self trackArrows:_origin];
        else if (self.repeats)
            [self startRepeating:.1];
    }
    return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    CGPoint point = [touch locationInView:self];
    if (_arrows) {
        [self trackArrows:point];
    } else if (_alternate) {
        _progress = MIN(1, MAX(0, (point.y - _origin.y) / MAX(1, CGRectGetHeight(self.bounds) - 10)));
        [self setNeedsLayout];
    }
    return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    if (self.modifier) {
        self.selected = _latchOnRelease;
    } else if (touch && (_arrows || !_repeating)) {
        [self continueTrackingWithTouch:touch withEvent:event];
        if (_arrows) {
            // The final direction on release consumes any latched modifiers.
            _repeating = NO;
            if (_value)
                [self typeValue:_value];
        } else if (_progress >= .75) {
            [self typeValue:_alternate.text];
        } else if ([self pointInside:[touch locationInView:self] withEvent:event]) {
            [self typeValue:_primary.text];
        }
    }
    [self finishTracking];
}

- (void)finishTracking {
    [_timer invalidate];
    _timer = nil;
    _repeating = NO;
    _progress = 0;
    _value = nil;
    if (!self.selected)
        _highlight.backgroundColor = UIColor.clearColor;
    [self setNeedsLayout];
}

- (void)reset {
    _latchOnRelease = NO;
    self.selected = NO;
    [self finishTracking];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event {
    [self reset];
    [super cancelTrackingWithEvent:event];
}

- (BOOL)accessibilityActivate {
    if (_arrows) {
        _verticalAxis = !_verticalAxis;
        self.accessibilityValue = _verticalAxis ? @"Up and down" : @"Left and right";
    } else if (self.modifier) {
        self.selected = !self.selected;
    } else {
        [self typeValue:_primary.text];
    }
    return YES;
}

- (void)accessibilityIncrement {
    if (_arrows)
        [self typeValue:_verticalAxis ? @"A" : @"C"];
}

- (void)accessibilityDecrement {
    if (_arrows)
        [self typeValue:_verticalAxis ? @"B" : @"D"];
}

@end
