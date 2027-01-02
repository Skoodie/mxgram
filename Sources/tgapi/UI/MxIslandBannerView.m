#import "MxIslandBannerView.h"
#import <math.h>

static const NSTimeInterval mxIslandDrawDuration = 1.05;
static const CGFloat mxIslandThumbnailSide = 48.0;
static const CGFloat mxIslandGlowPadding = 16.0;

@interface MxIslandBannerView ()
@property(nonatomic, readwrite) MxIslandBannerKind kind;
@property(nonatomic, strong, readwrite) UILabel *titleLabel;
@property(nonatomic, strong, readwrite) UILabel *bodyLabel;
@property(nonatomic, strong) UILabel *afterLabel;
@property(nonatomic, strong, readwrite) UIView *capsuleContentView;
@property(nonatomic, strong) UIImageView *symbolView;
@property(nonatomic, strong) UIImageView *thumbnailView;
@property(nonatomic, strong) UIView *logoView;
@property(nonatomic, strong) UILabel *logoLabel;
@property(nonatomic, strong) CAGradientLayer *logoGradient;
@property(nonatomic, strong) CAGradientLayer *leftGradient;
@property(nonatomic, strong) CAGradientLayer *rightGradient;
@property(nonatomic, strong) CAGradientLayer *leftGlowGradient;
@property(nonatomic, strong) CAGradientLayer *rightGlowGradient;
@property(nonatomic, strong) CAShapeLayer *leftStroke;
@property(nonatomic, strong) CAShapeLayer *rightStroke;
@property(nonatomic, strong) CAShapeLayer *leftGlowStroke;
@property(nonatomic, strong) CAShapeLayer *rightGlowStroke;
@property(nonatomic, readwrite) CFTimeInterval timelineStart;
@property(nonatomic, readwrite) NSTimeInterval timelineDuration;
@end

@implementation MxIslandBannerView

