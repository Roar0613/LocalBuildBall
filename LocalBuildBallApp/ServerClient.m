#import "ServerClient.h"

static NSString *const LBServerURLKey = @"LBServerBaseURL";
static NSString *const LBRoomCodeKey = @"LBRoomCode";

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

+ (NSString *)normalizeRoom:(NSString *)room {
    NSString *lower = [(room ?: @"") lowercaseString];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789_-"];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < lower.length && out.length < 40; i++) {
        unichar c = [lower characterAtIndex:i];
        if ([allowed characterIsMember:c]) [out appendFormat:@"%C", c];
    }
    return [out copy];
}

+ (NSString *)roomCode {
    return [self normalizeRoom:[[NSUserDefaults standardUserDefaults] stringForKey:LBRoomCodeKey]];
}

+ (void)setRoomCode:(NSString *)room {
    NSString *clean = [self normalizeRoom:room];
    [[NSUserDefaults standardUserDefaults] setObject:clean forKey:LBRoomCodeKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (void)analyzeFrame:(NSData *)jpeg
          completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion {
    NSString *base = [self baseURL];
    NSString *room = [self roomCode];
    NSString *urlString;
    if (room.length) {
        NSString *encoded = [room stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
        urlString = [NSString stringWithFormat:@"%@/api/frames/full-analyze?room=%@", base, encoded];
    } else {
        urlString = [NSString stringWithFormat:@"%@/api/frames/full-analyze", base];
    }
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        completion(nil, [NSError errorWithDomain:@"LocalBuildBall" code:10
                                       userInfo:@{NSLocalizedDescriptionKey: @"服务器地址无效"}]);
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 45;
    if (room.length) [req setValue:room forHTTPHeaderField:@"X-Room-Code"];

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
