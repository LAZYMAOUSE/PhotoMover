#import "PMTransferViewController.h"
#import "PMLibrary.h"
#import "PMSetupViewController.h"
#import "PMTransfer.h"

@implementation PMTransferViewController {
    PMTransfer *_transfer;
    NSSet<NSString *> *_ids;
    UILabel *_title, *_detail;
    UIProgressView *_overall, *_item;
    UITextView *_report;
    UIButton *_primary, *_secondary;
}

- (instancetype)initWithIdentifiers:(NSArray<NSString *> *)ids {
    if ((self = [super init])) {
        _ids = [NSSet setWithArray:ids];
        _transfer = [[PMTransfer alloc] initWithIdentifiers:ids host:PMComputer.host code:PMComputer.code];
        self.modalPresentationStyle = UIModalPresentationFullScreen;
    }
    return self;
}

- (UILabel *)labelWithStyle:(UIFontTextStyle)style color:(UIColor *)color {
    UILabel *l = [UILabel new];
    l.font = [UIFont preferredFontForTextStyle:style];
    l.adjustsFontForContentSizeCategory = YES;
    l.textColor = color;
    l.numberOfLines = 0;
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (UIButton *)buttonWithConfiguration:(UIButtonConfiguration *)c {
    c.buttonSize = UIButtonConfigurationSizeLarge;
    c.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    return [UIButton buttonWithConfiguration:c primaryAction:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _title = [self labelWithStyle:UIFontTextStyleTitle2 color:UIColor.labelColor];
    _detail = [self labelWithStyle:UIFontTextStyleSubheadline color:UIColor.secondaryLabelColor];
    _overall = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _item = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _item.progressTintColor = UIColor.secondaryLabelColor;
    _report = [UITextView new];
    _report.editable = NO;
    _report.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _report.textColor = UIColor.secondaryLabelColor;
    _primary = [self buttonWithConfiguration:UIButtonConfiguration.filledButtonConfiguration];
    _secondary = [self buttonWithConfiguration:UIButtonConfiguration.grayButtonConfiguration];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _overall, _detail, _item, _report, _primary, _secondary]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *width = [stack.widthAnchor constraintEqualToAnchor:g.widthAnchor constant:-48];
    width.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:g.topAnchor constant:48],
        [stack.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-16],
        [stack.centerXAnchor constraintEqualToAnchor:g.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:560], width,
    ]];

    _title.text = [NSString stringWithFormat:@"0 / %lu", (unsigned long)_ids.count];
    _detail.text = @"傳送時請讓這個畫面開著，螢幕不會自動關閉。";
    _primary.hidden = YES;
    [self button:_secondary title:@"停止" action:^(PMTransferViewController *me) {
        me->_secondary.enabled = NO;
        [me->_transfer cancel];
    }];

    __weak typeof(self) weak = self;
    _transfer.onUpdate = ^(NSUInteger index, NSUInteger total, NSString *detail, float fraction) {
        PMTransferViewController *me = weak;
        if (!me) return;
        me->_title.text = [NSString stringWithFormat:@"%lu / %lu", (unsigned long)index + 1, (unsigned long)total];
        me->_detail.text = detail;
        me->_overall.progress = (float)index / total;
        me->_item.progress = fraction;
    };
    _transfer.onFinish = ^(PMTransferResult *result) { [weak finished:result]; };
    [_transfer start];
}

- (void)button:(UIButton *)button title:(NSString *)title action:(void (^)(PMTransferViewController *me))action {
    UIButtonConfiguration *c = button.configuration;
    c.title = title;
    button.configuration = c;
    button.enabled = YES;
    button.hidden = NO;
    [button removeActionForIdentifier:@"tap" forControlEvents:UIControlEventTouchUpInside];
    __weak typeof(self) weak = self;
    [button addAction:[UIAction actionWithTitle:@"" image:nil identifier:@"tap" handler:^(UIAction *a) {
        if (weak) action(weak);
    }] forControlEvents:UIControlEventTouchUpInside];
}

- (void)finished:(PMTransferResult *)r {
    // 這個 block 之後不會再有更新，解除循環參照
    _transfer.onUpdate = nil;
    _transfer.onFinish = nil;
    _overall.progress = r.total ? (float)r.sent / r.total : 0;
    _item.hidden = YES;
    _title.text = r.stoppedReason ?: (r.failures.count ? @"傳送完成，部分失敗" : @"全部傳送完成");
    NSString *size = [NSByteCountFormatter stringFromByteCount:r.bytes countStyle:NSByteCountFormatterCountStyleFile];
    _detail.text = [NSString stringWithFormat:@"已存到電腦並核對無誤：%lu / %lu（%@）", (unsigned long)r.sent, (unsigned long)r.total, size];
    if (r.failures.count) {
        _report.text = [@"以下沒有傳成功，仍保留在手機：\n\n" stringByAppendingString:[r.failures componentsJoinedByString:@"\n"]];
    }
    [self button:_secondary title:@"完成" action:^(PMTransferViewController *me) {
        [me dismissViewControllerAnimated:YES completion:nil];
    }];
    NSUInteger ready = [self deletable].count;
    if (ready < r.sent) {
        _detail.text = [_detail.text stringByAppendingFormat:@"\n其中 %lu 張 iOS 不允許刪除，或剛剛又有變動，會留在手機。", (unsigned long)(r.sent - ready)];
    }
    [self offerDelete];
    if (r.sent > 0 && !r.stoppedReason) [self deleteNow]; // 中途停止時不自動刪，讓使用者自己按
}

/// 只算這一次傳的；以前選擇不刪的照片不會被一起帶進來。
- (NSArray<PHAsset *> *)deletable {
    NSMutableArray *out = [NSMutableArray array];
    for (PHAsset *a in [PMLibrary deletableAssets]) if ([_ids containsObject:a.localIdentifier]) [out addObject:a];
    return out;
}

- (void)offerDelete {
    NSUInteger n = [self deletable].count;
    _primary.hidden = n == 0;
    if (n == 0) return;
    [self button:_primary title:[NSString stringWithFormat:@"從手機刪除已傳好的 %lu 張", (unsigned long)n]
          action:^(PMTransferViewController *me) { [me deleteNow]; }];
}

- (void)deleteNow {
    NSArray *assets = [self deletable];
    if (assets.count == 0) return;
    _primary.enabled = NO;
    _secondary.enabled = NO;
    [PMLibrary deleteAssets:assets completion:^(BOOL deleted, NSError *error) {
        self->_secondary.enabled = YES;
        if (deleted) {
            self->_detail.text = [self->_detail.text stringByAppendingFormat:@"\n已從手機刪除 %lu 張，30 天內可在「最近刪除」救回。", (unsigned long)assets.count];
        }
        [self offerDelete]; // 使用者按「不允許」時保留按鈕，可以之後再刪
    }];
}
@end
