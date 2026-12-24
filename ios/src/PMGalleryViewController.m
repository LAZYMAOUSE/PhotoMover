#import "PMGalleryViewController.h"
#import "PMLibrary.h"
#import "PMSetupViewController.h"
#import "PMTransferViewController.h"

@interface PMPhotoCell : UICollectionViewCell
@property NSString *identifier;
@property (readonly) UIImageView *image, *check;
@property (readonly) UILabel *badge;
@end

@implementation PMPhotoCell
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.contentView.clipsToBounds = YES;
        self.contentView.backgroundColor = UIColor.secondarySystemBackgroundColor;
        _image = [[UIImageView alloc] initWithFrame:self.contentView.bounds];
        _image.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _image.contentMode = UIViewContentModeScaleAspectFill;
        [self.contentView addSubview:_image];
        _badge = [UILabel new];
        _badge.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        _badge.textColor = UIColor.whiteColor;
        _badge.shadowColor = [UIColor colorWithWhite:0 alpha:0.6];
        _badge.shadowOffset = CGSizeMake(0, 1);
        [self.contentView addSubview:_badge];
        UIImageSymbolConfiguration *c = [[UIImageSymbolConfiguration configurationWithPointSize:22]
            configurationByApplyingConfiguration:[UIImageSymbolConfiguration configurationWithPaletteColors:@[UIColor.whiteColor, UIColor.systemBlueColor]]];
        _check = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.circle.fill" withConfiguration:c]];
        [self.contentView addSubview:_check];
        self.isAccessibilityElement = YES;
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.contentView.bounds.size, c = _check.intrinsicContentSize;
    _badge.frame = CGRectMake(5, s.height - 21, s.width - 10, 16);
    _check.frame = CGRectMake(s.width - c.width - 5, 5, c.width, c.height);
}
- (void)updateConfigurationUsingState:(UICellConfigurationState *)state {
    [super updateConfigurationUsingState:state];
    _check.hidden = !state.isSelected;
    _image.alpha = state.isSelected ? 0.65 : 1;
}
@end

@interface PMGalleryViewController () <UICollectionViewDataSource, UICollectionViewDelegate, PHPhotoLibraryChangeObserver>
@end

@implementation PMGalleryViewController {
    UICollectionView *_grid;
    UISegmentedControl *_filter;
    UILabel *_empty;
    UIButton *_send, *_pending;
    PHFetchResult<PHAsset *> *_assets;
    PHCachingImageManager *_images;
    NSMutableSet<NSString *> *_selected;
    CGFloat _layoutWidth;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _selected = [NSMutableSet set];
    _images = [PHCachingImageManager new];

    _filter = [[UISegmentedControl alloc] initWithItems:@[@"全部", @"照片", @"影片", @"截圖"]];
    _filter.selectedSegmentIndex = 0;
    [_filter addTarget:self action:@selector(filterChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = _filter;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"desktopcomputer"]
        style:UIBarButtonItemStylePlain target:self action:@selector(openSetup)];
    self.navigationItem.leftBarButtonItem.accessibilityLabel = @"連接電腦";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"全選" style:UIBarButtonItemStylePlain
        target:self action:@selector(toggleAll)];

    UICollectionViewFlowLayout *layout = [UICollectionViewFlowLayout new];
    layout.minimumInteritemSpacing = layout.minimumLineSpacing = 2;
    _grid = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    _grid.dataSource = self;
    _grid.delegate = self;
    _grid.alwaysBounceVertical = YES;
    [_grid registerClass:PMPhotoCell.class forCellWithReuseIdentifier:@"photo"];

    _pending = [UIButton buttonWithConfiguration:UIButtonConfiguration.tintedButtonConfiguration primaryAction:nil];
    _pending.hidden = YES;
    [_pending addTarget:self action:@selector(deletePending) forControlEvents:UIControlEventTouchUpInside];
    UIButtonConfiguration *c = UIButtonConfiguration.filledButtonConfiguration;
    c.buttonSize = UIButtonConfigurationSizeLarge;
    c.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    _send = [UIButton buttonWithConfiguration:c primaryAction:nil];
    [_send addTarget:self action:@selector(sendTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[_pending, _send]];
    bar.axis = UILayoutConstraintAxisVertical;
    bar.spacing = 8;

    _empty = [UILabel new];
    _empty.numberOfLines = 0;
    _empty.textAlignment = NSTextAlignmentCenter;
    _empty.textColor = UIColor.secondaryLabelColor;
    _grid.backgroundView = _empty;

    _grid.translatesAutoresizingMaskIntoConstraints = bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_grid];
    [self.view addSubview:bar];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_grid.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_grid.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_grid.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_grid.bottomAnchor constraintEqualToAnchor:bar.topAnchor constant:-10],
        [bar.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [bar.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [bar.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-10],
    ]];
    _grid.allowsMultipleSelection = YES;
    _grid.editing = YES; // 開啟系統內建的滑動多選
    _grid.allowsMultipleSelectionDuringEditing = YES;
    [self updateBar];

    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) {
                [PHPhotoLibrary.sharedPhotoLibrary registerChangeObserver:self];
                [self reload];
            } else {
                self->_empty.text = @"需要照片權限才能傳送\n\n請到「設定 › 隱私權與安全性 › 照片」\n把這個 App（或 LiveContainer）\n設為「完整取用」";
            }
            if (!PMComputer.host) [self openSetup];
        });
    }];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = _grid.bounds.size.width;
    if (w <= 0 || w == _layoutWidth) return;
    _layoutWidth = w;
    NSInteger columns = MAX(3, (NSInteger)(w / 125));
    CGFloat side = floor((w - 2 * (columns - 1)) / columns);
    ((UICollectionViewFlowLayout *)_grid.collectionViewLayout).itemSize = CGSizeMake(side, side);
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updatePending];
}