- (instancetype)initWithKind:(MxIslandBannerKind)kind {
    NSAssert(NSThread.isMainThread, @"Banner views belong to the main thread");
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    _kind = kind;
    _showsContour = YES;
    _titleText = @"";
    _bodyText = @"";
    _dismissAccessibilityLabel = @"";
    self.backgroundColor = UIColor.clearColor;
    self.clipsToBounds = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;

    // Glow lives outside the clipped black capsule. Both pairs use identical paths.
    _leftGlowStroke = [self mxNewStrokeWithGlow:YES];
    _rightGlowStroke = [self mxNewStrokeWithGlow:YES];
    _leftGlowGradient = [self mxNewGradientWithMask:_leftGlowStroke];
    _rightGlowGradient = [self mxNewGradientWithMask:_rightGlowStroke];
    [self.layer addSublayer:_leftGlowGradient];
    [self.layer addSublayer:_rightGlowGradient];

    _capsuleContentView = [[UIView alloc] initWithFrame:CGRectZero];
    _capsuleContentView.backgroundColor = UIColor.blackColor;
    _capsuleContentView.clipsToBounds = YES;
    _capsuleContentView.layer.cornerCurve = kCACornerCurveContinuous;
    _capsuleContentView.userInteractionEnabled = NO;
    [self addSubview:_capsuleContentView];

    _leftStroke = [self mxNewStrokeWithGlow:NO];
    _rightStroke = [self mxNewStrokeWithGlow:NO];
    _leftGradient = [self mxNewGradientWithMask:_leftStroke];
    _rightGradient = [self mxNewGradientWithMask:_rightStroke];
    [self.layer addSublayer:_leftGradient];
    [self.layer addSublayer:_rightGradient];

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.textColor = UIColor.whiteColor;
    _titleLabel.numberOfLines = 1;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    [_capsuleContentView addSubview:_titleLabel];
    _bodyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _bodyLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
    _bodyLabel.numberOfLines = 1;
    _bodyLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _bodyLabel.adjustsFontForContentSizeCategory = YES;
    [_capsuleContentView addSubview:_bodyLabel];
    if (kind == MxIslandBannerKindEdit) {
        // Independent lines keep a long Before value from consuming After's row.
        _afterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _afterLabel.textColor = _bodyLabel.textColor;
        _afterLabel.numberOfLines = 1;
        _afterLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _afterLabel.adjustsFontForContentSizeCategory = YES;
        [_capsuleContentView addSubview:_afterLabel];
    }

    _symbolView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:
        kind == MxIslandBannerKindEdit ? @"pencil" : @"trash.fill"]];
    _symbolView.contentMode = UIViewContentModeScaleAspectFit;
    _symbolView.tintColor = kind == MxIslandBannerKindEdit ? UIColor.systemYellowColor : UIColor.systemOrangeColor;
    _symbolView.hidden = kind == MxIslandBannerKindStartup;
    [_capsuleContentView addSubview:_symbolView];
    _thumbnailView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _thumbnailView.contentMode = UIViewContentModeScaleAspectFill;
    _thumbnailView.clipsToBounds = YES;
    _thumbnailView.layer.cornerRadius = 10.0;
    _thumbnailView.hidden = YES;
    [_capsuleContentView addSubview:_thumbnailView];

    if (kind == MxIslandBannerKindStartup) {
        _logoView = [[UIView alloc] initWithFrame:CGRectZero];
        _logoView.clipsToBounds = YES;
        _logoGradient = [CAGradientLayer layer];
        _logoGradient.colors = [self mxPalette];
        _logoGradient.startPoint = CGPointMake(0.0, 0.0);
        _logoGradient.endPoint = CGPointMake(1.0, 1.0);
        [_logoView.layer addSublayer:_logoGradient];
        _logoLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _logoLabel.text = @"Mx";
        _logoLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightBold];
        _logoLabel.textColor = UIColor.whiteColor;
        _logoLabel.textAlignment = NSTextAlignmentCenter;
        [_logoView addSubview:_logoLabel];
        [_capsuleContentView addSubview:_logoView];
    }
    [self mxUpdateFonts];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(mxTapped:)];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(mxPanned:)];
    [tap requireGestureRecognizerToFail:pan];
    [self addGestureRecognizer:tap];
    [self addGestureRecognizer:pan];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(mxContentSizeChanged:)
        name:UIContentSizeCategoryDidChangeNotification object:nil];
    return self;
}

- (NSArray *)mxPalette {
    switch (self.kind) {
        case MxIslandBannerKindStartup:
            return @[(id)[UIColor colorWithRed:0.15 green:0.85 blue:1.0 alpha:1.0].CGColor,
                     (id)[UIColor colorWithRed:0.34 green:0.35 blue:1.0 alpha:1.0].CGColor,
                     (id)[UIColor colorWithRed:0.76 green:0.27 blue:1.0 alpha:1.0].CGColor];
        case MxIslandBannerKindEdit:
            return @[(id)[UIColor colorWithRed:1.0 green:0.91 blue:0.27 alpha:1.0].CGColor,
                     (id)[UIColor colorWithRed:1.0 green:0.69 blue:0.08 alpha:1.0].CGColor,
                     (id)[UIColor colorWithRed:1.0 green:0.82 blue:0.30 alpha:1.0].CGColor];
        case MxIslandBannerKindDelete:
            return @[(id)[UIColor colorWithRed:1.0 green:0.20 blue:0.20 alpha:1.0].CGColor,
                     (id)[UIColor colorWithRed:1.0 green:0.53 blue:0.12 alpha:1.0].CGColor,
                     (id)[UIColor colorWithRed:1.0 green:0.38 blue:0.35 alpha:1.0].CGColor];
    }
    return @[];
}

