// Ghost settings use existing keys. Layout order never determines a preference key.
@interface MXGhostPanel : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property(nonatomic,weak) Mx *host;
@property(nonatomic,strong) UITableView *table;
@property(nonatomic,strong) UISearchBar *search;
@property(nonatomic,strong) UIButton *apply;
@property(nonatomic,strong) UISegmentedControl *modes;
@property(nonatomic,strong) NSMutableIndexSet *expanded;
@property(nonatomic,copy) NSArray *basic, *groups, *sections, *titles;
@property(nonatomic,copy) NSArray<NSString *> *keys;
@property(nonatomic,copy) NSArray<NSSet *> *presets;
@property(nonatomic,copy) NSSet *custom;
@property(nonatomic) NSInteger mode;
@end

@implementation MXGhostPanel
- (void)prepareOptions {
  self.basic = @[
    @[kDisableOnlineStatus,MxTxt(@"Скрыть онлайн",@"Hide online status"),@"wifi.slash",UIColor.systemGreenColor],
    @[kDisableTypingStatus,MxTxt(@"Скрыть набор текста",@"Hide typing"),@"ellipsis.bubble.fill",UIColor.systemBlueColor],
    @[kDisableMessageReadReceipt,MxTxt(@"Скрыть прочтение",@"Hide read receipts"),@"checkmark.circle",UIColor.systemIndigoColor,
      MxTxt(@"Не отправлять отметку о прочтении",@"Keep read receipts private")],
    @[kDisableStoriesReadReceipt,MxTxt(@"Скрыть просмотр историй",@"Hide story views"),@"eye.slash.fill",UIColor.systemPinkColor],
    @[kReadOnReply,MxTxt(@"Читать при ответе",@"Read on reply"),@"arrowshape.turn.up.left.fill",UIColor.systemBlueColor,
      MxTxt(@"Отметить чат прочитанным после ответа",@"Mark as read when you reply")],
    @[kKeepVoiceUnplayed,MxTxt(@"Голосовые без отметки",@"Keep voice unplayed"),@"waveform",UIColor.systemTealColor,
      MxTxt(@"Для голосовых и видеокружков",@"Voice and video messages")]
  ];
  self.groups = @[
    @[@0,MxTxt(@"Запись и звонки",@"Recording and calls"),@"mic.fill",UIColor.systemRedColor,@[
      @[kDisableRecordingVoiceStatus,MxTxt(@"Запись голосовых",@"Recording voice messages")],
      @[kDisableRecordingVideoStatus,MxTxt(@"Запись видео",@"Recording video")],
      @[kDisableRecordingRoundVideoStatus,MxTxt(@"Запись кружочков",@"Recording video messages")],
      @[kDisableSpeakingInGroupCallStatus,MxTxt(@"Речь в групповом звонке",@"Speaking in group calls")]]],
    @[@1,MxTxt(@"Загрузка файлов",@"Uploads"),@"arrow.up.circle.fill",UIColor.systemOrangeColor,@[
      @[kDisableUploadingPhotoStatus,MxTxt(@"Фото",@"Photos")],
      @[kDisableUploadingVideoStatus,MxTxt(@"Видео",@"Videos")],
      @[kDisableUploadingVoiceStatus,MxTxt(@"Голосовые",@"Voice messages")],
      @[kDisableUploadingRoundVideoStatus,MxTxt(@"Кружочки",@"Video messages")],
      @[kDisableUploadingFileStatus,MxTxt(@"Документы",@"Documents")]]],
    @[@2,MxTxt(@"Стикеры и эмодзи",@"Stickers and emoji"),@"face.smiling",UIColor.systemOrangeColor,@[
      @[kDisableChoosingStickerStatus,MxTxt(@"Выбор стикера",@"Choosing stickers")],
      @[kDisableEmojiInteractionStatus,MxTxt(@"Взаимодействие с эмодзи",@"Emoji interaction")],
      @[kDisableEmojiAcknowledgementStatus,MxTxt(@"Реакции на эмодзи",@"Emoji reactions")]]],
    @[@3,MxTxt(@"Другие действия",@"Other actions"),@"slider.horizontal.3",UIColor.systemIndigoColor,@[
      @[kDisableChoosingLocationStatus,MxTxt(@"Выбор геопозиции",@"Choosing a location")],
      @[kDisableChoosingContactStatus,MxTxt(@"Выбор контакта",@"Choosing a contact")],
      @[kDisablePlayingGameStatus,MxTxt(@"Игры",@"Playing games")]]]
  ];
  self.keys = [[Mx ghostSubFeatureKeys] arrayByAddingObjectsFromArray:@[kReadOnReply,kKeepVoiceUnplayed]];
  NSMutableSet *maximum = [NSMutableSet setWithArray:self.keys];
  [maximum removeObject:kReadOnReply]; // Don't send read receipts on reply in Maximum.
  self.presets = @[
    [NSSet setWithArray:@[kDisableOnlineStatus,kDisableTypingStatus]],
    [NSSet setWithArray:@[kDisableOnlineStatus,kDisableTypingStatus,kDisableMessageReadReceipt,
      kDisableStoriesReadReceipt,kKeepVoiceUnplayed,kDisableRecordingVoiceStatus,
      kDisableRecordingVideoStatus,kDisableRecordingRoundVideoStatus,kDisableUploadingPhotoStatus,kDisableUploadingVideoStatus]],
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
  for (NSString *key in self.keys) if ([NSUserDefaults.standardUserDefaults boolForKey:key]) [set addObject:key];
  return set;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSearch target:self action:@selector(toggleSearch)];
  self.expanded = [NSMutableIndexSet indexSet];
  [self prepareOptions];
  self.search = [UISearchBar new];
  self.search.searchBarStyle = UISearchBarStyleMinimal;
  self.search.delegate = self;
  self.search.placeholder = MxTxt(@"Поиск настройки",@"Find a setting");
  self.search.hidden = YES;
  self.modes = [[UISegmentedControl alloc] initWithItems:@[MxTxt(@"Обычный",@"Basic"),MxTxt(@"Скрытный",@"Stealth"),MxTxt(@"Максимум",@"Max"),MxTxt(@"Свой",@"Custom")]];
  self.modes.selectedSegmentIndex = self.mode;
  [self.modes setTitleTextAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:12 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
  [self.modes addTarget:self action:@selector(presetChanged) forControlEvents:UIControlEventValueChanged];
  self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
  self.table.rowHeight = UITableViewAutomaticDimension;
  self.table.estimatedRowHeight = 53;
  self.table.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
  self.table.dataSource = self;
  self.table.delegate = self;
  self.apply = [UIButton buttonWithType:UIButtonTypeSystem];
  [self.apply setTitle:MxTxt(@"Применить и перезапустить",@"Apply and restart") forState:UIControlStateNormal];
  [self.apply setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
  self.apply.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
  self.apply.backgroundColor = UIColor.systemIndigoColor;
  self.apply.layer.cornerRadius = 23;
  [self.apply addTarget:self action:@selector(applyChanges) forControlEvents:UIControlEventTouchUpInside];
  UIView *bottom = [UIView new];
  [bottom addSubview:self.apply];
  self.apply.translatesAutoresizingMaskIntoConstraints = NO;
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[self.search,self.table,bottom]];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:stack];
  UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
  NSLayoutConstraint *height = [bottom.heightAnchor constraintEqualToConstant:62];
  height.priority = 999;
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:safe.topAnchor],
    [stack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
    [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
    [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
    height,[self.apply.heightAnchor constraintEqualToConstant:46],
    [self.apply.centerYAnchor constraintEqualToAnchor:bottom.centerYAnchor],
    [self.apply.leadingAnchor constraintEqualToAnchor:bottom.leadingAnchor constant:16],
    [self.apply.trailingAnchor constraintEqualToAnchor:bottom.trailingAnchor constant:-16]
  ]];
  bottom.hidden = !self.host.hasPendingChanges;
  [self rebuild];
}
- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  self.apply.superview.hidden = !self.host.hasPendingChanges;
  [self.table reloadData];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboard:) name:UIKeyboardWillChangeFrameNotification object:nil];
}
- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  [NSNotificationCenter.defaultCenter removeObserver:self name:UIKeyboardWillChangeFrameNotification object:nil];
  self.table.contentInset = UIEdgeInsetsZero;
}
- (void)keyboard:(NSNotification *)note {
  CGRect kb = [self.table convertRect:[note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
  self.table.contentInset = UIEdgeInsetsMake(0,0,CGRectGetHeight(CGRectIntersection(self.table.bounds,kb)),0);
}
- (void)toggleSearch {
  self.search.hidden = !self.search.hidden;
  if (self.search.hidden) {
    [self.search resignFirstResponder];
    self.search.text = @"";
    [self rebuild];
  } else [self.search becomeFirstResponder];
}
- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text { [self rebuild]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)bar { [bar resignFirstResponder]; }
- (void)rebuild {
  NSString *q = [self.search.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSMutableArray *sections = [NSMutableArray array], *titles = [NSMutableArray array];
  if (!q.length) {
    [sections addObject:@[@[kGhostModeEnabled,MxTxt(@"Режим невидимки",@"Ghost mode"),@"eye.slash.fill",UIColor.systemPurpleColor]]];
    [titles addObject:@""];
  }
  NSMutableArray *main = [NSMutableArray array], *more = [NSMutableArray array];
  for (NSArray *row in self.basic) {
    if (!q.length || [row[1] localizedCaseInsensitiveContainsString:q] ||
        (row.count > 4 && [row[4] localizedCaseInsensitiveContainsString:q])) [main addObject:row];
  }
  for (NSArray *group in self.groups) {
    BOOL match = !q.length || [group[1] localizedCaseInsensitiveContainsString:q];
    NSMutableArray *children = [NSMutableArray array];
    for (NSArray *child in group[4]) {
      if (match || [child[1] localizedCaseInsensitiveContainsString:q]) [children addObject:child];
    }
    if (!children.count) continue;
    [more addObject:group];
    if (q.length || [self.expanded containsIndex:[group[0] unsignedIntegerValue]]) [more addObjectsFromArray:children];
  }
  if (main.count) { [sections addObject:main]; [titles addObject:MxTxt(@"Основные настройки",@"Main settings")]; }
  if (more.count) { [sections addObject:more]; [titles addObject:MxTxt(@"Какие действия скрывать",@"Hide activity")]; }
  if (!q.length || [MxTxt(@"Кто видит активность Исключения",@"Who sees activity Exceptions") localizedCaseInsensitiveContainsString:q]) {
    [sections addObject:@[@[@"exceptions",MxTxt(@"Кто видит активность",@"Who sees activity"),@"person.2.fill",UIColor.systemBlueColor]]];
    [titles addObject:MxTxt(@"Исключения",@"Exceptions")];
  }
  self.sections = sections;
  self.titles = titles;
  UILabel *empty = [UILabel new];
  empty.textAlignment = NSTextAlignmentCenter;
  empty.textColor = UIColor.secondaryLabelColor;
  empty.text = MxTxt(@"Ничего не найдено",@"Nothing found");
  self.table.backgroundView = sections.count ? nil : empty;
  [self.table reloadData];
}
- (void)changed {
  mxSyncSettingsToSharedGroup();
  [self.host markPendingChanges];
  self.apply.superview.hidden = NO;
  self.modes.selectedSegmentIndex = self.mode;
  [self.table reloadData];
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
  NSString *key = objc_getAssociatedObject(sender,kMxSwitchKeyAssoc);
  if (!key) return;
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  if ([key isEqualToString:kGhostModeEnabled]) {
    if (sender.on && ![self.host anyGhostSubFeatureEnabled]) {
      [sender setOn:NO animated:YES];
      UIAlertController *a = [UIAlertController alertControllerWithTitle:self.title
        message:MxTxt(@"Сначала выберите режим или включите хотя бы одну настройку скрытия.",@"Choose a preset or enable at least one hidden activity first.")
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
- (BOOL)isMaster:(NSInteger)section {
  return [self.sections[section][0][0] isEqual:kGhostModeEnabled];
}
- (CGFloat)tableView:(UITableView *)table heightForFooterInSection:(NSInteger)section {
  return [self isMaster:section] ? 50 : UITableViewAutomaticDimension;
}
- (UIView *)tableView:(UITableView *)table viewForFooterInSection:(NSInteger)section {
  if (![self isMaster:section]) return nil;
  UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0,0,table.bounds.size.width,50)];
  self.modes.frame = CGRectMake(16,12,MAX(0,bar.bounds.size.width-32),34);
  self.modes.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  [bar addSubview:self.modes];
  return bar;
}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
  id first = self.sections[section][0][0];
  if ([first isEqual:@"exceptions"]) return MxTxt(@"Исключения действуют для набора текста и прочтения. Статус «В сети» настраивается сразу для всех.",@"Exceptions apply to typing and read receipts. Online status applies to everyone.");
  if ([first isEqual:kDisableOnlineStatus]) return MxTxt(@"«Читать при ответе» и «Голосовые без отметки» работают и при выключенной невидимке.",@"Read on reply and Keep voice unplayed also work when Ghost mode is off.");
  return nil;
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
  NSArray *row = self.sections[path.section][path.row];
  id key = row[0];
  BOOL master = [key isEqual:kGhostModeEnabled];
  BOOL group = [key isKindOfClass:NSNumber.class];
  BOOL exceptions = [key isEqual:@"exceptions"];
  BOOL link = group || exceptions;
  NSString *reuse = link ? @"ghostLink" : @"ghostToggle";
  UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:reuse];
  if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuse];
  UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
  c.text = row[1];
  c.textProperties.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:master ? 16 : 15 weight:master ? UIFontWeightSemibold : UIFontWeightRegular]];
  c.secondaryTextProperties.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[UIFont systemFontOfSize:12.5]];
  c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
  c.textProperties.numberOfLines = 0;
  c.secondaryTextProperties.numberOfLines = 0;
  c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(master ? 14 : 11,row.count == 2 ? 52 : 14,master ? 14 : 11,10);
  if (row.count >= 4) {
    c.image = mxBadgedIcon(row[2],row[3]);
    c.imageProperties.reservedLayoutSize = CGSizeMake(27,27);
  }
  if (master) {
    BOOL on = [NSUserDefaults.standardUserDefaults boolForKey:key];
    NSString *status = on ? MxTxt(@"Включено",@"On") : MxTxt(@"Выключено",@"Off");
    c.secondaryText = [NSString stringWithFormat:MxTxt(@"%@ · выбрано %lu из %lu",@"%@ · %lu of %lu selected"),status,(unsigned long)[self selection].count,(unsigned long)self.keys.count];
  } else if (!link && row.count > 4) c.secondaryText = row[4];
  cell.contentConfiguration = c;
  cell.backgroundColor = master ? [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t){
    return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.15 green:0.125 blue:0.205 alpha:1] : [UIColor colorWithRed:0.94 green:0.925 blue:1 alpha:1];
  }] : UIColor.secondarySystemGroupedBackgroundColor;
  cell.selectionStyle = link ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
  if (link) {
    BOOL open = group && ([self.expanded containsIndex:[key unsignedIntegerValue]] || self.search.text.length);
    UILabel *label = [UILabel new];
    label.textColor = UIColor.secondaryLabelColor;
    label.font = [UIFont systemFontOfSize:13];
    if (exceptions) label.text = [NSString stringWithFormat:@"%lu",(unsigned long)[MxGhostExceptions all].count];
    else {
      NSUInteger n = 0;
      for (NSArray *opt in row[4]) if ([NSUserDefaults.standardUserDefaults boolForKey:opt[0]]) n++;
      label.text = [NSString stringWithFormat:MxTxt(@"%lu из %lu",@"%lu of %lu"),(unsigned long)n,(unsigned long)[row[4] count]];
    }
    UIImageView *arrow = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:open ? @"chevron.down" : @"chevron.forward" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
    arrow.tintColor = UIColor.tertiaryLabelColor;
    UIStackView *accessory = [[UIStackView alloc] initWithArrangedSubviews:@[label,arrow]];
    accessory.spacing = 7;
    accessory.alignment = UIStackViewAlignmentCenter;
    accessory.frame = (CGRect){CGPointZero,[accessory systemLayoutSizeFittingSize:UILayoutFittingCompressedSize]};
    cell.accessoryView = accessory;
    cell.accessibilityValue = label.text;
  } else {
    UISwitch *sw = (UISwitch *)cell.accessoryView;
    if (!sw) {
      sw = [UISwitch new];
      [sw addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
      cell.accessoryView = sw;
    }
    sw.accessibilityLabel = row[1];
    objc_setAssociatedObject(sw,kMxSwitchKeyAssoc,key,OBJC_ASSOCIATION_COPY_NONATOMIC);
    sw.on = [NSUserDefaults.standardUserDefaults boolForKey:key];
  }
  return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
  [table deselectRowAtIndexPath:path animated:YES];
  id key = self.sections[path.section][path.row][0];
  if ([key isEqual:@"exceptions"]) {
    Mx *page = [Mx new];
    page.menuRoute = @(GHOST_EXCEPTIONS);
    page.menuParent = self.host;
    page.hasPendingChanges = self.host.hasPendingChanges;
    page.title = MxTxt(@"Исключения",@"Exceptions");
    [self.navigationController pushViewController:page animated:YES];
  } else if ([key isKindOfClass:NSNumber.class]) {
    NSUInteger i = [key unsignedIntegerValue];
    if (self.search.text.length) {
      self.search.text = @"";
      [self.search resignFirstResponder];
      [self.expanded addIndex:i];
    } else if ([self.expanded containsIndex:i]) [self.expanded removeIndex:i];
    else [self.expanded addIndex:i];
    [self rebuild];
  }
}
@end