#pragma mark - 資料

- (void)reload {
    PHFetchOptions *o = [PHFetchOptions new];
    o.includeAssetSourceTypes = PHAssetSourceTypeUserLibrary;
    o.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:NO]];
    switch (_filter.selectedSegmentIndex) {
        case 1: o.predicate = [NSPredicate predicateWithFormat:@"mediaType == %d", PHAssetMediaTypeImage]; break;
        case 2: o.predicate = [NSPredicate predicateWithFormat:@"mediaType == %d", PHAssetMediaTypeVideo]; break;
        case 3: o.predicate = [NSPredicate predicateWithFormat:@"(mediaSubtypes & %d) != 0", PHAssetMediaSubtypePhotoScreenshot]; break;
    }
    _assets = [PHAsset fetchAssetsWithOptions:o];
    [_grid reloadData];
    [_grid layoutIfNeeded];

    // 重新載入後把還存在的選取狀態補回來
    NSSet *before = [_selected copy];
    [_selected removeAllObjects];
    if (before.count) {
        [_assets enumerateObjectsUsingBlock:^(PHAsset *a, NSUInteger i, BOOL *stop) {
            if (![before containsObject:a.localIdentifier]) return;
            [self->_selected addObject:a.localIdentifier];
            [self->_grid selectItemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:0] animated:NO scrollPosition:UICollectionViewScrollPositionNone];
        }];
    }
    BOOL limited = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite] == PHAuthorizationStatusLimited;
    _empty.text = _assets.count ? nil : limited ? @"目前只允許存取部分照片\n到「設定」改成「完整取用」才看得到全部" : @"沒有照片";
    [self updateBar];
    [self updatePending];
}

- (void)photoLibraryDidChange:(PHChange *)change {
    dispatch_async(dispatch_get_main_queue(), ^{
        PHFetchResultChangeDetails *d = self->_assets ? [change changeDetailsForFetchResult:self->_assets] : nil;
        if (!d) return;
        if (!d.hasIncrementalChanges || d.removedIndexes.count || d.insertedIndexes.count || d.hasMoves) [self reload];
        else self->_assets = d.fetchResultAfterChanges; // 只是屬性更新，不必整個重畫
    });
}

- (void)filterChanged {
    [_selected removeAllObjects];
    [self reload];
    [_grid setContentOffset:CGPointMake(0, -_grid.adjustedContentInset.top) animated:NO];
}

- (void)toggleAll {
    BOOL all = _selected.count < _assets.count;
    [_selected removeAllObjects];
    if (all) {
        [_assets enumerateObjectsUsingBlock:^(PHAsset *a, NSUInteger i, BOOL *stop) {
            [self->_selected addObject:a.localIdentifier];
            [self->_grid selectItemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:0] animated:NO scrollPosition:UICollectionViewScrollPositionNone];
        }];
    } else {
        for (NSIndexPath *p in _grid.indexPathsForSelectedItems) [_grid deselectItemAtIndexPath:p animated:NO];
    }
    [self updateBar];
}

- (void)updateBar {
    UIButtonConfiguration *c = _send.configuration;
    c.title = _selected.count ? [NSString stringWithFormat:@"傳送 %lu 張到電腦並刪除", (unsigned long)_selected.count] : @"點選或滑動選取照片";
    _send.configuration = c;
    _send.enabled = _selected.count > 0;
    self.navigationItem.rightBarButtonItem.enabled = _assets.count > 0;
    self.navigationItem.rightBarButtonItem.title = _assets.count && _selected.count >= _assets.count ? @"取消全選" : @"全選";
}

- (void)updatePending {
    NSUInteger n = _assets ? [PMLibrary deletableAssets].count : 0;
    _pending.hidden = n == 0;
    if (n) {
        UIButtonConfiguration *p = _pending.configuration;
        p.title = [NSString stringWithFormat:@"有 %lu 張已傳好、還沒刪除", (unsigned long)n];
        _pending.configuration = p;
    }
}