- (CAShapeLayer *)mxNewStrokeWithGlow:(BOOL)glow {
    CAShapeLayer *stroke = [CAShapeLayer layer];
    stroke.fillColor = UIColor.clearColor.CGColor;
    stroke.strokeColor = UIColor.whiteColor.CGColor;
    stroke.lineWidth = glow ? 2.8 : 1.65;
    stroke.lineCap = kCALineCapButt;
    stroke.lineJoin = kCALineJoinRound;
    stroke.strokeEnd = 0.0;
    if (glow) {
        stroke.shadowColor = UIColor.whiteColor.CGColor;
        stroke.shadowOffset = CGSizeZero;
        stroke.shadowRadius = 5.0;
        stroke.shadowOpacity = 0.9;
    }
    return stroke;
}

- (CAGradientLayer *)mxNewGradientWithMask:(CAShapeLayer *)mask {
    CAGradientLayer *gradient = [CAGradientLayer layer];
    gradient.colors = [self mxPalette];
    gradient.locations = @[@0.0, @0.5, @1.0];
    // Separate but identical vertical gradients put the same color at mirrored progress.
    gradient.startPoint = CGPointMake(0.5, 0.0);
    gradient.endPoint = CGPointMake(0.5, 1.0);
    gradient.mask = mask;
    return gradient;
}

- (void)setTitleText:(NSString *)titleText {
    NSAssert(NSThread.isMainThread, @"Banner views belong to the main thread");
    _titleText = [titleText copy] ?: @"";
    self.titleLabel.text = _titleText;
    self.accessibilityLabel = _titleText;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (void)setShowsContour:(BOOL)showsContour {
    NSAssert(NSThread.isMainThread, @"Banner views belong to the main thread");
    _showsContour = showsContour;
    self.leftGradient.hidden = !showsContour;
    self.rightGradient.hidden = !showsContour;
    self.leftGlowGradient.hidden = !showsContour;
    self.rightGlowGradient.hidden = !showsContour;
}

- (void)setBodyText:(NSString *)bodyText {
    NSAssert(NSThread.isMainThread, @"Banner views belong to the main thread");
    _bodyText = [bodyText copy] ?: @"";
    if (self.kind == MxIslandBannerKindEdit) {
        NSRange separator = [_bodyText rangeOfString:@"\n"];
        self.bodyLabel.text = separator.location == NSNotFound ? _bodyText :
            [_bodyText substringToIndex:separator.location];
        self.afterLabel.text = separator.location == NSNotFound ? @"" :
            [_bodyText substringFromIndex:NSMaxRange(separator)];
    } else {
        self.bodyLabel.text = _bodyText;
    }
    self.accessibilityValue = _bodyText;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (void)setThumbnail:(UIImage *)thumbnail {
    NSAssert(NSThread.isMainThread, @"Banner views belong to the main thread");
    _thumbnail = thumbnail;
    self.thumbnailView.image = thumbnail;
    self.thumbnailView.hidden = thumbnail == nil || self.kind != MxIslandBannerKindDelete;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (void)setDismissAccessibilityLabel:(NSString *)dismissAccessibilityLabel {
    _dismissAccessibilityLabel = [dismissAccessibilityLabel copy] ?: @"";
    self.accessibilityCustomActions = _dismissAccessibilityLabel.length ? @[
        [[UIAccessibilityCustomAction alloc] initWithName:_dismissAccessibilityLabel
            target:self selector:@selector(mxAccessibilityDismiss:)]] : @[];
}

- (void)mxUpdateFonts {
    UIFontMetrics *metrics = [UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline];
    self.titleLabel.font = [metrics scaledFontForFont:[UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold]
        compatibleWithTraitCollection:self.traitCollection];
    self.bodyLabel.font = [metrics scaledFontForFont:[UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular]
        compatibleWithTraitCollection:self.traitCollection];
    self.afterLabel.font = self.bodyLabel.font;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
    [self.superview setNeedsLayout];
}

- (void)mxContentSizeChanged:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        __weak MxIslandBannerView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf mxUpdateFonts]; });
        return;
    }
    [self mxUpdateFonts];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (![previousTraitCollection.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory])
        [self mxUpdateFonts];
}

