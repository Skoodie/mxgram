// Ghost settings use existing keys. Layout order never determines a preference key.
@interface MXGhostRowCell : UITableViewCell
@property(nonatomic, strong) UIView *iconSlot;
@property(nonatomic, strong) UIImageView *iconView;
@property(nonatomic, strong) UIStackView *textStack;
@property(nonatomic, strong) UILabel *titleLabel;
@property(nonatomic, strong) UILabel *subtitleLabel;
@property(nonatomic, strong) UIView *trailingContainer;
@property(nonatomic, strong) UISwitch *toggleSwitch;
@property(nonatomic, strong) UIStackView *linkStack;
@property(nonatomic, strong) UILabel *counterLabel;
@property(nonatomic, strong) UIImageView *chevronView;
@property(nonatomic, strong) NSLayoutConstraint *iconSlotWidth;
@property(nonatomic, strong) NSLayoutConstraint *iconWidth;
@property(nonatomic, strong) NSLayoutConstraint *iconHeight;
@property(nonatomic, strong) NSLayoutConstraint *minHeightConstraint;
@property(nonatomic, strong) NSLayoutConstraint *topPadConstraint;
@property(nonatomic, strong) NSLayoutConstraint *bottomPadConstraint;
@property(nonatomic, copy) NSString *currentSymbol;
@property(nonatomic, strong) UIColor *currentColor;
@property(nonatomic, assign) CGFloat currentIconSize;
@property(nonatomic, assign) CGFloat currentCornerRadius;
@property(nonatomic, assign) CGFloat currentSymbolSize;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *toggleConstraints;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *linkConstraints;
@property(nonatomic, strong) NSArray<NSLayoutConstraint *> *activeAccessoryConstraints;
- (void)configureIconSymbol:(NSString *)symbol
                      color:(UIColor *)color
                       size:(CGFloat)size
               cornerRadius:(CGFloat)cornerRadius
                 symbolSize:(CGFloat)symbolSize;
- (void)setChevronExpanded:(BOOL)expanded animated:(BOOL)animated;
- (void)activateAccessoryConstraints:(NSArray<NSLayoutConstraint *> *)constraints;
@end

