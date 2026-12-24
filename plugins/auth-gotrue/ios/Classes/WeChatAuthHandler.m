#import "WeChatAuthHandler.h"
#import <WechatOpenSDK/WXApi.h>

static NSString *const WXAppID = @"wx53cfed01110de8cb";
static NSString *const WXLink = @"https://cn.openmuseai.com/auth/wechat/ios/";
static __weak WeChatAuthHandler *active;

@interface WeChatAuthHandler () <WXApiDelegate>
@property(nonatomic, copy) FlutterResult pending;
@property(nonatomic, copy) NSString *state;
@property(nonatomic, strong) NSTimer *timer;
@end

@implementation WeChatAuthHandler
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  WeChatAuthHandler *handler = [[self alloc] init];
  FlutterMethodChannel *channel = [FlutterMethodChannel methodChannelWithName:@"io.openmuse/auth/wechat"
      binaryMessenger:registrar.messenger];
  [registrar addMethodCallDelegate:handler channel:channel];
  active = handler;
}

- (void)finish:(id)value {
  FlutterResult reply = self.pending;
  [self.timer invalidate];
  self.timer = nil;
  self.pending = nil;
  self.state = nil;
  if (reply) reply(value);
}

- (void)fail:(NSString *)reason {
  [self finish:[FlutterError errorWithCode:reason message:@"WeChat authorization did not complete." details:nil]];
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"cancel"]) {
    [self fail:@"canceled"];
    result(nil);
    return;
  }
  if (![call.method isEqualToString:@"authorize"]) { result(FlutterMethodNotImplemented); return; }
  NSString *state = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments[@"state"] : nil;
  if (self.pending || ![state isKindOfClass:NSString.class] ||
      ![[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[A-Za-z0-9_-]{43}"] evaluateWithObject:state]) {
    result([FlutterError errorWithCode:@"unavailable" message:@"Invalid request." details:nil]);
    return;
  }
  self.pending = result;
  self.state = state;
  // Only initialize on an explicit, consented WeChat sign-in.
  if (![WXApi registerApp:WXAppID universalLink:WXLink] || ![WXApi isWXAppInstalled]) {
    [self fail:@"unavailable"];
    return;
  }
  SendAuthReq *request = [SendAuthReq new];
  request.scope = @"snsapi_userinfo";
  request.state = state;
  __weak WeChatAuthHandler *weakSelf = self;
  self.timer = [NSTimer scheduledTimerWithTimeInterval:300 repeats:NO block:^(NSTimer *timer) {
    if (weakSelf.timer == timer) [weakSelf fail:@"canceled"];
  }];
  [WXApi sendReq:request completion:^(BOOL success) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!success && [weakSelf.state isEqualToString:state]) [weakSelf fail:@"unavailable"];
    });
  }];
}

+ (BOOL)handleURL:(NSURL *)url {
  return active.pending && [url.scheme isEqualToString:WXAppID] &&
      [WXApi handleOpenURL:url delegate:active];
}

+ (BOOL)handleActivity:(NSUserActivity *)activity {
  return active.pending && [activity.activityType isEqualToString:NSUserActivityTypeBrowsingWeb] &&
      [activity.webpageURL.absoluteString hasPrefix:WXLink] &&
      [WXApi handleOpenUniversalLink:activity delegate:active];
}

- (void)onResp:(BaseResp *)response {
  if (!self.pending || ![response isKindOfClass:SendAuthResp.class]) return;
  SendAuthResp *auth = (SendAuthResp *)response;
  if (auth.errCode != 0) {
    [self fail:auth.errCode == WXErrCodeUserCancel || auth.errCode == WXErrCodeAuthDeny ? @"canceled" : @"unavailable"];
    return;
  }
  if (![auth.state isEqualToString:self.state] || auth.code.length == 0) {
    [self fail:@"invalid_response"];
    return;
  }
  [self finish:@{@"state":auth.state, @"code":auth.code}];
}
- (void)detachFromEngineForRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  [self fail:@"canceled"];
}
@end
