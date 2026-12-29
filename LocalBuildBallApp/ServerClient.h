#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ServerClient : NSObject

+ (NSString *)baseURL;
+ (void)setBaseURL:(NSString *)url;

/// Uploads the captured frame to /api/frames/full-analyze and returns the parsed JSON.
+ (void)analyzeFrame:(NSData *)jpeg
          completion:(void (^)(NSDictionary * _Nullable json, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