@implementation MXGhostRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
  if (!(self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) return nil;
  self.preservesSuperviewLayoutMargins = NO;
  self.layoutMargins = UIEdgeInsetsZero;
  self.contentView.layoutMargins = UIEdgeInsetsZero;

  _iconSlot = [UIView new];
  _iconSlot.translatesAutoresizingMaskIntoConstraints = NO;
  [self.contentView addSubview:_iconSlot];

  _iconView = [UIImageView new];
  _iconView.translatesAutoresizingMaskIntoConstraints = NO;
  _iconView.contentMode = UIViewContentModeScaleAspectFit;
  [_iconSlot addSubview:_iconView];

  _titleLabel = [UILabel new];
  _titleLabel.numberOfLines = 0;
  _titleLabel.adjustsFontForContentSizeCategory = YES;
  [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];

  _subtitleLabel = [UILabel new];
  _subtitleLabel.numberOfLines = 0;
  _subtitleLabel.textColor = UIColor.secondaryLabelColor;
  _subtitleLabel.adjustsFontForContentSizeCategory = YES;
  [_subtitleLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];

  _textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel]];
  _textStack.translatesAutoresizingMaskIntoConstraints = NO;
  _textStack.axis = UILayoutConstraintAxisVertical;
  _textStack.spacing = 2.0;
  _textStack.alignment = UIStackViewAlignmentLeading;
  [self.contentView addSubview:_textStack];

  _trailingContainer = [UIView new];
  _trailingContainer.translatesAutoresizingMaskIntoConstraints = NO;
  [_trailingContainer setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  [_trailingContainer setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  [self.contentView addSubview:_trailingContainer];

  _toggleSwitch = [UISwitch new];
  _toggleSwitch.translatesAutoresizingMaskIntoConstraints = NO;
  [_trailingContainer addSubview:_toggleSwitch];

  _counterLabel = [UILabel new];
  _counterLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular]];
  _counterLabel.textColor = UIColor.secondaryLabelColor;
  _counterLabel.adjustsFontForContentSizeCategory = YES;
  [_counterLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

  UIImageSymbolConfiguration *chevCfg = [UIImageSymbolConfiguration configurationWithPointSize:12.0 weight:UIImageSymbolWeightSemibold];
  UIImage *chevImg = [UIImage systemImageNamed:@"chevron.forward" withConfiguration:chevCfg];
  _chevronView = [[UIImageView alloc] initWithImage:chevImg];
  _chevronView.tintColor = UIColor.tertiaryLabelColor;
  _chevronView.contentMode = UIViewContentModeScaleAspectFit;
  _chevronView.translatesAutoresizingMaskIntoConstraints = NO;
  [_chevronView.widthAnchor constraintEqualToConstant:11.0].active = YES;
  [_chevronView.heightAnchor constraintEqualToConstant:13.0].active = YES;

  _linkStack = [[UIStackView alloc] initWithArrangedSubviews:@[_counterLabel, _chevronView]];
  _linkStack.translatesAutoresizingMaskIntoConstraints = NO;
  _linkStack.axis = UILayoutConstraintAxisHorizontal;
  _linkStack.spacing = 7.0;
  _linkStack.alignment = UIStackViewAlignmentCenter;
  [_trailingContainer addSubview:_linkStack];

  _iconSlotWidth = [_iconSlot.widthAnchor constraintEqualToConstant:28.0];
  _iconWidth = [_iconView.widthAnchor constraintEqualToConstant:26.0];
  _iconHeight = [_iconView.heightAnchor constraintEqualToConstant:26.0];
  _minHeightConstraint = [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52.0];
  _minHeightConstraint.priority = 999;
  _topPadConstraint = [_textStack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:10.0];
  _bottomPadConstraint = [_textStack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10.0];

  [NSLayoutConstraint activateConstraints:@[
    _minHeightConstraint,
    [_iconSlot.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16.0],
    [_iconSlot.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
    _iconSlotWidth,
    [_iconSlot.heightAnchor constraintEqualToAnchor:_iconView.heightAnchor],

    [_iconView.centerXAnchor constraintEqualToAnchor:_iconSlot.centerXAnchor],
    [_iconView.centerYAnchor constraintEqualToAnchor:_iconSlot.centerYAnchor],
    _iconWidth,
    _iconHeight,

    [_textStack.leadingAnchor constraintEqualToAnchor:_iconSlot.trailingAnchor constant:12.0],
    [_textStack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
    _topPadConstraint,
    _bottomPadConstraint,
    [_textStack.trailingAnchor constraintLessThanOrEqualToAnchor:_trailingContainer.leadingAnchor constant:-10.0],

    [_trailingContainer.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16.0],
    [_trailingContainer.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
  ]];

  _toggleConstraints = @[
    [_toggleSwitch.leadingAnchor constraintEqualToAnchor:_trailingContainer.leadingAnchor],
    [_toggleSwitch.trailingAnchor constraintEqualToAnchor:_trailingContainer.trailingAnchor],
    [_toggleSwitch.topAnchor constraintEqualToAnchor:_trailingContainer.topAnchor],
    [_toggleSwitch.bottomAnchor constraintEqualToAnchor:_trailingContainer.bottomAnchor],
  ];
  _linkConstraints = @[
    [_linkStack.leadingAnchor constraintEqualToAnchor:_trailingContainer.leadingAnchor],
    [_linkStack.trailingAnchor constraintEqualToAnchor:_trailingContainer.trailingAnchor],
    [_linkStack.topAnchor constraintEqualToAnchor:_trailingContainer.topAnchor],
    [_linkStack.bottomAnchor constraintEqualToAnchor:_trailingContainer.bottomAnchor],
  ];
  [self activateAccessoryConstraints:_toggleConstraints];

  return self;
}

- (void)activateAccessoryConstraints:(NSArray<NSLayoutConstraint *> *)constraints {
  if (self.activeAccessoryConstraints == constraints) return;
  if (self.activeAccessoryConstraints) {
    [NSLayoutConstraint deactivateConstraints:self.activeAccessoryConstraints];
  }
  self.activeAccessoryConstraints = constraints;
  [NSLayoutConstraint activateConstraints:constraints];
}

- (void)prepareForReuse {
  [super prepareForReuse];
  [self.toggleSwitch.layer removeAllAnimations];
  [self.toggleSwitch removeTarget:nil action:NULL forControlEvents:UIControlEventValueChanged];
  [self.toggleSwitch setOn:NO animated:NO];
  self.toggleSwitch.hidden = NO;
  self.toggleSwitch.accessibilityLabel = nil;
  self.linkStack.hidden = YES;
  self.counterLabel.text = nil;
  self.chevronView.transform = CGAffineTransformIdentity;
  self.accessibilityValue = nil;
  self.selectionStyle = UITableViewCellSelectionStyleDefault;
  self.currentSymbol = nil;
  self.currentColor = nil;
  [self activateAccessoryConstraints:self.toggleConstraints];
}

- (void)configureIconSymbol:(NSString *)symbol
                      color:(UIColor *)color
                       size:(CGFloat)size
               cornerRadius:(CGFloat)cornerRadius
                 symbolSize:(CGFloat)symbolSize {
  self.currentSymbol = symbol;
  self.currentColor = color;
  self.currentIconSize = size;
  self.currentCornerRadius = cornerRadius;
  self.currentSymbolSize = symbolSize;
  self.iconWidth.constant = size;
  self.iconHeight.constant = size;
  self.iconView.image = mxBadgedIconStyled(symbol, color, size, cornerRadius, symbolSize, YES, self.traitCollection);
}

- (void)setChevronExpanded:(BOOL)expanded animated:(BOOL)animated {
  CGAffineTransform target = expanded ? CGAffineTransformMakeRotation((CGFloat)M_PI_2) : CGAffineTransformIdentity;
  if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
    self.chevronView.transform = target;
    return;
  }
  [UIView animateWithDuration:0.24
                        delay:0.0
                      options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                   animations:^{
                     self.chevronView.transform = target;
                   }
                   completion:nil];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
  [super traitCollectionDidChange:previousTraitCollection];
  if (!self.currentSymbol) return;
  if (@available(iOS 13.0, *)) {
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
      self.iconView.image = mxBadgedIconStyled(self.currentSymbol,
                                               self.currentColor,
                                               self.currentIconSize,
                                               self.currentCornerRadius,
                                               self.currentSymbolSize,
                                               YES,
                                               self.traitCollection);
    }
  }
}

@end

@interface MXGhostPanel : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property(nonatomic, weak) Mx *host;
@property(nonatomic, strong) UITableView *table;
@property(nonatomic, strong) UISearchBar *search;
@property(nonatomic, strong) UIVisualEffectView *bottomBar;
@property(nonatomic, strong) UIButton *apply;
@property(nonatomic, strong) UISegmentedControl *modes;
@property(nonatomic, strong) NSMutableIndexSet *expanded;
@property(nonatomic, copy) NSArray *basic, *groups;
@property(nonatomic, strong) NSMutableArray<NSMutableArray *> *sections;
@property(nonatomic, strong) NSMutableArray<NSString *> *titles;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *sectionKinds; // 0=master, 1=basic, 2=category, 3=exceptions
@property(nonatomic, copy) NSArray<NSString *> *keys;
@property(nonatomic, copy) NSArray<NSSet *> *presets;
@property(nonatomic, copy) NSSet *custom;
@property(nonatomic, assign) NSInteger mode;
@property(nonatomic, assign) BOOL isUpdatingCategories;
@property(nonatomic, assign) CGFloat keyboardInset;
@property(nonatomic, assign) int64_t ghostAccountId;
@property(nonatomic, assign) uint64_t ghostAccountStateVersion;
@end

@implementation MXGhostPanel

+ (NSArray *)actionGroups {
  return @[
    @[@0, MxTxt(@"Запись и звонки", @"Recording and calls"), @"headphones", UIColor.systemIndigoColor, @[
      @[kDisableRecordingVoiceStatus, MxTxt(@"Запись голосовых", @"Recording voice messages"), @"mic.fill", UIColor.systemRedColor],
      @[kDisableRecordingVideoStatus, MxTxt(@"Запись видео", @"Recording video"), @"video.fill", UIColor.systemBlueColor],
      @[kDisableRecordingRoundVideoStatus, MxTxt(@"Запись кружочков", @"Recording video messages"), @"record.circle.fill", UIColor.systemPinkColor],
      @[kDisableSpeakingInGroupCallStatus, MxTxt(@"Речь в групповом звонке", @"Speaking in group calls"), @"phone.fill", UIColor.systemGreenColor]]],
    @[@1, MxTxt(@"Загрузка файлов", @"Uploads"), @"arrow.up.circle.fill", UIColor.systemOrangeColor, @[
      @[kDisableUploadingPhotoStatus, MxTxt(@"Фото", @"Photos"), @"photo.fill", UIColor.systemTealColor],
      @[kDisableUploadingVideoStatus, MxTxt(@"Видео", @"Videos"), @"film", UIColor.systemTealColor],
      @[kDisableUploadingVoiceStatus, MxTxt(@"Голосовые", @"Voice messages"), @"music.note", UIColor.systemPurpleColor],
      @[kDisableUploadingRoundVideoStatus, MxTxt(@"Кружочки", @"Video messages"), @"play.circle.fill", UIColor.systemPinkColor],
      @[kDisableUploadingFileStatus, MxTxt(@"Документы", @"Documents"), @"doc.fill", UIColor.systemBlueColor]]],
    @[@2, MxTxt(@"Стикеры и эмодзи", @"Stickers and emoji"), @"square.on.square", UIColor.systemPurpleColor, @[
      @[kDisableChoosingStickerStatus, MxTxt(@"Выбор стикера", @"Choosing stickers"), @"face.smiling", UIColor.systemYellowColor],
      @[kDisableEmojiInteractionStatus, MxTxt(@"Взаимодействие с эмодзи", @"Emoji interaction"), @"sparkles", UIColor.systemOrangeColor],
      @[kDisableEmojiAcknowledgementStatus, MxTxt(@"Реакции на эмодзи", @"Emoji reactions"), @"hand.thumbsup.fill", UIColor.systemBlueColor]]],
    @[@3, MxTxt(@"Другие действия", @"Other actions"), @"slider.horizontal.3", UIColor.systemIndigoColor, @[
      @[kDisableChoosingLocationStatus, MxTxt(@"Выбор геопозиции", @"Choosing a location"), @"location.fill", UIColor.systemOrangeColor],
      @[kDisableChoosingContactStatus, MxTxt(@"Выбор контакта", @"Choosing a contact"), @"person.crop.circle.fill", UIColor.systemGreenColor],
      @[kDisablePlayingGameStatus, MxTxt(@"Игры", @"Playing games"), @"gamecontroller.fill", UIColor.systemPurpleColor]]]
  ];
}

- (void)prepareOptions {
  self.basic = @[
    @[kDisableOnlineStatus, MxTxt(@"Скрыть онлайн", @"Hide online status"), @"wifi.slash", UIColor.systemGreenColor],
    @[kDisableTypingStatus, MxTxt(@"Скрыть набор текста", @"Hide typing"), @"ellipsis.bubble.fill", UIColor.systemBlueColor],
    @[kDisableMessageReadReceipt, MxTxt(@"Скрыть прочтение", @"Hide read receipts"), @"checkmark.circle.fill", UIColor.systemIndigoColor,
      MxTxt(@"Не отправлять отметку о прочтении", @"Keep read receipts private")],
    @[kDisableStoriesReadReceipt, MxTxt(@"Скрыть просмотр историй", @"Hide story views"), @"eye.slash.fill", UIColor.systemPinkColor],
    @[kReadOnReply, MxTxt(@"Читать при ответе", @"Read on reply"), @"arrowshape.turn.up.left.fill", UIColor.systemTealColor,
      MxTxt(@"Отметить чат прочитанным после ответа", @"Mark as read when you reply")],
    @[kKeepVoiceUnplayed, MxTxt(@"Голосовые без отметки", @"Keep voice unplayed"), @"waveform", ({ UIColor *c = UIColor.systemTealColor; if (@available(iOS 15.0, *)) { c = UIColor.systemCyanColor; } c; }),
      MxTxt(@"Для голосовых и видеокружков", @"Voice and video messages")]
  ];
  self.groups = [MXGhostPanel actionGroups];
  self.keys = [[Mx ghostSubFeatureKeys] arrayByAddingObjectsFromArray:@[kReadOnReply, kKeepVoiceUnplayed]];
  NSMutableSet *maximum = [NSMutableSet setWithArray:self.keys];
  [maximum removeObject:kReadOnReply]; // Don't send read receipts on reply in Maximum.
  self.presets = @[
    [NSSet setWithArray:@[kDisableOnlineStatus, kDisableTypingStatus]],
    [NSSet setWithArray:@[kDisableOnlineStatus, kDisableTypingStatus, kDisableMessageReadReceipt,
      kDisableStoriesReadReceipt, kKeepVoiceUnplayed, kDisableRecordingVoiceStatus,
      kDisableRecordingVideoStatus, kDisableRecordingRoundVideoStatus, kDisableUploadingPhotoStatus, kDisableUploadingVideoStatus]],
    [maximum copy]
  ];
  NSSet *current = [self selection];
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  NSArray *saved = [d stringArrayForKey:@"MxGhostCustomSelection"];
  self.custom = saved ? [NSSet setWithArray:saved] : current;
  NSUInteger preset = [self.presets indexOfObject:current];
  self.mode = preset == NSNotFound || [current isEqualToSet:self.custom] ? 3 : (NSInteger)preset;
  if (self.mode == 3) self.custom = current;
}

- (NSSet *)selection {
  NSMutableSet *set = [NSMutableSet set];
  for (NSString *key in self.keys) {
    if ([NSUserDefaults.standardUserDefaults boolForKey:key]) [set addObject:key];
  }
  return set;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.ghostAccountId = [TLParser confirmedActiveAccountId];
  self.ghostAccountStateVersion = [TLParser accountStateVersion];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(ghostScopeDidChange:)
      name:@"MxAccountDidChange" object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(ghostScopeDidChange:)
      name:kMxGhostExceptionsChangedNotification object:nil];
  self.view.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
    return (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
        ? [UIColor colorWithRed:0.06 green:0.06 blue:0.07 alpha:1.0]
        : UIColor.systemGroupedBackgroundColor;
  }];
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSearch target:self action:@selector(toggleSearch)];
  self.expanded = [NSMutableIndexSet indexSet];
  [self prepareOptions];

  self.search = [UISearchBar new];
  self.search.searchBarStyle = UISearchBarStyleMinimal;
  self.search.delegate = self;
  self.search.placeholder = MxTxt(@"Поиск настройки", @"Find a setting");
  self.search.hidden = YES;
  self.search.translatesAutoresizingMaskIntoConstraints = NO;

  self.modes = [[UISegmentedControl alloc] initWithItems:@[
    MxTxt(@"Обычный", @"Basic"),
    MxTxt(@"Скрытный", @"Stealth"),
    MxTxt(@"Максимум", @"Max"),
    MxTxt(@"Свой", @"Custom")
  ]];
  self.modes.selectedSegmentIndex = self.mode;
  [self.modes setTitleTextAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
  [self.modes addTarget:self action:@selector(presetChanged) forControlEvents:UIControlEventValueChanged];

  self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
  self.table.backgroundColor = UIColor.clearColor;
  self.table.rowHeight = UITableViewAutomaticDimension;
  self.table.estimatedRowHeight = 52.0;
  self.table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
  self.table.separatorInset = UIEdgeInsetsMake(0, 56.0, 0, 0);
  if (@available(iOS 15.0, *)) {
    self.table.sectionHeaderTopPadding = 6.0;
  }
  self.table.dataSource = self;
  self.table.delegate = self;
  self.table.translatesAutoresizingMaskIntoConstraints = NO;
  [self.table registerClass:MXGhostRowCell.class forCellReuseIdentifier:@"ghostRow"];

  UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial];
  self.bottomBar = [[UIVisualEffectView alloc] initWithEffect:blur];
  self.bottomBar.translatesAutoresizingMaskIntoConstraints = NO;
  UIView *topLine = [UIView new];
  topLine.translatesAutoresizingMaskIntoConstraints = NO;
  topLine.backgroundColor = UIColor.separatorColor;
  [self.bottomBar.contentView addSubview:topLine];

  self.apply = [UIButton buttonWithType:UIButtonTypeSystem];
  [self.apply setTitle:MxTxt(@"Применить и перезапустить", @"Apply and restart") forState:UIControlStateNormal];
  [self.apply setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
  self.apply.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
  self.apply.backgroundColor = UIColor.systemIndigoColor;
  self.apply.layer.cornerRadius = 24.0;
  self.apply.layer.cornerCurve = kCACornerCurveContinuous;
  self.apply.translatesAutoresizingMaskIntoConstraints = NO;
  [self.apply addTarget:self action:@selector(applyChanges) forControlEvents:UIControlEventTouchUpInside];
  [self.bottomBar.contentView addSubview:self.apply];

  UIStackView *topStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.search]];
  topStack.axis = UILayoutConstraintAxisVertical;
  topStack.translatesAutoresizingMaskIntoConstraints = NO;

  [self.view addSubview:topStack];
  [self.view addSubview:self.table];
  [self.view addSubview:self.bottomBar];

  UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor],
    [topStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
    [topStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],

    [self.table.topAnchor constraintEqualToAnchor:topStack.bottomAnchor],
    [self.table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [self.table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [self.table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

    [self.bottomBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [self.bottomBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [self.bottomBar.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

    [topLine.topAnchor constraintEqualToAnchor:self.bottomBar.contentView.topAnchor],
    [topLine.leadingAnchor constraintEqualToAnchor:self.bottomBar.contentView.leadingAnchor],
    [topLine.trailingAnchor constraintEqualToAnchor:self.bottomBar.contentView.trailingAnchor],
    [topLine.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],

    [self.apply.heightAnchor constraintEqualToConstant:48.0],
    [self.apply.topAnchor constraintEqualToAnchor:self.bottomBar.contentView.topAnchor constant:10.0],
    [self.apply.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
    [self.apply.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
    [self.apply.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-8.0],
  ]];

  [self updateBottomBarVisible:self.host.hasPendingChanges animated:NO];
  [self rebuild];
}

- (void)updateBottomInsets {
  CGFloat barH = self.bottomBar.hidden ? 0.0 : (66.0 + self.view.safeAreaInsets.bottom);
  CGFloat bottomInset = MAX(barH + 8.0, self.keyboardInset);
  UIEdgeInsets inset = UIEdgeInsetsMake(0, 0, bottomInset, 0);
  self.table.contentInset = inset;
  self.table.scrollIndicatorInsets = inset;
}

- (void)updateBottomBarVisible:(BOOL)visible animated:(BOOL)animated {
  if (!visible) {
    if (self.bottomBar.hidden) {
      [self updateBottomInsets];
      return;
    }
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
      self.bottomBar.hidden = YES;
      self.bottomBar.alpha = 0.0;
      [self updateBottomInsets];
      return;
    }
    [UIView animateWithDuration:0.2 animations:^{
      self.bottomBar.alpha = 0.0;
    } completion:^(BOOL finished) {
      if (!self.host.hasPendingChanges) self.bottomBar.hidden = YES;
      [self updateBottomInsets];
    }];
    return;
  }

  BOOL wasHidden = self.bottomBar.hidden;
  self.bottomBar.hidden = NO;
  [self updateBottomInsets];
  if (wasHidden && animated && !UIAccessibilityIsReduceMotionEnabled()) {
    self.bottomBar.alpha = 0.0;
    self.bottomBar.transform = CGAffineTransformMakeTranslation(0, 12.0);
    [UIView animateWithDuration:0.24
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
                       self.bottomBar.alpha = 1.0;
                       self.bottomBar.transform = CGAffineTransformIdentity;
                     }
                     completion:nil];
  } else {
    self.bottomBar.alpha = 1.0;
    self.bottomBar.transform = CGAffineTransformIdentity;
  }
}

- (void)viewSafeAreaInsetsDidChange {
  [super viewSafeAreaInsetsDidChange];
  [self updateBottomInsets];
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self updateBottomBarVisible:self.host.hasPendingChanges animated:NO];
  [self ghostScopeDidChange:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboard:) name:UIKeyboardWillChangeFrameNotification object:nil];
}

- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  [NSNotificationCenter.defaultCenter removeObserver:self name:UIKeyboardWillChangeFrameNotification object:nil];
  self.keyboardInset = 0.0;
}

- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)ghostScopeDidChange:(NSNotification *)note {
  if (!NSThread.isMainThread) {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf ghostScopeDidChange:note]; });
    return;
  }
  NSNumber *version = note.userInfo[@"stateVersion"];
  if (version && version.unsignedLongLongValue < self.ghostAccountStateVersion) return;
  if (version) self.ghostAccountStateVersion = version.unsignedLongLongValue;
  int64_t account = [TLParser confirmedActiveAccountId];
  if (account != self.ghostAccountId) {
    self.search.text = @"";
    [self.search resignFirstResponder];
  }
  self.ghostAccountId = account;
  [self rebuild];
}