#pragma mark - 動作

- (void)openSetup { [self openSetupThen:nil]; }

- (void)openSetupThen:(void (^)(void))then {
    PMSetupViewController *setup = [PMSetupViewController new];
    setup.onDone = then;
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:setup] animated:YES completion:nil];
}

- (void)sendTapped {
    if (!PMComputer.host) {
        [self openSetupThen:^{ [self sendTapped]; }];
        return;
    }
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"explained"]) {
        [self startTransfer];
        return;
    }
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"傳送後會從手機刪除"
        message:@"電腦存檔並逐一核對無誤的照片才會刪除，刪除前 iOS 會再問你一次。\n\n如果有開「iCloud 照片」，刪除會同步到 iCloud 和你的其他裝置。\n\n刪除的照片會先留在「最近刪除」30 天。"
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"開始傳送" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"explained"];
        [self startTransfer];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)startTransfer {
    NSMutableArray<PHAsset *> *assets = [NSMutableArray array];
    [_assets enumerateObjectsUsingBlock:^(PHAsset *a, NSUInteger i, BOOL *stop) {
        if ([self->_selected containsObject:a.localIdentifier]) [assets addObject:a];
    }];
    if (assets.count == 0) return;
    NSArray *ids = [PMLibrary expandedIdentifiersForAssets:assets];
    [self presentViewController:[[PMTransferViewController alloc] initWithIdentifiers:ids] animated:YES completion:^{
        [self->_selected removeAllObjects];
        for (NSIndexPath *p in self->_grid.indexPathsForSelectedItems) [self->_grid deselectItemAtIndexPath:p animated:NO];
        [self updateBar];
    }];
}

- (void)deletePending {
    NSArray *assets = [PMLibrary deletableAssets];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%lu 張已存到電腦", (unsigned long)assets.count]
        message:@"電腦存檔時已逐一核對無誤。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"從手機刪除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [PMLibrary deleteAssets:assets completion:^(BOOL deleted, NSError *error) { [self updatePending]; }];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"留在手機，不再提醒" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [PMLibrary forgetVerified];
        [self updatePending];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - 格狀圖

- (NSInteger)collectionView:(UICollectionView *)v numberOfItemsInSection:(NSInteger)s { return _assets.count; }

- (UICollectionViewCell *)collectionView:(UICollectionView *)v cellForItemAtIndexPath:(NSIndexPath *)p {
    PMPhotoCell *cell = [v dequeueReusableCellWithReuseIdentifier:@"photo" forIndexPath:p];
    PHAsset *a = _assets[p.item];
    cell.identifier = a.localIdentifier;
    cell.image.image = nil;
    BOOL video = a.mediaType == PHAssetMediaTypeVideo;
    if (video) {
        NSInteger s = (NSInteger)round(a.duration);
        cell.badge.text = s >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)s / 3600, (long)s / 60 % 60, (long)s % 60]
                                    : [NSString stringWithFormat:@"%ld:%02ld", (long)s / 60, (long)s % 60];
    } else {
        cell.badge.text = a.representsBurst ? @"連拍" : (a.mediaSubtypes & PHAssetMediaSubtypePhotoLive) ? @"LIVE" : nil;
    }
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", video ? @"影片" : @"照片",
        a.creationDate ? [NSDateFormatter localizedStringFromDate:a.creationDate dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle] : @""];
    CGFloat scale = UIScreen.mainScreen.scale;
    CGSize size = ((UICollectionViewFlowLayout *)v.collectionViewLayout).itemSize;
    [_images requestImageForAsset:a targetSize:CGSizeMake(size.width * scale, size.height * scale) contentMode:PHImageContentModeAspectFill
                          options:nil resultHandler:^(UIImage *image, NSDictionary *info) {
        if (image && [cell.identifier isEqual:a.localIdentifier]) cell.image.image = image;
    }];
    return cell;
}

- (void)collectionView:(UICollectionView *)v didSelectItemAtIndexPath:(NSIndexPath *)p {
    [_selected addObject:_assets[p.item].localIdentifier];
    [self updateSelection];
}

- (void)collectionView:(UICollectionView *)v didDeselectItemAtIndexPath:(NSIndexPath *)p {
    [_selected removeObject:_assets[p.item].localIdentifier];
    [self updateSelection];
}

- (void)updateSelection { // 滑動多選時會很頻繁，合併成一次更新
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(updateBar) object:nil];
    [self performSelector:@selector(updateBar) withObject:nil afterDelay:0 inModes:@[NSRunLoopCommonModes]];
}

- (BOOL)collectionView:(UICollectionView *)v shouldBeginMultipleSelectionInteractionAtIndexPath:(NSIndexPath *)p { return YES; }
@end
