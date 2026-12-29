import 'auth_models.dart';

abstract interface class GoTrueAuthProvider {
  Future<GoTrueSignUpResult> signUp(String email, String password);
  Future<GoTrueSession> verifySignUpCode(String email, String code);
  Future<void> resendSignUpCode(String email);
  Future<void> requestPasswordRecovery(String email);
  Future<GoTrueSession> verifyRecoveryCode(String email, String code);
  Future<void> updatePassword(String accessToken, String password);
  Future<GoTrueSession> signInWithPassword(String email, String password);
  Future<void> requestSignInCode(String email);
  Future<GoTrueSession> signInWithCode(String email, String code);
  Future<GoTrueSession> refresh(String refreshToken);
  Future<GoTrueUser> currentUser(String accessToken);
  Future<void> logout(String accessToken);
  Future<GoTrueSettings> settings();
}

abstract interface class AuthSessionStore {
  Future<GoTrueSession?> read();
  Future<void> write(GoTrueSession session);
  Future<void> delete();
}

abstract interface class CloudAccountBootstrapper {
  Future<void> bootstrap(GoTrueSession session);
}

final class NoopCloudAccountBootstrapper implements CloudAccountBootstrapper {
  const NoopCloudAccountBootstrapper();

  @override
  Future<void> bootstrap(GoTrueSession session) async {}
}

final class MemoryAuthSessionStore implements AuthSessionStore {
  GoTrueSession? _session;

  @override
  Future<void> delete() async => _session = null;

  @override
  Future<GoTrueSession?> read() async => _session;

  @override
  Future<void> write(GoTrueSession session) async => _session = session;
}

/// Incremental GoTrue capability; old providers and email-only test doubles keep
/// their existing contract. All sessions still use AuthSessionStore.
abstract interface class GoTrueAlternativeProvider {
  Uri authorizationUri({
    required String provider,
    required Uri redirectTo,
    required String challenge,
  });
  Future<GoTrueSession> exchangeAuthorizationCode(String code, String verifier);
  Future<void> requestPhoneCode(String phone);
  Future<GoTrueSession> verifyPhoneCode(String phone, String code);
}

/// Browser authorization and code exchange can run on a separate broker
/// while password login, refresh and logout stay on the primary service.
abstract interface class GoTrueWebsiteProvider
    implements GoTrueAlternativeProvider {
  Future<GoTrueSettings> settings();
}

abstract interface class GoTrueOAuthBrowser {
  Uri get callbackUri;
  Future<Uri> authenticate(Uri authorizationUri);
  Future<void> cancel();
}

/// Native authorization returns a one-time code, never a platform access token.
abstract interface class DouyinAuthorization {
  Future<String> authorize({bool joinPreviewWhitelist = false});
  Future<void> cancel();
}

abstract interface class GoTrueDouyinProvider {
  Future<GoTrueSession> exchangeDouyinCode(String code);
}

/// Pending tickets are not credentials for Cloud APIs. Never persist them.
abstract interface class MobileSocialLink {
  Future<({GoTrueSession? session, String? ticket})> startSocialLink(
    String provider,
    String code, {
    String? verifier,
  });
  Future<void> sendLinkCode(String ticket, String phone);
  Future<GoTrueSession> finishLink(String ticket, String phone, String code);
  Future<void> cancelLink(String ticket);
}

abstract interface class WeChatAuthorization {
  Future<String> authorize();
  Future<void> cancel();
}

/// An encrypted, logout-only marker must never be restored as a login.
abstract interface class LogoutJournal {
  void recordLogoutIntent(GoTrueSession session);
  Future<void> markForLogout(GoTrueSession session);
  Future<({String token, DateTime expires})?> pendingLogout();
}