- (CGSize)sizeThatFits:(CGSize)size {
    CGFloat width = MAX(1.0, size.width);
    CGFloat titleHeight = ceil(self.titleLabel.font.lineHeight);
    if (self.kind == MxIslandBannerKindStartup)
        return CGSizeMake(width, MAX(52.0, titleHeight + 24.0));
    NSUInteger bodyLineCount = self.kind == MxIslandBannerKindEdit ? 2 : 1;
    CGFloat bodyHeight = ceil(self.bodyLabel.font.lineHeight) * bodyLineCount;
    return CGSizeMake(width, MAX(76.0, titleHeight + bodyHeight + 30.0));
}

- (CGSize)intrinsicContentSize {
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width <= 0.0) width = 360.0;
    return CGSizeMake(UIViewNoIntrinsicMetric, [self sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height);
}

- (UIBezierPath *)mxLeftHalfPathInRect:(CGRect)rect radius:(CGFloat)radius {
    CGFloat minX = CGRectGetMinX(rect), maxY = CGRectGetMaxY(rect);
    CGFloat midX = CGRectGetMidX(rect), minY = CGRectGetMinY(rect);
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(midX, minY)];
    [path addLineToPoint:CGPointMake(minX + radius, minY)];
    [path addArcWithCenter:CGPointMake(minX + radius, minY + radius) radius:radius
        startAngle:-M_PI_2 endAngle:-M_PI clockwise:NO];
    [path addLineToPoint:CGPointMake(minX, maxY - radius)];
    [path addArcWithCenter:CGPointMake(minX + radius, maxY - radius) radius:radius
        startAngle:M_PI endAngle:M_PI_2 clockwise:NO];
    [path addLineToPoint:CGPointMake(midX, maxY)];
    return path;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds), height = CGRectGetHeight(self.bounds);
    if (width <= 0.0 || height <= 0.0) return;
    CGFloat radius = MIN(26.0, height * 0.5);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.capsuleContentView.frame = self.bounds;
    self.capsuleContentView.layer.cornerRadius = radius;
    self.leftGradient.frame = self.bounds;
    self.rightGradient.frame = self.bounds;
    self.leftGlowGradient.frame = CGRectInset(self.bounds, -mxIslandGlowPadding, -mxIslandGlowPadding);
    self.rightGlowGradient.frame = self.leftGlowGradient.frame;
    CGRect strokeRect = CGRectInset((CGRect){CGPointZero, self.bounds.size}, 1.3, 1.3);
    UIBezierPath *left = [self mxLeftHalfPathInRect:strokeRect radius:MAX(1.0, radius - 1.3)];
    UIBezierPath *right = [left copy];
    [right applyTransform:CGAffineTransformMake(-1.0, 0.0, 0.0, 1.0, width, 0.0)];
    self.leftStroke.frame = self.leftGradient.bounds;
    self.rightStroke.frame = self.rightGradient.bounds;
    self.leftStroke.path = left.CGPath;
    self.rightStroke.path = right.CGPath;
    UIBezierPath *leftGlow = [left copy], *rightGlow = [right copy];
    CGAffineTransform glowOffset = CGAffineTransformMakeTranslation(mxIslandGlowPadding, mxIslandGlowPadding);
    [leftGlow applyTransform:glowOffset];
    [rightGlow applyTransform:glowOffset];
    self.leftGlowStroke.frame = self.leftGlowGradient.bounds;
    self.rightGlowStroke.frame = self.rightGlowGradient.bounds;
    self.leftGlowStroke.path = leftGlow.CGPath;
    self.rightGlowStroke.path = rightGlow.CGPath;
    // Keep gradient stop positions aligned despite the expanded, unclipped glow canvas.
    CGFloat glowHeight = height + 2.0 * mxIslandGlowPadding;
    CGPoint glowStart = CGPointMake(0.5, mxIslandGlowPadding / glowHeight);
    CGPoint glowEnd = CGPointMake(0.5, (mxIslandGlowPadding + height) / glowHeight);
    self.leftGlowGradient.startPoint = glowStart;
    self.rightGlowGradient.startPoint = glowStart;
    self.leftGlowGradient.endPoint = glowEnd;
    self.rightGlowGradient.endPoint = glowEnd;

    CGFloat leading = 56.0;
    CGFloat trailing = self.thumbnailView.hidden ? 16.0 : mxIslandThumbnailSide + 28.0;
    CGFloat textWidth = MAX(1.0, width - leading - trailing);
    CGFloat titleHeight = ceil(self.titleLabel.font.lineHeight);
    if (self.kind == MxIslandBannerKindStartup) {
        self.logoView.frame = CGRectMake(14.0, (height - 32.0) * 0.5, 32.0, 32.0);
        self.logoView.layer.cornerRadius = 16.0;
        self.logoGradient.frame = self.logoView.bounds;
        self.logoLabel.frame = self.logoView.bounds;
        self.titleLabel.frame = CGRectMake(leading, (height - titleHeight) * 0.5, textWidth, titleHeight);
        self.bodyLabel.hidden = YES;
    } else {
        CGFloat bodyLineHeight = ceil(self.bodyLabel.font.lineHeight);
        NSUInteger bodyLineCount = self.kind == MxIslandBannerKindEdit ? 2 : 1;
        CGFloat bodyHeight = bodyLineHeight * bodyLineCount;
        CGFloat textTop = MAX(12.0, (height - titleHeight - 4.0 - bodyHeight) * 0.5);
        self.titleLabel.frame = CGRectMake(leading, textTop, textWidth, titleHeight);
        CGFloat bodyTop = textTop + titleHeight + 4.0;
        self.bodyLabel.frame = CGRectMake(leading, bodyTop, textWidth, bodyLineHeight);
        self.afterLabel.frame = CGRectMake(leading, bodyTop + bodyLineHeight, textWidth, bodyLineHeight);
        self.symbolView.frame = CGRectMake(16.0, (height - 28.0) * 0.5, 28.0, 28.0);
        self.thumbnailView.frame = CGRectMake(width - mxIslandThumbnailSide - 14.0,
            (height - mxIslandThumbnailSide) * 0.5, mxIslandThumbnailSide, mxIslandThumbnailSide);
    }
    [CATransaction commit];
    // Geometry updates intentionally leave beginTime, progress and deadline untouched.
}

