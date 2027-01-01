// A single reusable card for journal entries. Metadata never competes
// with message text for horizontal space.
@interface MXJournalCard : UITableViewCell
@property(nonatomic,strong) UIView *panel;
@property(nonatomic,strong) UIImageView *icon;
@property(nonatomic,strong) UIImageView *eventBadge;
@property(nonatomic,strong) UIImageView *photoPreview;
@property(nonatomic,strong) UILabel *peer;
@property(nonatomic,strong) UILabel *metadata;
@property(nonatomic,strong) UILabel *beforeLabel;
@property(nonatomic,strong) UILabel *beforeText;
@property(nonatomic,strong) UILabel *nowLabel;
@property(nonatomic,strong) UILabel *message;
@property(nonatomic,strong) UIButton *resetFiltersButton;
- (void)configure:(NSDictionary *)entry tab:(NSInteger)tab placeholder:(NSString *)placeholder expanded:(BOOL)expanded;
@end

// NSString ranges use UTF-16, matching NSAttributedString for emoji and Cyrillic.
static NSArray<NSValue *> *MXJournalWordRanges(NSString *text) {
  NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
  __block NSUInteger end = 0;
  [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByWords
      usingBlock:^(__unused NSString *word, NSRange range, __unused NSRange enclosing, __unused BOOL *stop) {
    if (range.location > end) [ranges addObject:[NSValue valueWithRange:NSMakeRange(end, range.location - end)]];
    [ranges addObject:[NSValue valueWithRange:range]];
    end = NSMaxRange(range);
  }];
  if (end < text.length) [ranges addObject:[NSValue valueWithRange:NSMakeRange(end, text.length - end)]];
  return ranges;
}

static NSArray<NSAttributedString *> *MXJournalWordDiff(NSString *before, NSString *after) {
  before = before ?: @""; after = after ?: @"";
  NSArray<NSValue *> *oldRanges = MXJournalWordRanges(before), *newRanges = MXJournalWordRanges(after);
  NSMutableAttributedString *oldText = [[NSMutableAttributedString alloc] initWithString:before
      attributes:@{NSForegroundColorAttributeName:UIColor.secondaryLabelColor}];
  NSMutableAttributedString *newText = [[NSMutableAttributedString alloc] initWithString:after
      attributes:@{NSForegroundColorAttributeName:UIColor.labelColor}];
  NSMutableIndexSet *removed = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, oldRanges.count)];
  NSMutableIndexSet *added = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, newRanges.count)];
  NSUInteger n = oldRanges.count, m = newRanges.count;
  // Bounded LCS preserves order and repeated words. Long texts use a linear fallback.
  if (n && m && n <= 256 && m <= 256) {
    NSUInteger width = m + 1;
    uint16_t *lcs = calloc((n + 1) * width, sizeof(uint16_t));
    if (lcs) {
      for (NSUInteger i = n; i-- > 0;) for (NSUInteger j = m; j-- > 0;) {
        BOOL equal = [[before substringWithRange:oldRanges[i].rangeValue] isEqualToString:[after substringWithRange:newRanges[j].rangeValue]];
        lcs[i * width + j] = equal ? lcs[(i + 1) * width + j + 1] + 1 : MAX(lcs[(i + 1) * width + j], lcs[i * width + j + 1]);
      }
      NSUInteger i = 0, j = 0;
      while (i < n && j < m) {
        if ([[before substringWithRange:oldRanges[i].rangeValue] isEqualToString:[after substringWithRange:newRanges[j].rangeValue]]) {
          [removed removeIndex:i++]; [added removeIndex:j++];
        } else if (lcs[(i + 1) * width + j] >= lcs[i * width + j + 1]) i++;
        else j++;
      }
      free(lcs);
    }
  } else {
    NSUInteger prefix = 0;
    while (prefix < MIN(n, m) && [[before substringWithRange:oldRanges[prefix].rangeValue] isEqualToString:[after substringWithRange:newRanges[prefix].rangeValue]]) {
      [removed removeIndex:prefix]; [added removeIndex:prefix]; prefix++;
    }
    while (n > prefix && m > prefix && [[before substringWithRange:oldRanges[n - 1].rangeValue] isEqualToString:[after substringWithRange:newRanges[m - 1].rangeValue]]) {
      [removed removeIndex:--n]; [added removeIndex:--m];
    }
  }
  UIColor *removedFill = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
    return [[UIColor.systemRedColor resolvedColorWithTraitCollection:traits] colorWithAlphaComponent:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.25 : 0.12];
  }];
  UIColor *addedFill = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
    return [[UIColor.systemGreenColor resolvedColorWithTraitCollection:traits] colorWithAlphaComponent:traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 0.25 : 0.14];
  }];
  [removed enumerateIndexesUsingBlock:^(NSUInteger index, __unused BOOL *stop) {
    [oldText addAttributes:@{NSBackgroundColorAttributeName:removedFill, NSStrikethroughStyleAttributeName:@(NSUnderlineStyleSingle)} range:oldRanges[index].rangeValue];
  }];
  [added enumerateIndexesUsingBlock:^(NSUInteger index, __unused BOOL *stop) {
    [newText addAttributes:@{NSBackgroundColorAttributeName:addedFill, NSUnderlineStyleAttributeName:@(NSUnderlineStyleSingle)} range:newRanges[index].rangeValue];
  }];
  return @[oldText, newText];
}

