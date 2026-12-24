#import <UIKit/UIKit.h>

/// 已配對的電腦。host 為 nil 表示還沒設定。
@interface PMComputer : NSObject
@property (class) NSString *host, *code, *name;
@end

/// 找電腦、輸入配對碼。連線成功才會存檔並呼叫 onDone。
@interface PMSetupViewController : UITableViewController
@property (copy) void (^onDone)(void);
@end
