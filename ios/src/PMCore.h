// 協定層：只依賴 Foundation，與 server/server.go 對應。
#import <Foundation/Foundation.h>

extern NSString *const PMErrorDomain;
typedef NS_ENUM(NSInteger, PMErrorCode) {
    PMErrorOther = 1,   // 這張失敗，可重試
    PMErrorNetwork,     // 連線問題，可重試
    PMErrorFatal,       // 配對碼錯誤、磁碟滿、資料夾不見：再試也沒用
    PMErrorCancelled,
};
NSError *PMMakeError(PMErrorCode code, NSString *message);

enum { PMDefaultPort = 48620 };

NSString *PMNormalizeCode(NSString *input);
NSString *PMHexSHA256(NSData *data);
/// 分段讀檔計算，cancelled 回傳 YES 時中止。
NSString *PMFileSHA256(NSString *path, unsigned long long *size, BOOL (^cancelled)(void));
NSString *PMSign(NSString *code, NSArray *fields);
/// 決定一張照片所有原始檔的檔名。types 是 PHAssetResourceType 的數值。
NSArray *PMResourceNames(NSArray *types, NSArray *originalNames, NSString **stem);

/// 同步呼叫，只能在背景執行緒使用。
@interface PMClient : NSObject
@property (atomic, copy) void (^onProgress)(int64_t sent, int64_t total);
- (instancetype)initWithHost:(NSString *)host code:(NSString *)code;
- (NSDictionary *)check:(NSError **)error;
- (BOOL)uploadFile:(NSString *)path sha:(NSString *)sha size:(unsigned long long)size
           session:(NSString *)session index:(NSUInteger)index error:(NSError **)error;
/// files: @[@{name, sha256, size}]。只有電腦回報的每個雜湊與大小都相符才回傳 YES。
- (BOOL)commitSession:(NSString *)session stem:(NSString *)stem date:(NSDate *)date
                files:(NSArray *)files error:(NSError **)error;
- (void)cancel;      // 中止進行中的請求，之後的請求也會失敗
- (void)invalidate;  // 用完必須呼叫
@end
