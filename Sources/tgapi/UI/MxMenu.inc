// Included from Mx.m so routes share its section IDs and localization.
typedef NS_ENUM(NSInteger, MXMenuRoute) {
  MXJournal = 100, MXProtection, MXDebug, MXAll, MXSearch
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
@property(nonatomic, strong) UIView *rule;
@end

@implementation MXMenuCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)key {
  if (!(self = [super initWithStyle:style reuseIdentifier:key])) return nil;
  self.backgroundColor = UIColor.clearColor;
  self.selectionStyle = UITableViewCellSelectionStyleNone;
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitButton;
  _panel = [UIView new];
  _panel.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
  _panel.layer.cornerRadius = 24;
  _panel.layer.cornerCurve = kCACornerCurveContinuous;
  _panel.clipsToBounds = YES;
  [self.contentView addSubview:_panel];
  _badge = [UIImageView new];
  _badge.layer.cornerRadius = 6;
  _badge.clipsToBounds = YES;
  _badge.contentMode = UIViewContentModeScaleAspectFit;
  _heading = [UILabel new];
  _caption = [UILabel new];
  _heading.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont systemFontOfSize:14.5]];
  _caption.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont systemFontOfSize:12.5]];
  _caption.textColor = UIColor.secondaryLabelColor;
  _heading.numberOfLines = _caption.numberOfLines = 0;
  _heading.adjustsFontForContentSizeCategory = _caption.adjustsFontForContentSizeCategory = YES;
  UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[_heading, _caption]];
  labels.axis = UILayoutConstraintAxisVertical;
  labels.spacing = 2;
  UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward"]];
  arrow.tintColor = UIColor.tertiaryLabelColor;
  arrow.contentMode = UIViewContentModeScaleAspectFit;
  _rule = [UIView new];
  _rule.backgroundColor = UIColor.separatorColor;
  _panel.translatesAutoresizingMaskIntoConstraints = NO;
  for (UIView *v in @[_badge, labels, arrow, _rule]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [_panel addSubview:v];
  }
  UIView *body = self.contentView;
  NSLayoutConstraint *minimum = [_panel.heightAnchor constraintGreaterThanOrEqualToConstant:58];
  minimum.priority = 999;
  [NSLayoutConstraint activateConstraints:@[
    [_panel.topAnchor constraintEqualToAnchor:body.topAnchor],
    [_panel.bottomAnchor constraintEqualToAnchor:body.bottomAnchor],
    [_panel.leadingAnchor constraintEqualToAnchor:body.leadingAnchor constant:14],
    [_panel.trailingAnchor constraintEqualToAnchor:body.trailingAnchor constant:-14],
    minimum,
    [_badge.leadingAnchor constraintEqualToAnchor:_panel.leadingAnchor constant:16],
    [_badge.centerYAnchor constraintEqualToAnchor:_panel.centerYAnchor],
    [_badge.widthAnchor constraintEqualToConstant:28],
    [_badge.heightAnchor constraintEqualToConstant:28],
    [arrow.trailingAnchor constraintEqualToAnchor:_panel.trailingAnchor constant:-16],
    [arrow.centerYAnchor constraintEqualToAnchor:_panel.centerYAnchor],
    [arrow.widthAnchor constraintEqualToConstant:9],
    [arrow.heightAnchor constraintEqualToConstant:13],
    [labels.leadingAnchor constraintEqualToAnchor:_badge.trailingAnchor constant:12],
    [labels.trailingAnchor constraintEqualToAnchor:arrow.leadingAnchor constant:-9],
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
  self.panel.backgroundColor = highlighted ? UIColor.systemGray4Color : UIColor.secondarySystemGroupedBackgroundColor;
}
@end

@implementation MXMenuSource
- (void)refresh {
  self.groups = @[
    @[
      @[@(GHOST_MODE), @"eye.slash.fill", UIColor.systemPurpleColor, MxTxt(@"Невидимка", @"Ghost mode"), MxTxt(@"Онлайн, прочтение, набор текста и истории", @"Online, read receipts, typing and stories")],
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
      @[@(MXDebug), @"waveform.path.ecg", UIColor.systemPinkColor, MxTxt(@"Журнал отладки", @"Debug log"), MxTxt(@"События и диагностический отчёт", @"Events and diagnostic report")],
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
    [label.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:27],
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
  cell.accessibilityValue = row[4];
  cell.badge.image = mxBadgedIconStyled(row[1], row[2], 28.0, 7.0, 15.5, YES, cell.traitCollection);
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
