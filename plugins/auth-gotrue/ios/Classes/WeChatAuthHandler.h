#import <Flutter/Flutter.h>

@interface WeChatAuthHandler : NSObject <FlutterPlugin>
+ (BOOL)handleURL:(NSURL *)url NS_SWIFT_NAME(handleURL(_:));
+ (BOOL)handleActivity:(NSUserActivity *)activity NS_SWIFT_NAME(handle(_:));
@end
