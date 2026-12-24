#import "PMTransfer.h"
#import "PMLibrary.h"

static const NSTimeInterval kExportStall = 180; // iCloud 下載或匯出多久沒進展就放棄

@implementation PMTransferResult
@end

@interface PMTransfer ()
@property (atomic) BOOL cancelled, inBackground, wasInterrupted;
@end

@implementation PMTransfer {
    NSArray<NSString *> *_ids;
    PMClient *_client;
    NSString *_tmp;
    UIBackgroundTaskIdentifier _bgTask;
}

- (instancetype)initWithIdentifiers:(NSArray<NSString *> *)ids host:(NSString *)host code:(NSString *)code {
    if ((self = [super init])) {
        _ids = [ids copy];
        _client = [[PMClient alloc] initWithHost:host code:code];
        _tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"photo-mover"];
        _bgTask = UIBackgroundTaskInvalid;
    }
    return self;
}

- (void)start {
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(didEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(didReturn) name:UIApplicationWillEnterForegroundNotification object:nil];
    [nc addObserver:self selector:@selector(didReturn) name:UIApplicationDidBecomeActiveNotification object:nil];
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    dispatch_async(dispatch_queue_create("photo-mover.transfer", DISPATCH_QUEUE_SERIAL), ^{
        PMTransferResult *result = [self run];
        [self->_client invalidate];
        [NSFileManager.defaultManager removeItemAtPath:self->_tmp error:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            [nc removeObserver:self];
            UIApplication.sharedApplication.idleTimerDisabled = NO;
            [self endBackgroundTask];
            if (self.onFinish) self.onFinish(result);
        });
    });
}

- (void)cancel {
    self.cancelled = YES;
    [_client cancel];
}

- (void)didEnterBackground {
    self.inBackground = YES;
    self.wasInterrupted = YES;
    if (_bgTask != UIBackgroundTaskInvalid) return;
    __weak typeof(self) weak = self;
    _bgTask = [UIApplication.sharedApplication beginBackgroundTaskWithExpirationHandler:^{ [weak endBackgroundTask]; }];
}

- (void)didReturn {
    self.inBackground = NO;
    [self endBackgroundTask];
}

- (void)endBackgroundTask {
    if (_bgTask == UIBackgroundTaskInvalid) return;
    [UIApplication.sharedApplication endBackgroundTask:_bgTask];
    _bgTask = UIBackgroundTaskInvalid;
}

- (PMTransferResult *)run {
    PMTransferResult *result = [PMTransferResult new];
    result.total = _ids.count;
    result.failures = [NSMutableArray array];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtPath:_tmp error:NULL]; // 上次中斷留下的暫存檔
    NSError *error = nil;
    if (![fm createDirectoryAtPath:_tmp withIntermediateDirectories:YES attributes:nil error:&error]) {
        result.stoppedReason = error.localizedDescription;
        return result;
    }
    for (NSUInteger i = 0; i < _ids.count && !result.stoppedReason; i++) {
        @autoreleasepool {
            NSString *label = nil;
            unsigned long long bytes = 0;
            NSError *problem = [self sendWithRetry:_ids[i] index:i label:&label bytes:&bytes];
            if (!problem) {
                result.sent++;
                result.bytes += bytes;
            } else if (self.cancelled || problem.code == PMErrorCancelled) {
                result.stoppedReason = @"已停止傳送";
            } else {
                [result.failures addObject:[NSString stringWithFormat:@"%@：%@", label ?: @"照片", problem.localizedDescription]];
                BOOL ours = [problem.domain isEqual:PMErrorDomain];
                if (ours && problem.code == PMErrorFatal) {
                    result.stoppedReason = problem.localizedDescription;
                } else if (ours && problem.code == PMErrorNetwork && ![_client check:NULL]) {
                    result.stoppedReason = self.cancelled ? @"已停止傳送" : @"與電腦的連線中斷";
                }
            }
        }
    }
    return result;
}

- (NSError *)sendWithRetry:(NSString *)identifier index:(NSUInteger)index label:(NSString **)label bytes:(unsigned long long *)bytes {
    NSError *error = nil;
    for (int attempt = 0; attempt < 3;) {
        while (self.inBackground && !self.cancelled) [NSThread sleepForTimeInterval:0.5];
        if (self.cancelled) return PMMakeError(PMErrorCancelled, @"已取消");
        self.wasInterrupted = NO;
        // 這裡不能包 @autoreleasepool：label 是透過指標傳回的 autoreleased 物件
        NSError *e = nil;
        if ([self send:identifier index:index label:label bytes:bytes error:&e]) return nil;
        error = e ?: PMMakeError(PMErrorOther, @"未知錯誤");
        if (self.cancelled || ([error.domain isEqual:PMErrorDomain] && error.code == PMErrorFatal)) break;
        if (!self.wasInterrupted) attempt++; // 因為切到背景而斷線的不算次數
        [NSThread sleepForTimeInterval:1.5];
    }
    return error;
}

