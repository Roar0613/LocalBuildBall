#import "ServerClient.h"

static NSString *const LBServerURLKey = @"LBServerBaseURL";
static NSString *gSessionRoom = nil;

@implementation ServerClient

+ (NSString *)baseURL {
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:LBServerURLKey];
    return saved.length ? saved : @"http://192.168.1.100:8000";
}

+ (void)setBaseURL:(NSString *)url {
    NSString *trimmed = [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:trimmed.length - 1];
    [[NSUserDefaults standardUserDefaults] setObject:trimmed forKey:LBServerURLKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (NSString *)roomCode {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // 去掉 0/O、1/I 等易混淆字符，6 位约 30 bit 随机量
        NSString *alphabet = @"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        NSMutableString *code = [NSMutableString string];
        for (int i = 0; i < 6; i++) {
            uint32_t idx = arc4random_uniform((uint32_t)alphabet.length);
            unichar c = [alphabet characterAtIndex:idx];
            [code appendFormat:@"%C", c];
        }
        gSessionRoom = [code lowercaseString];
    });
    return gSessionRoom;
}

+ (NSString *)roomDisplayCode {
    return [[self roomCode] uppercaseString];
}

+ (void)getJSON:(NSString *)urlString completion:(void (^)(id _Nullable json, NSError * _Nullable error))completion {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        completion(nil, [NSError errorWithDomain:@"LocalBuildBall" code:10
                                       userInfo:@{NSLocalizedDescriptionKey: @"服务器地址无效"}]);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"GET";
    req.timeoutInterval = 10;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
                                     completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, error); });
            return;
        }
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (http.statusCode != 200 || ![parsed isKindOfClass:NSDictionary.class]) {
            NSError *err = [NSError errorWithDomain:@"LocalBuildBall" code:http.statusCode
                                          userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"HTTP %ld", (long)http.statusCode]}];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, err); });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(parsed, nil); });
    }] resume];
}

+ (void)postRoomLifecycle:(NSString *)path completion:(void (^)(BOOL))completion {
    NSString *urlString = [NSString stringWithFormat:@"%@%@?room=%@", [self baseURL], path, [self roomCode]];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        if (completion) completion(NO);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = [path isEqualToString:@"/api/room/close"] ? 3 : 5;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
                                     completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        BOOL ok = !error && http.statusCode == 200;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(ok); });
        }
    }] resume];
}

+ (void)heartbeatRoomWithCompletion:(void (^)(BOOL))completion {
    [self postRoomLifecycle:@"/api/room/heartbeat" completion:completion];
}

+ (void)closeRoomWithCompletion:(void (^)(BOOL))completion {
    [self postRoomLifecycle:@"/api/room/close" completion:completion];
}

+ (void)fetchPendingPairing:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *urlString = [NSString stringWithFormat:@"%@/api/room/pair/pending?room=%@",
                           [self baseURL], [self roomCode]];
    [self getJSON:urlString completion:^(id json, NSError *error) {
        if (error || ![json isKindOfClass:NSDictionary.class]) {
            completion(nil, error);
            return;
        }
        id request = json[@"request"];
        completion([request isKindOfClass:NSDictionary.class] ? request : nil, nil);
    }];
}

+ (void)decidePairing:(NSString *)requestId approve:(BOOL)approve completion:(void (^)(BOOL))completion {
    NSString *encodedId = [requestId stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: @"";
    NSString *urlString = [NSString stringWithFormat:@"%@/api/room/pair/decide?room=%@&request_id=%@&approve=%d",
                           [self baseURL], [self roomCode], encodedId, approve ? 1 : 0];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        completion(NO);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 10;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
                                     completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        BOOL ok = !error && http.statusCode == 200;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ok); });
    }] resume];
}

+ (void)analyzeFrame:(NSData *)jpeg
          completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *urlString = [NSString stringWithFormat:@"%@/api/frames/full-analyze?room=%@",
                           [self baseURL], [self roomCode]];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        completion(nil, [NSError errorWithDomain:@"LocalBuildBall" code:10
                                       userInfo:@{NSLocalizedDescriptionKey: @"服务器地址无效"}]);
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 45;
    [req setValue:[self roomCode] forHTTPHeaderField:@"X-Room-Code"];
    [req setValue:@"image/jpeg" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = jpeg;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
                                                               completionHandler:^(NSData * _Nullable data,
                                                                                   NSURLResponse * _Nullable response,
                                                                                   NSError * _Nullable error) {
        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, error); });
            return;
        }
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        if (http.statusCode != 200) {
            NSString *bodyText = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
            NSError *httpError = [NSError errorWithDomain:@"LocalBuildBall" code:http.statusCode
                                                 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"服务器返回 %ld: %@", (long)http.statusCode, bodyText]}];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, httpError); });
            return;
        }
        NSError *jsonError = nil;
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
        if (jsonError || ![parsed isKindOfClass:NSDictionary.class]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, jsonError ?: [NSError errorWithDomain:@"LocalBuildBall" code:11
                                                             userInfo:@{NSLocalizedDescriptionKey: @"服务器响应不是 JSON"}]);
            });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(parsed, nil); });
    }];
    [task resume];
}

@end
