#import "PMCore.h"
#import <CommonCrypto/CommonCrypto.h>

NSString *const PMErrorDomain = @"PhotoMover";

NSError *PMMakeError(PMErrorCode code, NSString *message) {
    return [NSError errorWithDomain:PMErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSString *Hex(const unsigned char *bytes, size_t length) {
    NSMutableString *s = [NSMutableString stringWithCapacity:length * 2];
    for (size_t i = 0; i < length; i++) [s appendFormat:@"%02x", bytes[i]];
    return s;
}

NSString *PMNormalizeCode(NSString *input) {
    NSMutableString *out = [NSMutableString string];
    NSString *upper = input.uppercaseString;
    for (NSUInteger i = 0; i < upper.length; i++) {
        unichar c = [upper characterAtIndex:i];
        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) [out appendFormat:@"%C", c];
    }
    return out;
}

NSString *PMHexSHA256(NSData *data) {
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, d);
    return Hex(d, sizeof d);
}

NSString *PMFileSHA256(NSString *path, unsigned long long *size, BOOL (^cancelled)(void)) {
    FILE *f = fopen(path.fileSystemRepresentation, "rb");
    if (!f) return nil;
    const size_t chunk = 1 << 20;
    unsigned char *buffer = malloc(chunk);
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    unsigned long long total = 0;
    size_t n;
    BOOL ok = buffer != NULL;
    while (ok && (n = fread(buffer, 1, chunk, f)) > 0) {
        CC_SHA256_Update(&ctx, buffer, (CC_LONG)n);
        total += n;
        if (cancelled && cancelled()) ok = NO;
    }
    if (ferror(f)) ok = NO;
    fclose(f);
    free(buffer);
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(d, &ctx);
    if (!ok) return nil;
    if (size) *size = total;
    return Hex(d, sizeof d);
}