@implementation MXJournalCard
static UILabel *MXJournalLabel(CGFloat size, UIFontWeight weight, UIColor *color) {
  UILabel *label = [UILabel new];
  label.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:size weight:weight]];
  label.adjustsFontForContentSizeCategory = YES;
  label.textColor = color;
  label.numberOfLines = 0;
  return label;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)key {
  if (!(self = [super initWithStyle:style reuseIdentifier:key])) return nil;
  self.backgroundColor = UIColor.clearColor;
  self.selectionStyle = UITableViewCellSelectionStyleNone;
  self.contentView.backgroundColor = UIColor.clearColor;
  self.backgroundConfiguration = [UIBackgroundConfiguration clearConfiguration];
  self.selectedBackgroundView = [UIView new];
  self.selectedBackgroundView.backgroundColor = UIColor.clearColor;
  _panel = [UIView new];
  _panel.layer.cornerRadius = 22;
  _panel.layer.cornerCurve = kCACornerCurveContinuous;
  _panel.backgroundColor = [MXSettingsStyle cardBackgroundColor];
  _panel.translatesAutoresizingMaskIntoConstraints = NO;
  [self.contentView addSubview:_panel];
  _icon = [UIImageView new];
  _icon.contentMode = UIViewContentModeScaleAspectFill;
  _icon.clipsToBounds = YES;
  _eventBadge = [UIImageView new];
  _eventBadge.translatesAutoresizingMaskIntoConstraints = NO;
  [_panel addSubview:_eventBadge];
  _photoPreview = [UIImageView new];
  _photoPreview.contentMode = UIViewContentModeScaleAspectFit;
  _photoPreview.clipsToBounds = YES;
  _photoPreview.layer.cornerRadius = 12;
  _photoPreview.backgroundColor = UIColor.tertiarySystemFillColor;
  NSLayoutConstraint *previewHeight = [_photoPreview.heightAnchor constraintEqualToConstant:108];
  previewHeight.priority = UILayoutPriorityRequired - 1;
  previewHeight.active = YES;
  _peer = MXJournalLabel(15, UIFontWeightSemibold, UIColor.labelColor);
  _metadata = MXJournalLabel(12, UIFontWeightRegular, UIColor.secondaryLabelColor);
  _beforeLabel = MXJournalLabel(12, UIFontWeightSemibold, UIColor.secondaryLabelColor);
  _beforeText = MXJournalLabel(14, UIFontWeightRegular, UIColor.secondaryLabelColor);
  _nowLabel = MXJournalLabel(12, UIFontWeightSemibold, UIColor.systemTealColor);
  _message = MXJournalLabel(15, UIFontWeightRegular, UIColor.labelColor);
  UIStackView *title = [[UIStackView alloc] initWithArrangedSubviews:@[_peer, _metadata]];
  title.axis = UILayoutConstraintAxisVertical;
  title.spacing = 2;
  UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[_icon, title]];
  top.alignment = UIStackViewAlignmentCenter;
  top.spacing = 10;
  _resetFiltersButton = [UIButton buttonWithType:UIButtonTypeSystem];
  [_resetFiltersButton setTitle:MxTxt(@"Сбросить фильтры", @"Reset filters") forState:UIControlStateNormal];
  _resetFiltersButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
  _resetFiltersButton.hidden = YES;
  UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[
    top, _photoPreview, _nowLabel, _message, _beforeLabel, _beforeText, _resetFiltersButton
  ]];
  body.axis = UILayoutConstraintAxisVertical;
  body.spacing = 4;
  [body setCustomSpacing:11 afterView:top];
  [body setCustomSpacing:8 afterView:_message];
  body.translatesAutoresizingMaskIntoConstraints = NO;
  [_panel addSubview:body];
  [_panel bringSubviewToFront:_eventBadge];
  UIView *v = self.contentView;
  [NSLayoutConstraint activateConstraints:@[
    [_icon.widthAnchor constraintEqualToConstant:34],
    [_icon.heightAnchor constraintEqualToConstant:34],
    [_eventBadge.widthAnchor constraintEqualToConstant:16],
    [_eventBadge.heightAnchor constraintEqualToConstant:16],
    [_eventBadge.trailingAnchor constraintEqualToAnchor:_icon.trailingAnchor constant:3],
    [_eventBadge.bottomAnchor constraintEqualToAnchor:_icon.bottomAnchor constant:3],
    [_panel.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:16],
    [_panel.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-16],
    [_panel.topAnchor constraintEqualToAnchor:v.topAnchor constant:5],
    [_panel.bottomAnchor constraintEqualToAnchor:v.bottomAnchor constant:-5],
    [body.leadingAnchor constraintEqualToAnchor:_panel.leadingAnchor constant:16],
    [body.trailingAnchor constraintEqualToAnchor:_panel.trailingAnchor constant:-16],
    [body.topAnchor constraintEqualToAnchor:_panel.topAnchor constant:14],
    [body.bottomAnchor constraintEqualToAnchor:_panel.bottomAnchor constant:-14]
  ]];
  return self;
}
- (void)configure:(NSDictionary *)entry tab:(NSInteger)tab placeholder:(NSString *)placeholder expanded:(BOOL)expanded {
  BOOL edits = entry[@"oldText"] != nil && entry[@"newText"] != nil;
  UIColor *accent = !entry ? UIColor.systemIndigoColor : tab == 2 ? UIColor.systemGreenColor :
      edits ? UIColor.systemTealColor : UIColor.systemPinkColor;
  NSString *symbol = !entry ? @"tray" : tab == 2 ? @"person.fill" : edits ? @"pencil" : @"trash.fill";
  self.icon.layer.cornerRadius = entry ? 17 : 9;
  self.icon.image = entry ? mxJournalAvatar(entry[@"avatar"], entry[@"avatarName"], [entry[@"avatarPeer"] longLongValue])
                          : mxBadgedIconStyled(symbol, accent, 34.0, 9.0, 16.5, YES, self.traitCollection);
  self.eventBadge.hidden = !entry;
  self.eventBadge.image = entry ? mxBadgedIconStyled(symbol, accent, 16, 8, 8, NO, self.traitCollection) : nil;
  self.photoPreview.image = mxJournalThumbnail(entry[@"photoPreview"]);
  if (!self.photoPreview.image && [entry[@"mediaFile"] length] &&
      ([entry[@"mediaKind"] isEqualToString:@"photo"] || [entry[@"mediaKind"] isEqualToString:@"image"])) {
    self.photoPreview.image = mxJournalSavedMediaThumbnail(entry[@"mediaFile"]);
  }
  self.photoPreview.hidden = self.photoPreview.image == nil;
  self.icon.backgroundColor = UIColor.clearColor;
  self.peer.text = entry ? (entry[@"displayName"] ?: entry[@"peerName"] ?: entry[@"title"]) : MxTxt(@"Журнал", @"Journal");
  NSString *type = entry[@"type"];
  NSMutableArray *info = [NSMutableArray array];
  if (type.length) {
    [info addObject:[type isEqualToString:@"group"] ? MxTxt(@"Группа", @"Group") :
      [type isEqualToString:@"channel"] ? MxTxt(@"Канал", @"Channel") : MxTxt(@"Личный чат", @"Private chat")];
  }
  if ([entry[@"timeStr"] length]) [info addObject:entry[@"timeStr"]];
  NSString *mediaKind = entry[@"mediaKind"];
  if (mediaKind.length && !edits) {
    NSString *mediaName = ([mediaKind isEqualToString:@"photo"] || [mediaKind isEqualToString:@"image"]) ? MxTxt(@"фото", @"photo") :
      [mediaKind isEqualToString:@"video"] ? MxTxt(@"видео", @"video") :
      [mediaKind isEqualToString:@"voice"] ? MxTxt(@"голосовое", @"voice") :
      [mediaKind isEqualToString:@"audio"] ? MxTxt(@"аудио", @"audio") :
      [mediaKind isEqualToString:@"sticker"] ? MxTxt(@"стикер", @"sticker") : MxTxt(@"файл", @"file");
    [info addObject:[NSString stringWithFormat:MxTxt(@"Медиа сохранено: %@", @"Media saved: %@"), mediaName]];
  }
  self.metadata.text = [info componentsJoinedByString:@"  ·  "];
  self.metadata.hidden = !info.count;
  self.beforeLabel.hidden = !edits;
  self.beforeText.hidden = !edits || !expanded;
  self.nowLabel.hidden = !edits;
  self.accessibilityHint = edits ? MxTxt(@"Нажмите, чтобы показать или скрыть прежний текст", @"Tap to show or hide previous text") : nil;
  if (self.photoPreview.image) self.accessibilityHint = MxTxt(@"Нажмите, чтобы открыть превью фото", @"Tap to open photo preview");
  self.beforeLabel.text = expanded ? MxTxt(@"Было  ▴", @"Before  ▴") : MxTxt(@"Показать прежний текст  ▾", @"Show previous text  ▾");
  self.beforeText.attributedText = nil;
  self.message.attributedText = nil;
  self.beforeText.text = entry[@"oldText"];
  self.nowLabel.text = MxTxt(@"Стало", @"After");
  self.message.text = !entry ? placeholder : edits ? entry[@"newText"] : entry[@"subtitle"];
  self.message.textColor = entry ? UIColor.labelColor : UIColor.secondaryLabelColor;
  if (edits) {
    NSArray<NSAttributedString *> *diff = MXJournalWordDiff(entry[@"oldText"], entry[@"newText"]);
    self.beforeText.attributedText = diff[0];
    self.message.attributedText = diff[1];
    self.accessibilityHint = TGLoc(@"JOURNAL_DIFF_HINT");
  }
  self.accessibilityTraits = entry ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
  self.isAccessibilityElement = entry != nil;
  self.accessibilityValue = nil;
  if (entry) {
    NSString *peerText = [entry[@"peerName"] isKindOfClass:NSString.class] ? entry[@"peerName"] : @"";
    NSString *bodyText = self.message.text ?: @"";
    self.accessibilityLabel = peerText.length ? [NSString stringWithFormat:@"%@, %@", peerText, bodyText] : bodyText;
    if (edits && expanded) {
      self.accessibilityLabel = peerText.length ? peerText : MxTxt(@"Правка сообщения", @"Message edit");
      self.accessibilityValue = [NSString stringWithFormat:MxTxt(@"Было: %@. Стало: %@", @"Before: %@. After: %@"),
          self.beforeText.text ?: @"", bodyText];
    }
  } else {
    self.accessibilityLabel = placeholder;
  }
}
- (void)prepareForReuse {
  [super prepareForReuse];
  self.icon.image = nil;
  self.eventBadge.image = nil;
  self.photoPreview.image = nil;
  self.photoPreview.hidden = YES;
  self.beforeText.attributedText = nil;
  self.message.attributedText = nil;
  self.accessibilityLabel = nil;
  self.accessibilityValue = nil;
  self.accessibilityHint = nil;
}
- (void)setSelected:(BOOL)selected animated:(BOOL)animated {
  [super setSelected:selected animated:NO];
  self.panel.backgroundColor = [MXSettingsStyle cardBackgroundColor];
}
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
  [super setHighlighted:highlighted animated:NO];
  self.panel.backgroundColor = [MXSettingsStyle cardBackgroundColor];
}
@end
