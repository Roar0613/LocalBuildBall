#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ServerClient : NSObject

+ (NSString *)baseURL;
+ (void)setBaseURL:(NSString *)url;

/// 本机房间码：每次 App 启动随机生成 6 位（大写字母 + 数字，去除易混淆字符），
/// 在首页展示；网站输入该码后需本机确认才能读取对应房间的数据。
+ (NSString *)roomCode;
+ (NSString *)roomDisplayCode;

/// iPad 轮询：是否有网站正在请求进入本机房间。
+ (void)fetchPendingPairing:(void (^)(NSDictionary * _Nullable request, NSError * _Nullable error))completion;

/// 房间心跳：App 存活期间定时调用，停止心跳后服务器会销毁该房间。
+ (void)heartbeatRoomWithCompletion:(void (^ _Nullable)(BOOL ok))completion;

/// App 退出时主动关闭房间：服务器立即销毁房间、配对状态与对局数据。
+ (void)closeRoomWithCompletion:(void (^ _Nullable)(BOOL ok))completion;

/// 本机对网站请求做出允许/拒绝决定。
+ (void)decidePairing:(NSString *)requestId approve:(BOOL)approve completion:(void (^)(BOOL ok))completion;

/// Uploads the captured frame to /api/frames/full-analyze?room=... and returns the parsed JSON.
+ (void)analyzeFrame:(NSData *)jpeg
          completion:(void (^)(NSDictionary * _Nullable json, NSError * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
