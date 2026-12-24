// GNUstep 沒有的 API
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
@interface NSURLSessionConfiguration (Compat)
@property (copy) NSDictionary *connectionProxyDictionary;
@end