- (BOOL)send:(NSString *)identifier index:(NSUInteger)index label:(NSString **)label
       bytes:(unsigned long long *)bytes error:(NSError **)error {
    PHAsset *asset = [PMLibrary assetWithIdentifier:identifier];
    if (!asset) {
        *error = PMMakeError(PMErrorOther, @"照片已不在相簿裡");
        return NO;
    }
    NSDate *modified = asset.modificationDate;
    NSArray<PHAssetResource *> *resources = [PHAssetResource assetResourcesForAsset:asset];
    if (resources.count == 0) {
        *error = PMMakeError(PMErrorOther, @"讀不到原始檔");
        return NO;
    }
    NSMutableArray *types = [NSMutableArray array], *originals = [NSMutableArray array];
    for (PHAssetResource *r in resources) {
        [types addObject:@(r.type)];
        [originals addObject:r.originalFilename ?: @""];
    }
    NSString *stem = nil;
    NSArray<NSString *> *names = PMResourceNames(types, originals, &stem);
    *label = names.firstObject;

    NSString *session = NSUUID.UUID.UUIDString;
    NSMutableArray *files = [NSMutableArray array];
    unsigned long long total = 0;
    for (NSUInteger i = 0; i < resources.count; i++) {
        NSString *name = names[i];
        NSString *path = [_tmp stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        unsigned long long size = 0;
        BOOL ok = [self export:resources[i] to:path name:name index:index error:error];
        if (ok) {
            NSString *sha = PMFileSHA256(path, &size, ^BOOL{ return self.cancelled; });
            if (sha && size > 0) {
                __weak typeof(self) weak = self;
                _client.onProgress = ^(int64_t sent, int64_t expected) {
                    [weak update:index detail:[@"傳送 " stringByAppendingString:name] fraction:expected > 0 ? (float)sent / expected : 0];
                };
                ok = [_client uploadFile:path sha:sha size:size session:session index:i error:error];
                _client.onProgress = nil;
                if (ok) [files addObject:@{@"name": name, @"sha256": sha, @"size": @(size)}];
            } else {
                ok = NO;
                *error = PMMakeError(PMErrorOther, [@"讀取失敗：" stringByAppendingString:name]);
            }
        }
        [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
        if (!ok) return NO;
        total += size;
    }
    [self update:index detail:[@"電腦核對 " stringByAppendingString:names.firstObject] fraction:1];
    if (![_client commitSession:session stem:stem date:asset.creationDate ?: modified files:files error:error]) return NO;

    // 傳送途中若照片被編輯，電腦上的就不是最新版本，不能列入刪除。
    PHAsset *now = [PMLibrary assetWithIdentifier:identifier];
    BOOL sameDate = now.modificationDate == modified || [now.modificationDate isEqualToDate:modified];
    if (!now || !sameDate || [PHAssetResource assetResourcesForAsset:now].count != resources.count) {
        *error = PMMakeError(PMErrorOther, @"傳送途中照片有變動，已保留在手機");
        return NO;
    }
    [PMLibrary markVerified:identifier modificationDate:modified];
    *bytes = total;
    return YES;
}

/// 匯出資料庫裡的原始位元組（不經過轉檔）。原檔在 iCloud 時會先下載。
- (BOOL)export:(PHAssetResource *)resource to:(NSString *)path name:(NSString *)name index:(NSUInteger)index error:(NSError **)error {
    [self update:index detail:[@"讀取 " stringByAppendingString:name] fraction:0];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSError *failure = nil;
    __block _Atomic(double) cloud = 0;
    PHAssetResourceRequestOptions *options = [PHAssetResourceRequestOptions new];
    options.networkAccessAllowed = YES;
    __weak typeof(self) weak = self;
    options.progressHandler = ^(double progress) {
        cloud = progress;
        [weak update:index detail:[@"從 iCloud 下載 " stringByAppendingString:name] fraction:progress];
    };
    [PHAssetResourceManager.defaultManager writeDataForAssetResource:resource toFile:[NSURL fileURLWithPath:path]
                                                             options:options completionHandler:^(NSError *e) {
        failure = e;
        dispatch_semaphore_signal(done);
    }];
    double lastCloud = 0;
    unsigned long long lastSize = 0;
    NSDate *lastMove = [NSDate date];
    while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2)) != 0) {
        if (self.cancelled) {
            *error = PMMakeError(PMErrorCancelled, @"已取消");
            return NO;
        }
        unsigned long long size = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL].fileSize;
        double progress = cloud;
        if (size != lastSize || progress != lastCloud || self.inBackground) {
            lastSize = size;
            lastCloud = progress;
            lastMove = [NSDate date];
        } else if (-lastMove.timeIntervalSinceNow > kExportStall) {
            *error = PMMakeError(PMErrorOther, @"讀取原檔逾時（iCloud 下載沒有進展？）");
            return NO;
        }
    }
    if (failure) {
        *error = PMMakeError(PMErrorOther, [@"讀取原檔失敗：" stringByAppendingString:failure.localizedDescription ?: @""]);
        return NO;
    }
    return YES;
}

- (void)update:(NSUInteger)index detail:(NSString *)detail fraction:(float)fraction {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.onUpdate) self.onUpdate(index, self->_ids.count, detail, fraction);
    });
}
@end
