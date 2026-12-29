#import "WeChatAuthHandler.h"
#import "DouyinAuthPlugin.h"
#import <DouyinOpenSDK/DouyinOpenSDKAuth.h>

static NSString *const OpenMuseDouyinClientKey = @"awo7yber0l4m9pcy";
static __weak DouyinAuthPlugin *activePlugin;

@interface DouyinAuthPlugin () <DouyinOpenSDKLogDelegate>
@property(nonatomic, copy) FlutterResult pending;
@property(nonatomic, copy) NSString *state;
@property(nonatomic, strong) DouyinOpenSDKAuthRequest *request;
@property(nonatomic, strong) NSTimer *timeout;
@property(nonatomic, assign) BOOL initialized;
@end

@implementation DouyinAuthPlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  DouyinAuthPlugin *instance = [[DouyinAuthPlugin alloc] init];
  FlutterMethodChannel *channel = [FlutterMethodChannel methodChannelWithName:@"io.openmuse/auth/douyin"
      binaryMessenger:registrar.messenger];
  [registrar addMethodCallDelegate:instance channel:channel];
  [registrar addApplicationDelegate:instance];
  [WeChatAuthHandler registerWithRegistrar:registrar];
  activePlugin = instance;
  // Do not touch the SDK while registering: consent has not been obtained.
}
- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"cancel"]) { [self fail:@"canceled"]; result(nil); return; }
  if (![call.method isEqualToString:@"authorize"]) { result(FlutterMethodNotImplemented); return; }
  if (self.pending) { result([FlutterError errorWithCode:@"unavailable" message:@"Sign-in is in progress." details:nil]); return; }
  NSDictionary *args = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : @{};
  NSString *state = args[@"state"], *scope = args[@"scope"];
  NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9_-]{43}$" options:0 error:nil];
  if (![state isKindOfClass:NSString.class] || [pattern numberOfMatchesInString:state options:0 range:NSMakeRange(0,state.length)] != 1 ||
      ![@[@"user_info", @"user_info,trial.whitelist"] containsObject:scope]) {
    result([FlutterError errorWithCode:@"unavailable" message:@"Authorization is unavailable." details:nil]); return;
  }
  UIViewController *presenter = nil;
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) presenter = window.rootViewController;
  }
  while (presenter.presentedViewController) presenter = presenter.presentedViewController;
  if (!presenter) { result([FlutterError errorWithCode:@"unavailable" message:@"Authorization is unavailable." details:nil]); return; }
  self.pending = result; self.state = state;
  self.timeout = [NSTimer scheduledTimerWithTimeInterval:300 target:self selector:@selector(expired:) userInfo:nil repeats:NO];
  // The caller has passed the explicit consent and sign-in action gates.
  DouyinOpenSDKApplicationDelegate *sdk = DouyinOpenSDKApplicationDelegate.sharedInstance;
  sdk.logDelegate = self;
  sdk.openAutoTracker = NO;
  if (!self.initialized) {
    if (![sdk registerAppId:OpenMuseDouyinClientKey]) { [self fail:@"unavailable"]; return; }
    [sdk application:nil didFinishLaunchingWithOptions:nil];
    self.initialized = YES;
  }
  sdk.openAutoTracker = NO;
  DouyinOpenSDKAuthRequest *request = [[DouyinOpenSDKAuthRequest alloc] init];
  request.permissions = [NSOrderedSet orderedSetWithArray:[scope componentsSeparatedByString:@","]]; request.state = state;
  self.request = request;
  __weak DouyinAuthPlugin *weakSelf = self;
  BOOL sent = [request sendAuthRequestViewController:presenter completeBlock:^(DouyinOpenSDKAuthResponse *response) {
    dispatch_async(dispatch_get_main_queue(), ^{
      DouyinAuthPlugin *self = weakSelf;
      if (!self || self.request != request || !self.pending) return;
      if (response.errCode != 0) { [self fail:response.errCode == -2 ? @"canceled" : @"unavailable"]; return; }
      if (![response.state isEqualToString:self.state]) { [self fail:@"invalid_response"]; return; }
      FlutterResult callback = self.pending;
      NSDictionary *value = @{@"state":response.state, @"code":response.code ?: @""};
      [self clear]; callback(value);
    });
  }];
  if (!sent) [self fail:@"unavailable"];
}
- (void)expired:(NSTimer *)timer { [self fail:@"canceled"]; }
- (void)onLog:(NSString *)logInfo { /* SDK payloads must not enter app logs. */ }
- (void)clear { self.pending=nil; self.state=nil; self.request=nil; [self.timeout invalidate]; self.timeout=nil; }
- (void)fail:(NSString *)code { FlutterResult callback=self.pending; [self clear]; if(callback) callback([FlutterError errorWithCode:code message:@"Authorization did not complete." details:nil]); }
+ (BOOL)handleURL:(NSURL *)url {
  if (!activePlugin.pending || ![url.scheme isEqualToString:OpenMuseDouyinClientKey]) return NO;
  return [DouyinOpenSDKApplicationDelegate.sharedInstance application:nil openURL:url sourceApplication:nil annotation:nil];
}
- (BOOL)application:(UIApplication *)application openURL:(NSURL *)url options:(NSDictionary<UIApplicationOpenURLOptionsKey,id> *)options {
  return [DouyinAuthPlugin handleURL:url];
}
- (void)detachFromEngineForRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar { [self fail:@"canceled"]; }
@end
