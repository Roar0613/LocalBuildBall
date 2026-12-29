#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ServerClient : NSObject

+ (NSString *)baseURL;
+ (void)setBaseURL:(NSString *)url;

/// 房间码：多台设备共用同一服务器时用于隔离数据；留空表示公共房间（default）。
+ (NSString *)roomCode;
+ (void)setRoomCode:(NSString *)room;

/// Uploads the captured frame to /api/frames/full-analyze and returns the parsed JSON.
+ (void)analyzeFrame:(NSData *)jpeg
          completion:(void (^)(NSDictionary * _Nullable json, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