- (NSString *)ghostAccountDescription {
  int64_t account = self.ghostAccountId;
  if (account <= 0) return MxTxt(@"Аккаунт не подтверждён", @"Account not confirmed");
  NSDictionary *info = [TLParser cachedPeerInfoForId:@(account) accountId:account];
  NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
  if (!name.length) name = MxTxt(@"Аккаунт", @"Account");
  return [NSString stringWithFormat:MxTxt(@"Текущий: %@ · ••%04lld", @"Current: %@ · ••%04lld"),
      name, (long long)(account % 10000)];
}

- (void)keyboard:(NSNotification *)note {
  CGRect kb = [self.table convertRect:[note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
  self.keyboardInset = CGRectGetHeight(CGRectIntersection(self.table.bounds, kb));
  [self updateBottomInsets];
}

- (void)toggleSearch {
  self.search.hidden = !self.search.hidden;
  if (self.search.hidden) {
    [self.search resignFirstResponder];
    self.search.text = @"";
    [self rebuild];
  } else {
    [self.search becomeFirstResponder];
  }
}

- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text { [self rebuild]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)bar { [bar resignFirstResponder]; }

- (void)rebuild {
  NSString *q = [self.search.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSMutableArray<NSMutableArray *> *sections = [NSMutableArray array];
  NSMutableArray<NSString *> *titles = [NSMutableArray array];
  NSMutableArray<NSNumber *> *kinds = [NSMutableArray array];

  if (!q.length) {
    [sections addObject:[@[@[kGhostModeEnabled, MxTxt(@"Режим невидимки", @"Ghost mode"), @"eye.slash.fill", UIColor.systemPurpleColor]] mutableCopy]];
    [titles addObject:@""];
    [kinds addObject:@0];
  }

  NSMutableArray *main = [NSMutableArray array];
  for (NSArray *row in self.basic) {
    if (!q.length || [row[1] localizedCaseInsensitiveContainsString:q] ||
        (row.count > 4 && [row[4] localizedCaseInsensitiveContainsString:q])) {
      [main addObject:row];
    }
  }
  if (main.count) {
    [sections addObject:main];
    [titles addObject:MxTxt(@"Основные настройки", @"Main settings")];
    [kinds addObject:@1];
  }

  BOOL firstCategory = YES;
  for (NSArray *group in self.groups) {
    BOOL match = !q.length || [group[1] localizedCaseInsensitiveContainsString:q];
    NSMutableArray *children = [NSMutableArray array];
    for (NSArray *child in group[4]) {
      if (match || [child[1] localizedCaseInsensitiveContainsString:q]) [children addObject:child];
    }
    if (!children.count) continue;
    NSMutableArray *cardRows = [NSMutableArray arrayWithObject:group];
    if (q.length || [self.expanded containsIndex:[group[0] unsignedIntegerValue]]) {
      [cardRows addObjectsFromArray:children];
    }
    [sections addObject:cardRows];
    [titles addObject:firstCategory ? MxTxt(@"Какие действия скрывать", @"Hide activity") : @""];
    [kinds addObject:@2];
    firstCategory = NO;
  }

  if (!q.length || [MxTxt(@"Кто видит активность Исключения", @"Who sees activity Exceptions") localizedCaseInsensitiveContainsString:q]) {
    [sections addObject:[@[@[@"exceptions", MxTxt(@"Кто видит активность", @"Who sees activity"), @"person.2.fill", UIColor.systemBlueColor]] mutableCopy]];
    [titles addObject:MxTxt(@"Исключения", @"Exceptions")];
    [kinds addObject:@3];
  }

  self.sections = sections;
  self.titles = titles;
  self.sectionKinds = kinds;

  UILabel *empty = [UILabel new];
  empty.textAlignment = NSTextAlignmentCenter;
  empty.textColor = UIColor.secondaryLabelColor;
  empty.text = MxTxt(@"Ничего не найдено", @"Nothing found");
  self.table.backgroundView = sections.count ? nil : empty;
  [self.table reloadData];
}

- (NSString *)masterSubtitle {
  BOOL on = [NSUserDefaults.standardUserDefaults boolForKey:kGhostModeEnabled];
  NSString *status = on ? MxTxt(@"Включено", @"On") : MxTxt(@"Выключено", @"Off");
  return [NSString stringWithFormat:MxTxt(@"%@ · выбрано %lu из %lu", @"%@ · %lu of %lu selected"),
          status, (unsigned long)[self selection].count, (unsigned long)self.keys.count];
}

- (NSString *)counterTextForRow:(NSArray *)row {
  id key = row[0];
  if ([key isEqual:@"exceptions"]) {
    return [NSString stringWithFormat:@"%lu", (unsigned long)[MxGhostExceptions allForAccountId:self.ghostAccountId].count];
  }
  NSUInteger n = 0;
  for (NSArray *opt in row[4]) {
    if ([NSUserDefaults.standardUserDefaults boolForKey:opt[0]]) n++;
  }
  return [NSString stringWithFormat:MxTxt(@"%lu из %lu", @"%lu of %lu"), (unsigned long)n, (unsigned long)[row[4] count]];
}

// Lightweight in-place refresh for visible rows (no reloadData, preserves scroll & switch animations).
- (void)refreshVisibleState {
  for (NSIndexPath *path in [self.table indexPathsForVisibleRows]) {
    if (path.section >= (NSInteger)self.sections.count) continue;
    NSArray *rows = self.sections[path.section];
    if (path.row >= (NSInteger)rows.count) continue;
    MXGhostRowCell *cell = [self.table cellForRowAtIndexPath:path];
    if (!cell) continue;
    NSArray *row = rows[path.row];
    id key = row[0];
    if ([key isEqual:kGhostModeEnabled]) {
      cell.subtitleLabel.text = [self masterSubtitle];
      cell.subtitleLabel.hidden = NO;
      BOOL on = [NSUserDefaults.standardUserDefaults boolForKey:key];
      if (cell.toggleSwitch.on != on) [cell.toggleSwitch setOn:on animated:YES];
    } else if ([key isKindOfClass:NSNumber.class] || [key isEqual:@"exceptions"]) {
      cell.counterLabel.text = [self counterTextForRow:row];
      cell.accessibilityValue = cell.counterLabel.text;
    } else {
      BOOL on = [NSUserDefaults.standardUserDefaults boolForKey:key];
      if (cell.toggleSwitch.on != on) [cell.toggleSwitch setOn:on animated:YES];
    }
  }
}

- (void)changed {
  mxSyncSettingsToSharedGroup();
  [self.host markPendingChanges];
  [self updateBottomBarVisible:YES animated:YES];
  self.modes.selectedSegmentIndex = self.mode;
  [self refreshVisibleState];
}

- (void)applyChanges { [self.host presentApplyFrom:self]; }

- (void)presetChanged {
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  if (self.mode == 3) {
    self.custom = [self selection];
    [d setObject:self.custom.allObjects forKey:@"MxGhostCustomSelection"];
  }
  self.mode = self.modes.selectedSegmentIndex;
  NSSet *chosen = self.mode == 3 ? self.custom : self.presets[self.mode];
  for (NSString *key in self.keys) [d setBool:[chosen containsObject:key] forKey:key];
  [d setBool:[self.host anyGhostSubFeatureEnabled] forKey:kGhostModeEnabled];
  [self changed];
}

- (void)toggle:(UISwitch *)sender {
  NSString *key = objc_getAssociatedObject(sender, kMxSwitchKeyAssoc);
  if (!key) return;
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  if ([key isEqualToString:kGhostModeEnabled]) {
    if (sender.on && ![self.host anyGhostSubFeatureEnabled]) {
      [sender setOn:NO animated:YES];
      UIAlertController *a = [UIAlertController alertControllerWithTitle:self.title
        message:MxTxt(@"Сначала выберите режим или включите хотя бы одну настройку скрытия.", @"Choose a preset or enable at least one hidden activity first.")
        preferredStyle:UIAlertControllerStyleAlert];
      [a addAction:[UIAlertAction actionWithTitle:TGLoc(@"OK") style:UIAlertActionStyleDefault handler:nil]];
      [self presentViewController:a animated:YES completion:nil];
      return;
    }
    [d setBool:sender.on forKey:key];
  } else {
    [d setBool:sender.on forKey:key];
    if (sender.on && [key isEqualToString:kReadOnReply]) {
      [d setBool:YES forKey:kDisableMessageReadReceipt];
      [d setBool:YES forKey:kGhostModeEnabled];
    }
    if (!sender.on && [key isEqualToString:kDisableMessageReadReceipt]) [d setBool:NO forKey:kReadOnReply];
    if (sender.on && [[Mx ghostSubFeatureKeys] containsObject:key]) [d setBool:YES forKey:kGhostModeEnabled];
    if (![self.host anyGhostSubFeatureEnabled]) [d setBool:NO forKey:kGhostModeEnabled];
    self.mode = 3;
    self.custom = [self selection];
    [d setObject:self.custom.allObjects forKey:@"MxGhostCustomSelection"];
  }
  [self changed];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return self.sections.count; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section { return [self.sections[section] count]; }

- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
  return [self.titles[section] length] ? self.titles[section] : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section {
  if ([self.titles[section] length]) return UITableViewAutomaticDimension;
  if (section < (NSInteger)self.sectionKinds.count && self.sectionKinds[section].integerValue == 2) return 6.0;
  return CGFLOAT_MIN;
}

- (BOOL)isMaster:(NSInteger)section {
  return section < (NSInteger)self.sectionKinds.count && self.sectionKinds[section].integerValue == 0;
}

- (CGFloat)tableView:(UITableView *)table heightForFooterInSection:(NSInteger)section {
  if ([self isMaster:section]) return 54.0;
  NSInteger kind = section < (NSInteger)self.sectionKinds.count ? self.sectionKinds[section].integerValue : -1;
  if (kind == 2) return 6.0;
  return UITableViewAutomaticDimension;
}

- (UIView *)tableView:(UITableView *)table viewForFooterInSection:(NSInteger)section {
  if (![self isMaster:section]) return nil;
  UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, table.bounds.size.width, 54.0)];
  self.modes.frame = CGRectMake(16.0, 10.0, MAX(0, bar.bounds.size.width - 32.0), 34.0);
  self.modes.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  [bar addSubview:self.modes];
  return bar;
}

- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
  NSInteger kind = section < (NSInteger)self.sectionKinds.count ? self.sectionKinds[section].integerValue : -1;
  if (kind == 3) return MxTxt(@"Исключения для набора текста и прочтения хранятся отдельно для каждого аккаунта. Прежний общий список неактивен — добавьте нужных людей заново. Статус «В сети» настраивается сразу для всех.", @"Typing and read-receipt exceptions are separate for each account. The old shared list is inactive; add the people you need again. Online status applies to everyone.");
  if (kind == 1) return MxTxt(@"«Читать при ответе» и «Голосовые без отметки» работают и при выключенной невидимке.", @"Read on reply and Keep voice unplayed also work when Ghost mode is off.");
  return nil;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
  MXGhostRowCell *cell = [table dequeueReusableCellWithIdentifier:@"ghostRow" forIndexPath:path];
  NSArray *row = self.sections[path.section][path.row];
  id key = row[0];
  BOOL master = [key isEqual:kGhostModeEnabled];
  BOOL group = [key isKindOfClass:NSNumber.class];
  BOOL exceptions = [key isEqual:@"exceptions"];
  BOOL link = group || exceptions;
  BOOL isNested = !master && !link && (self.sectionKinds[path.section].integerValue == 2);

  cell.titleLabel.text = row[1];
  if (master) {
    cell.titleLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold]];
    cell.subtitleLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular]];
    cell.subtitleLabel.text = [self masterSubtitle];
    cell.subtitleLabel.hidden = NO;
    cell.iconSlotWidth.constant = 34.0;
    cell.minHeightConstraint.constant = 64.0;
    cell.topPadConstraint.constant = 13.0;
    cell.bottomPadConstraint.constant = -13.0;
    cell.separatorInset = UIEdgeInsetsMake(0, 62.0, 0, 0);
    [cell configureIconSymbol:row[2] color:row[3] size:34.0 cornerRadius:9.0 symbolSize:17.5];
  } else if (group) {
    cell.titleLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold]];
    cell.subtitleLabel.text = nil;
    cell.subtitleLabel.hidden = YES;
    cell.iconSlotWidth.constant = 28.0;
    cell.minHeightConstraint.constant = 52.0;
    cell.topPadConstraint.constant = 11.0;
    cell.bottomPadConstraint.constant = -11.0;
    cell.separatorInset = UIEdgeInsetsMake(0, 56.0, 0, 0);
    [cell configureIconSymbol:row[2] color:row[3] size:28.0 cornerRadius:7.0 symbolSize:15.0];
  } else if (exceptions) {
    cell.titleLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
    cell.subtitleLabel.text = [self ghostAccountDescription];
    cell.subtitleLabel.hidden = NO;
    cell.iconSlotWidth.constant = 28.0;
    cell.minHeightConstraint.constant = 52.0;
    cell.topPadConstraint.constant = 11.0;
    cell.bottomPadConstraint.constant = -11.0;
    cell.separatorInset = UIEdgeInsetsMake(0, 56.0, 0, 0);
    [cell configureIconSymbol:row[2] color:row[3] size:28.0 cornerRadius:7.0 symbolSize:15.0];
  } else {
    cell.titleLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:isNested ? 15.0 : 15.5 weight:UIFontWeightRegular]];
    cell.subtitleLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular]];
    if (!isNested && row.count > 4) {
      cell.subtitleLabel.text = row[4];
      cell.subtitleLabel.hidden = NO;
    } else {
      cell.subtitleLabel.text = nil;
      cell.subtitleLabel.hidden = YES;
    }
    cell.iconSlotWidth.constant = 28.0;
    cell.minHeightConstraint.constant = 50.0;
    cell.topPadConstraint.constant = 10.0;
    cell.bottomPadConstraint.constant = -10.0;
    cell.separatorInset = UIEdgeInsetsMake(0, 56.0, 0, 0);
    [cell configureIconSymbol:row[2] color:row[3] size:26.0 cornerRadius:6.5 symbolSize:14.0];
  }

  cell.backgroundColor = master ? [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
    return t.userInterfaceStyle == UIUserInterfaceStyleDark
        ? [UIColor colorWithRed:0.15 green:0.125 blue:0.205 alpha:1.0]
        : [UIColor colorWithRed:0.94 green:0.925 blue:1.0 alpha:1.0];
  }] : [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
    return t.userInterfaceStyle == UIUserInterfaceStyleDark
        ? [UIColor colorWithRed:0.11 green:0.11 blue:0.125 alpha:1.0]
        : UIColor.secondarySystemGroupedBackgroundColor;
  }];

  cell.selectionStyle = link ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;

  if (link) {
    cell.toggleSwitch.hidden = YES;
    cell.linkStack.hidden = NO;
    [cell activateAccessoryConstraints:cell.linkConstraints];
    BOOL open = group && ([self.expanded containsIndex:[key unsignedIntegerValue]] || self.search.text.length > 0);
    cell.counterLabel.text = [self counterTextForRow:row];
    cell.accessibilityValue = cell.counterLabel.text;
    [cell setChevronExpanded:open animated:NO];
  } else {
    cell.linkStack.hidden = YES;
    cell.toggleSwitch.hidden = NO;
    [cell activateAccessoryConstraints:cell.toggleConstraints];
    cell.counterLabel.text = nil;
    cell.accessibilityValue = nil;
    cell.toggleSwitch.accessibilityLabel = row[1];
    // Ensure target is attached only once across cell reuse.
    if (![cell.toggleSwitch allTargets].count) {
      [cell.toggleSwitch addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
    }
    objc_setAssociatedObject(cell.toggleSwitch, kMxSwitchKeyAssoc, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
    cell.toggleSwitch.on = [NSUserDefaults.standardUserDefaults boolForKey:key];
  }
  return cell;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
  [table deselectRowAtIndexPath:path animated:YES];
  if (self.isUpdatingCategories) return;
  id key = self.sections[path.section][path.row][0];
  if ([key isEqual:@"exceptions"]) {
    Mx *page = [Mx new];
    page.menuRoute = @(GHOST_EXCEPTIONS);
    page.menuParent = self.host;
    page.hasPendingChanges = self.host.hasPendingChanges;
    page.title = MxTxt(@"Исключения", @"Exceptions");
    [self.navigationController pushViewController:page animated:YES];
  } else if ([key isKindOfClass:NSNumber.class]) {
    NSUInteger i = [key unsignedIntegerValue];
    if (self.search.text.length) {
      self.search.text = @"";
      [self.search resignFirstResponder];
      [self.expanded addIndex:i];
      [self rebuild];
      return;
    }

    NSMutableArray *cardRows = self.sections[path.section];
    NSArray *group = cardRows.firstObject;
    NSArray *children = group[4];
    BOOL expanding = ![self.expanded containsIndex:i];
    if (expanding) [self.expanded addIndex:i];
    else [self.expanded removeIndex:i];

    MXGhostRowCell *headerCell = [table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:path.section]];
    [headerCell setChevronExpanded:expanding animated:YES];

    NSMutableArray<NSIndexPath *> *paths = [NSMutableArray arrayWithCapacity:children.count];
    for (NSUInteger r = 0; r < children.count; r++) {
      [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)(r + 1) inSection:path.section]];
    }

    self.isUpdatingCategories = YES;
    UITableViewRowAnimation anim = UIAccessibilityIsReduceMotionEnabled() ? UITableViewRowAnimationNone : UITableViewRowAnimationFade;
    [table beginUpdates];
    if (expanding) {
      [cardRows addObjectsFromArray:children];
      [table insertRowsAtIndexPaths:paths withRowAnimation:anim];
    } else {
      NSRange removeRange = NSMakeRange(1, cardRows.count - 1);
      [cardRows removeObjectsInRange:removeRange];
      [table deleteRowsAtIndexPaths:paths withRowAnimation:anim];
    }
    [table endUpdates];
    self.isUpdatingCategories = NO;
  }
}

@end
