#import <UIKit/UIKit.h>
#import "PMCore.h"

@interface PMTransferResult : NSObject
@property NSUInteger sent, total;
@property unsigned long long bytes;
@property NSMutableArray<NSString *> *failures;
@property NSString *stoppedReason; // 非 nil 表示沒有跑完
@end

/// 逐張傳送：匯出原始檔 → 上傳 → 電腦存檔並重讀驗證 → 標記為可刪除。不在這裡刪除。
@interface PMTransfer : NSObject
@property (copy) void (^onUpdate)(NSUInteger index, NSUInteger total, NSString *detail, float fraction);
@property (copy) void (^onFinish)(PMTransferResult *result);
- (instancetype)initWithIdentifiers:(NSArray<NSString *> *)ids host:(NSString *)host code:(NSString *)code;
- (void)start;
- (void)cancel;
@end