NSString *PMSign(NSString *code, NSArray *fields) {
    NSData *key = [code dataUsingEncoding:NSUTF8StringEncoding];
    NSData *msg = [[fields componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, msg.bytes, msg.length, d);
    return Hex(d, sizeof d);
}

NSArray *PMResourceNames(NSArray *types, NSArray *originalNames, NSString **outStem) {
    NSUInteger primary = 0;
    for (NSUInteger i = 0; i < types.count; i++) {
        NSInteger t = [types[i] integerValue];
        if (t >= 1 && t <= 3) { primary = i; break; }
    }
    NSString *stem = types.count ? [originalNames[primary] stringByDeletingPathExtension] : @"";
    if (stem.length == 0) stem = @"IMG";

    NSMutableArray *names = [NSMutableArray array];
    NSMutableSet *used = [NSMutableSet set];
    for (NSUInteger i = 0; i < types.count; i++) {
        NSString *original = originalNames[i];
        NSString *ext = original.pathExtension;
        NSString *tag;
        NSInteger t = [types[i] integerValue];
        switch (t) {
            case 1: case 2: case 3: case 4: tag = nil; break;      // 原檔、RAW：保留原名
            case 9: tag = @""; break;                              // Live Photo 影片，與照片同名才會配對
            case 5: case 6: case 10: tag = @"_edited"; break;      // 編輯後的成品
            case 7: tag = @""; ext = @"AAE"; break;                // 編輯步驟
            case 8: case 11: case 12: tag = @"_base"; break;
            default: tag = [NSString stringWithFormat:@"_type%ld", (long)t]; break;
        }
        NSString *base = (tag == nil && original.length) ? original.stringByDeletingPathExtension
                                                         : [stem stringByAppendingString:tag ?: @""];
        NSString *dotExt = ext.length ? [@"." stringByAppendingString:ext] : @"";
        NSString *name = [base stringByAppendingString:dotExt];
        for (int n = 2; [used containsObject:name.lowercaseString]; n++) {
            name = [NSString stringWithFormat:@"%@-%d%@", base, n, dotExt];
        }
        [used addObject:name.lowercaseString];
        [names addObject:name];
    }
    if (outStem) *outStem = stem;
    return names;
}

@interface PMClient () <NSURLSessionTaskDelegate>
@property (atomic, strong) NSURLSessionTask *current;
@property (atomic) BOOL cancelled;
@end

@implementation PMClient {
    NSString *_base, *_code;
    NSURLSession *_session;
}

- (instancetype)initWithHost:(NSString *)host code:(NSString *)code {
    if ((self = [super init])) {
        host = [host stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([host rangeOfString:@":"].location == NSNotFound) {
            host = [host stringByAppendingFormat:@":%d", PMDefaultPort];
        }
        _base = [@"http://" stringByAppendingString:host];
        _code = PMNormalizeCode(code);
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.connectionProxyDictionary = @{};
        c.URLCache = nil;
        _session = [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:nil];
    }
    return self;
}

- (void)invalidate { [_session invalidateAndCancel]; }

- (void)cancel {
    self.cancelled = YES;
    [self.current cancel];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didSendBodyData:(int64_t)bytesSent
    totalBytesSent:(int64_t)sent totalBytesExpectedToSend:(int64_t)total {
    void (^block)(int64_t, int64_t) = self.onProgress;
    if (block) block(sent, total);
}

- (NSDictionary *)send:(NSString *)method uri:(NSString *)uri body:(NSData *)body file:(NSString *)file
                   sha:(NSString *)sha timeout:(NSTimeInterval)timeout error:(NSError **)error {
    NSURL *url = [NSURL URLWithString:[_base stringByAppendingString:uri]];
    if (!url) {
        if (error) *error = PMMakeError(PMErrorFatal, @"電腦位址格式不正確");
        return nil;
    }
    NSString *nonce = NSUUID.UUID.UUIDString;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = method;
    request.timeoutInterval = timeout;
    [request setValue:nonce forHTTPHeaderField:@"X-Nonce"];
    [request setValue:sha forHTTPHeaderField:@"X-SHA256"];
    [request setValue:PMSign(_code, @[@"req", method, uri, nonce, sha]) forHTTPHeaderField:@"X-Auth"];

    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSData *data = nil;
    __block NSHTTPURLResponse *response = nil;
    __block NSError *failure = nil;
    void (^handler)(NSData *, NSURLResponse *, NSError *) = ^(NSData *d, NSURLResponse *r, NSError *e) {
        data = d ?: [NSData data];
        response = (NSHTTPURLResponse *)r;
        failure = e;
        dispatch_semaphore_signal(done);
    };
    NSURLSessionTask *task;
    if (file) task = [_session uploadTaskWithRequest:request fromFile:[NSURL fileURLWithPath:file] completionHandler:handler];
    else if (body) task = [_session uploadTaskWithRequest:request fromData:body completionHandler:handler];
    else task = [_session dataTaskWithRequest:request completionHandler:handler];
    self.current = task;
    [task resume];
    if (self.cancelled) [task cancel];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    self.current = nil;

    NSError *problem = nil;
    if (self.cancelled) {
        problem = PMMakeError(PMErrorCancelled, @"已取消");
    } else if (failure || !response) {
        problem = PMMakeError(PMErrorNetwork, [@"連不到電腦：" stringByAppendingString:failure.localizedDescription ?: @"沒有回應"]);
    }
    if (problem) {
        if (error) *error = problem;
        return nil;
    }

    NSInteger status = response.statusCode;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    NSDictionary *dict = [json isKindOfClass:NSDictionary.class] ? json : nil;
    NSString *expected = PMSign(_code, @[@"res", nonce, [NSString stringWithFormat:@"%ld", (long)status], PMHexSHA256(data)]);
    if (![response.allHeaderFields[@"X-Auth"] isEqual:expected]) {
        // 簽名不符：配對碼不同，或回應的不是我們的程式。內容一律不採信。
        problem = PMMakeError(PMErrorFatal, status == 401 ? @"配對碼不正確" : @"無法確認對方是已配對的電腦");
    } else if (status != 200 || !dict) {
        BOOL fatal = status == 401 || status == 503 || status == 507;
        problem = PMMakeError(fatal ? PMErrorFatal : PMErrorOther, dict[@"error"] ?: @"電腦回報錯誤");
    }
    if (problem) {
        if (error) *error = problem;
        return nil;
    }
    return dict;
}

- (NSDictionary *)check:(NSError **)error {
    return [self send:@"GET" uri:@"/check" body:nil file:nil sha:PMHexSHA256([NSData data]) timeout:8 error:error];
}

- (BOOL)uploadFile:(NSString *)path sha:(NSString *)sha size:(unsigned long long)size
           session:(NSString *)session index:(NSUInteger)index error:(NSError **)error {
    NSString *uri = [NSString stringWithFormat:@"/upload?s=%@&i=%lu", session, (unsigned long)index];
    NSDictionary *r = [self send:@"PUT" uri:uri body:nil file:path sha:sha timeout:180 error:error];
    if (!r) return NO;
    if ([r[@"sha256"] isEqual:sha] && [r[@"size"] unsignedLongLongValue] == size) return YES;
    if (error) *error = PMMakeError(PMErrorOther, @"電腦收到的內容不一致");
    return NO;
}

- (BOOL)commitSession:(NSString *)session stem:(NSString *)stem date:(NSDate *)date
                files:(NSArray *)files error:(NSError **)error {
    NSDictionary *payload = @{
        @"session": session, @"stem": stem, @"files": files,
        @"mtime": @((long long)(date.timeIntervalSince1970 * 1000)),
    };
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:error];
    if (!body) return NO;
    // 電腦要重新讀完整個檔案才會回覆，大影片需要時間
    NSDictionary *r = [self send:@"POST" uri:@"/commit" body:body file:nil sha:PMHexSHA256(body) timeout:900 error:error];
    if (!r) return NO;
    NSArray *saved = r[@"files"];
    BOOL same = [saved isKindOfClass:NSArray.class] && saved.count == files.count && files.count > 0;
    for (NSUInteger i = 0; same && i < files.count; i++) {
        same = [saved[i][@"sha256"] isEqual:files[i][@"sha256"]]
            && [saved[i][@"size"] unsignedLongLongValue] == [files[i][@"size"] unsignedLongLongValue];
    }
    if (!same && error) *error = PMMakeError(PMErrorOther, @"電腦存檔後的內容不一致");
    return same;
}
@end
