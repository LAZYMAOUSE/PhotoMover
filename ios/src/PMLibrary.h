// 記錄「電腦已確認存好」的照片，並負責唯一的刪除動作。
#import <Photos/Photos.h>

@interface PMLibrary : NSObject
+ (PHAsset *)assetWithIdentifier:(NSString *)identifier;
/// 連拍只要選到其中一張就展開成整組，因為系統刪除時會影響整組。
+ (NSArray<NSString *> *)expandedIdentifiersForAssets:(NSArray<PHAsset *> *)assets;
+ (void)markVerified:(NSString *)identifier modificationDate:(NSDate *)date;
/// 已驗證、之後沒有再變動、而且系統允許刪除的照片。會順便清掉過期的紀錄。
+ (NSArray<PHAsset *> *)deletableAssets;
/// 使用者決定把已傳好的照片留在手機，不再提醒。
+ (void)forgetVerified;
/// 系統會跳出確認視窗。completion 在主執行緒執行。
+ (void)deleteAssets:(NSArray<PHAsset *> *)assets completion:(void (^)(BOOL deleted, NSError *error))completion;
@end
