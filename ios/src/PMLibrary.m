#import "PMLibrary.h"

static NSString *const kVerified = @"verified"; // {localIdentifier: 修改時間}

static NSNumber *Stamp(NSDate *date) { return @(date.timeIntervalSinceReferenceDate); }

static PHFetchOptions *AllOptions(void) {
    PHFetchOptions *o = [PHFetchOptions new];
    o.includeAllBurstAssets = YES;
    o.includeHiddenAssets = YES;
    return o;
}

@implementation PMLibrary

+ (PHAsset *)assetWithIdentifier:(NSString *)identifier {
    return [PHAsset fetchAssetsWithLocalIdentifiers:@[identifier] options:AllOptions()].firstObject;
}

+ (NSArray<NSString *> *)expandedIdentifiersForAssets:(NSArray<PHAsset *> *)assets {
    NSMutableOrderedSet *ids = [NSMutableOrderedSet orderedSet];
    for (PHAsset *a in assets) {
        [ids addObject:a.localIdentifier];
        if (a.burstIdentifier) {
            for (PHAsset *b in [PHAsset fetchAssetsWithBurstIdentifier:a.burstIdentifier options:AllOptions()]) {
                [ids addObject:b.localIdentifier];
            }
        }
    }
    return ids.array;
}

+ (NSDictionary *)verified {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:kVerified] ?: @{};
}

+ (void)markVerified:(NSString *)identifier modificationDate:(NSDate *)date {
    @synchronized (self) {
        NSMutableDictionary *d = [self.verified mutableCopy];
        d[identifier] = Stamp(date);
        [NSUserDefaults.standardUserDefaults setObject:d forKey:kVerified];
    }
}

+ (void)forgetVerified {
    @synchronized (self) { [NSUserDefaults.standardUserDefaults removeObjectForKey:kVerified]; }
}

+ (NSArray<PHAsset *> *)deletableAssets {
    @synchronized (self) {
        NSDictionary *verified = self.verified;
        if (verified.count == 0) return @[];
        NSMutableDictionary<NSString *, PHAsset *> *valid = [NSMutableDictionary dictionary];
        for (PHAsset *a in [PHAsset fetchAssetsWithLocalIdentifiers:verified.allKeys options:AllOptions()]) {
            if ([verified[a.localIdentifier] isEqual:Stamp(a.modificationDate)]) valid[a.localIdentifier] = a;
        }
        if (valid.count != verified.count) {
            [NSUserDefaults.standardUserDefaults setObject:[verified dictionaryWithValuesForKeys:valid.allKeys] forKey:kVerified];
        }
        NSMutableDictionary<NSString *, NSNumber *> *burstComplete = [NSMutableDictionary dictionary];
        NSMutableArray *out = [NSMutableArray array];
        for (PHAsset *a in valid.allValues) {
            if (![a canPerformEditOperation:PHAssetEditOperationDelete]) continue;
            NSString *burst = a.burstIdentifier;
            if (burst) {
                if (!burstComplete[burst]) {
                    BOOL all = YES;
                    for (PHAsset *b in [PHAsset fetchAssetsWithBurstIdentifier:burst options:AllOptions()]) {
                        if (!valid[b.localIdentifier]) { all = NO; break; }
                    }
                    burstComplete[burst] = @(all);
                }
                if (!burstComplete[burst].boolValue) continue;
            }
            [out addObject:a];
        }
        return out;
    }
}

+ (void)deleteAssets:(NSArray<PHAsset *> *)assets completion:(void (^)(BOOL, NSError *))completion {
    if (assets.count == 0) { completion(NO, nil); return; }
    NSArray *ids = [assets valueForKey:@"localIdentifier"];
    [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
        [PHAssetChangeRequest deleteAssets:assets];
    } completionHandler:^(BOOL success, NSError *error) {
        if (success) {
            @synchronized (self) {
                NSMutableDictionary *d = [self.verified mutableCopy];
                [d removeObjectsForKeys:ids];
                [NSUserDefaults.standardUserDefaults setObject:d forKey:kVerified];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(success, error); });
    }];
}
@end
