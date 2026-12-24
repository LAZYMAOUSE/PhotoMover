#import "../src/PMCore.h"

@implementation NSURLSessionConfiguration (Compat)
- (NSDictionary *)connectionProxyDictionary { return nil; }
- (void)setConnectionProxyDictionary:(NSDictionary *)d {}
@end

// GNUstep 的 fromFile: 不會打開檔案串流；改用等價的 fromData:
@interface NSURLSession (Compat) @end
@implementation NSURLSession (Compat)
- (NSURLSessionUploadTask *)uploadTaskWithRequest:(NSURLRequest *)r fromFile:(NSURL *)f
                                completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))h {
    return [self uploadTaskWithRequest:r fromData:[NSData dataWithContentsOfURL:f] completionHandler:h];
}
@end

static int failed = 0;
#define CHECK(x, ...) do { if (!(x)) { failed++; NSLog(@"✗ 第 %d 行 %s %@", __LINE__, #x, [NSString stringWithFormat:@"" __VA_ARGS__]); } } while (0)

static NSString *Names(NSArray *types, NSArray *names) {
    return [PMResourceNames(types, names, NULL) componentsJoinedByString:@" "];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        // 檔名
        NSString *s;
        s = Names(@[@1], @[@"IMG_1.HEIC"]);                       CHECK([s isEqual:@"IMG_1.HEIC"], @"%@", s);
        s = Names(@[@1, @9], @[@"IMG_1.HEIC", @"IMG_1.MOV"]);     CHECK([s isEqual:@"IMG_1.HEIC IMG_1.MOV"], @"%@", s);
        s = Names(@[@1, @4], @[@"IMG_1.JPG", @"IMG_1.DNG"]);      CHECK([s isEqual:@"IMG_1.JPG IMG_1.DNG"], @"%@", s);
        s = Names(@[@7, @5, @10, @1, @9], @[@"Adjustments.plist", @"FullSizeRender.heic", @"FullSizeRender.mov", @"IMG_1.HEIC", @"IMG_1.MOV"]);
        CHECK([s isEqual:@"IMG_1.AAE IMG_1_edited.heic IMG_1_edited.mov IMG_1.HEIC IMG_1.MOV"], @"%@", s);
        s = Names(@[@1, @99, @99, @5], @[@"", @"x.bin", @"y.bin", @""]);
        CHECK([s isEqual:@"IMG IMG_type99.bin IMG_type99-2.bin IMG_edited"], @"%@", s);
        CHECK([PMNormalizeCode(@" abcd-23 45\n") isEqual:@"ABCD2345"]);

        // 與真正的電腦端對傳：argv = 位址 配對碼 檔案…
        NSString *host = @(argv[1]), *code = @(argv[2]);
        NSError *e = nil;
        PMClient *c = [[PMClient alloc] initWithHost:host code:code];
        NSDictionary *info = [c check:&e];
        CHECK([info[@"folder"] length] > 0, @"%@", e);
        NSString *session = NSUUID.UUID.UUIDString;
        NSMutableArray *files = [NSMutableArray array];
        for (int i = 3; i < argc; i++) {
            unsigned long long size = 0;
            NSString *path = @(argv[i]), *sha = PMFileSHA256(path, &size, nil);
            CHECK([c uploadFile:path sha:sha size:size session:session index:i - 3 error:&e], @"%@", e);
            [files addObject:@{@"name": path.lastPathComponent, @"sha256": sha, @"size": @(size)}];
        }
        CHECK([c commitSession:session stem:@"旅行 1" date:[NSDate dateWithTimeIntervalSince1970:1700000000] files:files error:&e], @"%@", e);

        // 內容與宣稱的雜湊不符 → 不可成功
        e = nil;
        CHECK(![c uploadFile:@(argv[3]) sha:PMHexSHA256([NSData data]) size:1 session:session index:0 error:&e] && e.code == PMErrorOther, @"%@", e);
        // 沒有上傳就要求存檔 → 不可成功
        e = nil;
        CHECK(![c commitSession:NSUUID.UUID.UUIDString stem:@"x" date:nil files:files error:&e] && e.code == PMErrorOther, @"%@", e);
        // 配對碼錯誤
        e = nil;
        CHECK(![[[PMClient alloc] initWithHost:host code:@"WRONG222"] check:&e] && e.code == PMErrorFatal && [e.localizedDescription isEqual:@"配對碼不正確"], @"%@", e);
        // 連不到
        e = nil;
        CHECK(![[[PMClient alloc] initWithHost:@"127.0.0.1:9" code:code] check:&e] && e.code == PMErrorNetwork, @"%@", e);
        // 冒充的電腦：argv[0] 之外由 FAKE 環境變數指定
        NSString *fake = NSProcessInfo.processInfo.environment[@"FAKE"];
        e = nil;
        CHECK(![[[PMClient alloc] initWithHost:fake code:code] check:&e] && e.code == PMErrorFatal, @"%@", e);
    }
    printf(failed ? "失敗 %d 項\n" : "協定測試全部通過\n", failed);
    return failed != 0;
}