- (void)startTimelineAtTime:(CFTimeInterval)t0 duration:(NSTimeInterval)duration {
    NSAssert(NSThread.isMainThread, @"Banner timelines belong to the main thread");
    [self layoutIfNeeded];
    [self cancelAnimations];
    self.timelineStart = isfinite(t0) ? t0 : CACurrentMediaTime();
    self.timelineDuration = isfinite(duration) ? MAX(0.0, duration) : 0.0;
    BOOL timed = self.timelineDuration > 0.0;
    BOOL reducedMotion = UIAccessibilityIsReduceMotionEnabled();
    NSTimeInterval draw = timed && self.kind != MxIslandBannerKindStartup
        ? self.timelineDuration : mxIslandDrawDuration;
    if (timed) draw = MIN(draw, self.timelineDuration);
    NSArray<CAShapeLayer *> *strokes = @[self.leftStroke, self.rightStroke, self.leftGlowStroke, self.rightGlowStroke];
    NSArray<CAGradientLayer *> *gradients = @[self.leftGradient, self.rightGradient, self.leftGlowGradient, self.rightGlowGradient];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CAShapeLayer *stroke in strokes) {
        stroke.strokeEnd = 1.0;
        if (!reducedMotion) {
            CABasicAnimation *progress = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
            progress.fromValue = @0.0;
            progress.toValue = @1.0;
            progress.beginTime = [stroke convertTime:self.timelineStart fromLayer:nil];
            progress.duration = draw;
            progress.fillMode = kCAFillModeBackwards;
            progress.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
            [stroke addAnimation:progress forKey:@"mx.progress"];
        }
    }
    for (CAGradientLayer *gradient in gradients) {
        gradient.opacity = timed ? 0.0 : 1.0;
        if (!timed) continue;
        CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        if (self.kind == MxIslandBannerKindStartup) {
            fade.values = @[@1.0, @1.0, @0.0];
            fade.keyTimes = @[@0.0, @(MAX(0.0, 1.0 - 0.25 / self.timelineDuration)), @1.0];
        } else {
            fade.values = @[@1.0, @0.0];
            fade.keyTimes = @[@0.0, @1.0];
        }
        fade.beginTime = [gradient convertTime:self.timelineStart fromLayer:nil];
        fade.duration = self.timelineDuration;
        fade.fillMode = kCAFillModeBackwards;
        fade.calculationMode = kCAAnimationLinear;
        [gradient addAnimation:fade forKey:@"mx.contourFade"];
    }
    // UIView uses the model opacity during hit testing. Keep it interactive while
    // Core Animation fades its presentation; the coordinator removes it at deadline.
    self.layer.opacity = 1.0;
    if (timed) {
        NSTimeInterval finalFade = MIN(reducedMotion ? 0.12 : 0.25, self.timelineDuration);
        CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        fade.values = @[@1.0, @1.0, @0.0];
        fade.keyTimes = @[@0.0, @(MAX(0.0, 1.0 - finalFade / self.timelineDuration)), @1.0];
        fade.beginTime = [self.layer convertTime:self.timelineStart fromLayer:nil];
        fade.duration = self.timelineDuration;
        fade.fillMode = kCAFillModeBoth;
        fade.removedOnCompletion = NO;
        fade.calculationMode = kCAAnimationLinear;
        [self.layer addAnimation:fade forKey:@"mx.capsuleFade"];
    }
    [CATransaction commit];
}

