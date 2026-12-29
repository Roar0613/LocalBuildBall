#import "ServerClient.h"

static NSString *const LBServerURLKey = @"LBServerBaseURL";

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

+ (void)analyzeFrame:(NSData *)jpeg
          completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *urlString = [NSString stringWithFormat:@"%@/api/frames/full-analyze", [self baseURL]];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        completion(nil, [NSError errorWithDomain:@"LocalBuildBall" code:10
                                       userInfo:@{NSLocalizedDescriptionKey: @"服务器地址无效"}]);
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 45;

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
