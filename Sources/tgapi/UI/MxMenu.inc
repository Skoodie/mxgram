// Included from Mx.m so routes share its section IDs and localization.
typedef NS_ENUM(NSInteger, MXMenuRoute) {
  MXJournal = 100, MXProtection, MXDebug, MXAll, MXSearch, MXOverlays, MXSafeMode, MXUpdates
};

@interface MXMenuSource : NSObject <UITableViewDelegate, UITableViewDataSource>
@property(nonatomic, weak) Mx *owner;
@property(nonatomic, copy) NSArray<NSArray<NSArray *> *> *groups;
- (void)refresh;
@end

@interface Mx (MenuRouting)
- (void)openMenuRoute:(NSInteger)route title:(NSString *)title;
@end

@interface MXMenuCell : UITableViewCell
@property(nonatomic, strong) UIView *panel;
@property(nonatomic, strong) UIImageView *badge;
@property(nonatomic, strong) UILabel *heading;
@property(nonatomic, strong) UILabel *caption;
@property(nonatomic, strong) UILabel *statusLabel;
@property(nonatomic, strong) UIView *rule;
@property(nonatomic, copy) NSString *iconSymbol;
@property(nonatomic, strong) UIColor *iconColor;
@end

@implementation MXMenuCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)key {
  if (!(self = [super initWithStyle:style reuseIdentifier:key])) return nil;
  self.backgroundColor = UIColor.clearColor;
  self.contentView.backgroundColor = UIColor.clearColor;
  self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
  self.selectionStyle = UITableViewCellSelectionStyleNone;
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitButton;
  _panel = [UIView new];
  _panel.backgroundColor = [MXSettingsStyle cardBackgroundColor];
  _panel.layer.cornerRadius = 22;
  _panel.layer.cornerCurve = kCACornerCurveContinuous;
  _panel.clipsToBounds = YES;
  [self.contentView addSubview:_panel];
  _badge = [UIImageView new];
  _badge.contentMode = UIViewContentModeScaleAspectFit;
  _heading = [UILabel new];
  _caption = [UILabel new];
  _heading.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium]];
  _caption.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont systemFontOfSize:12.5]];
  _caption.textColor = UIColor.secondaryLabelColor;
  _heading.numberOfLines = _caption.numberOfLines = 0;
  _heading.adjustsFontForContentSizeCategory = _caption.adjustsFontForContentSizeCategory = YES;
  UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[_heading, _caption]];
  labels.axis = UILayoutConstraintAxisVertical;
  labels.spacing = 2;
  _statusLabel = [UILabel new];
  _statusLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:13.0]];
  _statusLabel.textColor = UIColor.secondaryLabelColor;
  _statusLabel.adjustsFontForContentSizeCategory = YES;
  [_statusLabel setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  [_statusLabel setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  UIImageSymbolConfiguration *chevCfg = [UIImageSymbolConfiguration configurationWithPointSize:12.0 weight:UIImageSymbolWeightSemibold];
  UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward" withConfiguration:chevCfg]];
  arrow.tintColor = UIColor.tertiaryLabelColor;
  arrow.contentMode = UIViewContentModeScaleAspectFit;
  _rule = [UIView new];
  _rule.backgroundColor = UIColor.separatorColor;
  _panel.translatesAutoresizingMaskIntoConstraints = NO;
  for (UIView *v in @[_badge, labels, _statusLabel, arrow, _rule]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [_panel addSubview:v];
  }
  UIView *body = self.contentView;
  NSLayoutConstraint *minimum = [_panel.heightAnchor constraintGreaterThanOrEqualToConstant:58];
  minimum.priority = 999;
  [NSLayoutConstraint activateConstraints:@[
    [_panel.topAnchor constraintEqualToAnchor:body.topAnchor],
    [_panel.bottomAnchor constraintEqualToAnchor:body.bottomAnchor],
    [_panel.leadingAnchor constraintEqualToAnchor:body.leadingAnchor],
    [_panel.trailingAnchor constraintEqualToAnchor:body.trailingAnchor],
    minimum,
    [_badge.leadingAnchor constraintEqualToAnchor:_panel.leadingAnchor constant:16],
    [_badge.centerYAnchor constraintEqualToAnchor:_panel.centerYAnchor],
    [_badge.widthAnchor constraintEqualToConstant:28],
    [_badge.heightAnchor constraintEqualToConstant:28],
    [arrow.trailingAnchor constraintEqualToAnchor:_panel.trailingAnchor constant:-16],
    [arrow.centerYAnchor constraintEqualToAnchor:_panel.centerYAnchor],
    [arrow.widthAnchor constraintEqualToConstant:11],
    [arrow.heightAnchor constraintEqualToConstant:13],
    [_statusLabel.trailingAnchor constraintEqualToAnchor:arrow.leadingAnchor constant:-7],
    [_statusLabel.centerYAnchor constraintEqualToAnchor:_panel.centerYAnchor],
    [labels.leadingAnchor constraintEqualToAnchor:_badge.trailingAnchor constant:12],
    [labels.trailingAnchor constraintLessThanOrEqualToAnchor:_statusLabel.leadingAnchor constant:-8],
    [labels.centerYAnchor constraintEqualToAnchor:_panel.centerYAnchor],
    [labels.topAnchor constraintGreaterThanOrEqualToAnchor:_panel.topAnchor constant:10],
    [labels.bottomAnchor constraintLessThanOrEqualToAnchor:_panel.bottomAnchor constant:-10],
    [_rule.leadingAnchor constraintEqualToAnchor:labels.leadingAnchor],
    [_rule.trailingAnchor constraintEqualToAnchor:_panel.trailingAnchor],
    [_rule.bottomAnchor constraintEqualToAnchor:_panel.bottomAnchor],
    [_rule.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale]
  ]];
  return self;
}
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
  [super setHighlighted:highlighted animated:animated];
  self.panel.backgroundColor = highlighted ? UIColor.systemGray4Color : [MXSettingsStyle cardBackgroundColor];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
  [super traitCollectionDidChange:previousTraitCollection];
  if (!self.iconSymbol.length) return;
  if (@available(iOS 13.0, *)) {
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
      self.badge.image = mxBadgedIconStyled(self.iconSymbol, self.iconColor, 28.0, 7.0, 15.0, YES, self.traitCollection);
    }
  }
}
@end