- (void)cancelAnimations {
    NSAssert(NSThread.isMainThread, @"Banner timelines belong to the main thread");
    [self.layer removeAnimationForKey:@"mx.capsuleFade"];
    for (CAShapeLayer *stroke in @[self.leftStroke, self.rightStroke, self.leftGlowStroke, self.rightGlowStroke])
        [stroke removeAnimationForKey:@"mx.progress"];
    for (CAGradientLayer *gradient in @[self.leftGradient, self.rightGradient, self.leftGlowGradient, self.rightGlowGradient])
        [gradient removeAnimationForKey:@"mx.contourFade"];
    self.timelineStart = 0.0;
    self.timelineDuration = 0.0;
}

- (void)mxTapped:(UITapGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateRecognized && self.tapHandler) self.tapHandler();
}

- (void)mxPanned:(UIPanGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    CGPoint distance = [gesture translationInView:self];
    CGPoint velocity = [gesture velocityInView:self];
    if ((fabs(distance.x) > 24.0 || fabs(distance.y) > 24.0 ||
         fabs(velocity.x) > 450.0 || fabs(velocity.y) > 450.0) && self.dismissHandler) self.dismissHandler();
}

- (BOOL)accessibilityActivate {
    if (!self.tapHandler) return NO;
    self.tapHandler();
    return YES;
}

- (BOOL)mxAccessibilityDismiss:(UIAccessibilityCustomAction *)action {
    return [self accessibilityPerformEscape];
}

- (BOOL)accessibilityPerformEscape {
    if (!self.dismissHandler) return NO;
    self.dismissHandler();
    return YES;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) [self cancelAnimations];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

@end