@implementation MXMenuSource
- (void)refresh {
  self.groups = @[
    @[
      @[@(GHOST_MODE), @"eye.slash.fill", UIColor.systemPurpleColor, MxTxt(@"Невидимка", @"Ghost mode"), MxTxt(@"Онлайн, прочтение, набор текста и истории", @"Online, read receipts, typing and stories")],
      @[@(GHOST_EXCEPTIONS), @"person.2.fill", UIColor.systemBlueColor, TGLoc(@"MX82_GHOST_EXCEPTIONS"), TGLoc(@"MX82_GHOST_EXCEPTIONS_HINT")],
      @[@(MXJournal), @"clock.arrow.circlepath", UIColor.systemTealColor, MxTxt(@"Журнал сообщений", @"Saved messages"), MxTxt(@"Удалённые и изменённые сообщения", @"Deleted and edited messages")],
      @[@(MXProtection), @"lock.shield.fill", UIColor.systemRedColor, MxTxt(@"Защита сообщений", @"Message protection"), MxTxt(@"Выбор аккаунта и защищённых чатов", @"Accounts and protected chats")]
    ],
    @[
      @[@(MESSAGES), @"bubble.left.and.bubble.right.fill", UIColor.systemBlueColor, MxTxt(@"Сообщения", @"Messages"), MxTxt(@"Антиудаление, история правок и уведомления", @"Deletion, edits and notifications")],
      @[@(CONTENT), @"person.crop.square.fill", UIColor.systemGreenColor, MxTxt(@"Профили и истории", @"Profiles and stories"), MxTxt(@"Контент и изменения профилей", @"Content and profile changes")],
      @[@(MEDIA), @"photo.on.rectangle", UIColor.systemOrangeColor, MxTxt(@"Медиа", @"Media"), MxTxt(@"Загрузка файлов, звонки и видео", @"Downloads, calls and video")],
      @[@(LANGUAGE), @"globe", UIColor.systemTealColor, MxTxt(@"Язык", @"Language"), MxTxt(@"Язык интерфейса MxGram", @"MxGram interface language")]
    ],
    @[
      @[@(TOOLS), @"wrench.and.screwdriver.fill", UIColor.systemIndigoColor, MxTxt(@"Инструменты", @"Tools"), MxTxt(@"Совместимость, геопозиция и резервные копии", @"Compatibility, location and backups")],
      @[@(MXOverlays), @"eye.slash", UIColor.systemGrayColor, MxTxt(@"Кнопки вне меню", @"Buttons outside menu"), MxTxt(@"Скрыть все или выбрать по отдельности", @"Hide all or toggle individually")],
      @[@(MXSafeMode), @"power.circle.fill", UIColor.systemOrangeColor, MxTxt(@"Безопасный режим на один запуск", @"Safe mode for one launch"), MxTxt(@"Основные хуки Mx отключатся; App Group и NSE останутся", @"Skip main Mx hooks; keep App Group and NSE")],
      @[@(MXDebug), @"waveform.path.ecg", UIColor.systemPinkColor, MxTxt(@"Журнал отладки", @"Debug log"), MxTxt(@"События и диагностический отчёт", @"Events and diagnostic report")],
      @[@(MXUpdates), @"arrow.down.circle", UIColor.systemBlueColor, TGLoc(@"MX_UPDATES_TITLE"), TGLoc(@"MX_UPDATES_HINT")],
      @[@(MXAll), @"slider.horizontal.3", UIColor.systemGrayColor, MxTxt(@"Все настройки", @"All settings"), MxTxt(@"Полный список, новости и версия MxGram", @"Full list, news and MxGram version")]
    ]
  ];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return self.groups.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.groups[section].count; }
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
  UIView *header = [UIView new];
  UILabel *label = [UILabel new];
  label.text = @[MxTxt(@"Конфиденциальность", @"Privacy"), MxTxt(@"Чаты и интерфейс", @"Chats and interface"), MxTxt(@"Дополнительно", @"More")][section];
  label.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:11.5]];
  label.textColor = UIColor.secondaryLabelColor;
  label.accessibilityTraits = UIAccessibilityTraitHeader;
  label.translatesAutoresizingMaskIntoConstraints = NO;
  [header addSubview:label];
  [NSLayoutConstraint activateConstraints:@[
    [label.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:11],
    [label.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-6]
  ]];
  return header;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
  return 32 + [[UIFontMetrics defaultMetrics] scaledValueForValue:14];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
  MXMenuCell *cell = [tableView dequeueReusableCellWithIdentifier:@"mx.menu" forIndexPath:path];
  NSArray *row = self.groups[path.section][path.row];
  cell.heading.text = row[3];
  cell.caption.text = row[4];
  cell.accessibilityLabel = row[3];
  cell.iconSymbol = row[1];
  cell.iconColor = row[2];
  cell.badge.image = mxBadgedIconStyled(row[1], row[2], 28.0, 7.0, 15.0, YES, cell.traitCollection);
  NSInteger routeId = [row[0] integerValue];
  NSString *status = @"";
  if (routeId == GHOST_MODE) {
    BOOL on = [[NSUserDefaults standardUserDefaults] boolForKey:kGhostModeEnabled];
    status = on ? MxTxt(@"Вкл.", @"On") : MxTxt(@"Выкл.", @"Off");
  } else if (routeId == MXDebug) {
    BOOL on = MxDebugLogIsEnabled();
    status = on ? MxTxt(@"Активен", @"On") : MxTxt(@"Выкл.", @"Off");
  } else if (routeId == LANGUAGE) {
    status = mxIsRussian() ? @"Русский" : @"English";
  }
  cell.statusLabel.text = status;
  cell.statusLabel.hidden = (status.length == 0);
  cell.accessibilityValue = status.length ? [NSString stringWithFormat:@"%@, %@", row[4], status] : row[4];
  BOOL last = path.row + 1 == (NSInteger)self.groups[path.section].count;
  cell.panel.layer.maskedCorners = (path.row == 0 ? kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner : 0)
                                 | (last ? kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner : 0);
  cell.rule.hidden = last;
  return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
  [tableView deselectRowAtIndexPath:path animated:YES];
  NSArray *row = self.groups[path.section][path.row];
  [self.owner openMenuRoute:[row[0] integerValue] title:row[3]];
}
@end
