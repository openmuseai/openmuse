import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

import 'auth_models.dart';
import 'auth_ports.dart';
import 'additional_auth_policy.dart';
part 'additional_auth_controller.dart';

const localAnonymousUserId = 'local.anonymous';

bool _isLocalAnonymous(GoTrueSession session) =>
    session.user.id == localAnonymousUserId &&
    session.accessToken == localAnonymousUserId;

GoTrueSession _localAnonymousMarker() => GoTrueSession(
  accessToken: localAnonymousUserId,
  refreshToken: localAnonymousUserId,
  expiresAt: DateTime.utc(9999),
  user: const GoTrueUser(
    id: localAnonymousUserId,
    email: 'anonymous@local.invalid',
  ),
);

final class GoTrueAuthenticationController extends ChangeNotifier
    implements
        OpenMuseAuthenticationController,
        OpenMuseEmailCodeAuthenticationController,
        OpenMuseAccountAuthenticationController,
        OpenMuseAlternativeAuthenticationController,
        OpenMuseConfiguredSignInMethods,
        OpenMuseSignInMethodsDiagnostics {
  GoTrueAuthenticationController({
    required GoTrueAuthProvider provider,
    required AuthSessionStore store,
    CloudAccountBootstrapper bootstrapper =
        const NoopCloudAccountBootstrapper(),
    DateTime Function()? clock,
    this.refreshSkew = const Duration(minutes: 2),
    this.requirePersistedSession = false,
    this.networkGuard,
    this.signInPolicy = const GoTrueSignInPolicy(),
    this.oauthBrowser,
    this.websiteProvider,
    this.douyinAuthorization,
    this.wechatAuthorization,
    this.recoverInterruptedLogout = false,
    this.douyinPreviewWhitelist = false,
  }) : _provider = provider,
       _store = store,
       _bootstrapper = bootstrapper,
       _clock = clock ?? DateTime.now;

  final GoTrueAuthProvider _provider;
  final AuthSessionStore _store;
  final CloudAccountBootstrapper _bootstrapper;
  final DateTime Function() _clock;
  final Duration refreshSkew;
  final bool requirePersistedSession;
  final void Function()? networkGuard;

  final GoTrueSignInPolicy signInPolicy;
  final GoTrueOAuthBrowser? oauthBrowser;
  final GoTrueWebsiteProvider? websiteProvider;
  final DouyinAuthorization? douyinAuthorization;
  final WeChatAuthorization? wechatAuthorization;
  final bool recoverInterruptedLogout;
  Future<void>? _signingOut;
  LogoutJournal? get _journal =>
      recoverInterruptedLogout && _store is LogoutJournal
      ? _store as LogoutJournal
      : null;
  final bool douyinPreviewWhitelist;
  int _alternativeRevision = 0;
  bool _disposed = false,
      _alternativeActive = false,
      _discoveringMethods = false,
      _methodsFailed = false;
  OpenMuseSignInMethodsFailure? _methodsFailure;
  @override
  OpenMuseSignInMethodsFailure? get signInMethodsFailure => _methodsFailure;
  Set<OpenMuseSignInMethod> _methods = const {};
  Future<void>? _discovery;
  Future<void> _persistenceTail = Future.value();
  String? _phoneChallenge;
  String? _linkTicket;
  bool get needsSocialPhone => _linkTicket != null;
  void _dropTicket(String ticket) {
    unawaited(
      (_provider as MobileSocialLink)
          .cancelLink(ticket)
          .catchError((Object _) {}),
    );
  }

  void resetPhoneInput() {
    _phoneChallenge = null;
    _phoneChallengeAt = null;
  }

  DateTime? _phoneChallengeAt, _nextPhoneCodeAt;
  @override
  Set<OpenMuseSignInMethod> get signInMethods => _methods;
  @override
  Set<OpenMuseSignInMethod> get configuredSignInMethods => Set.unmodifiable(
    signInPolicy.methods.where(
      (method) =>
          !signInPolicy.websiteMethods.contains(method) ||
          _methods.contains(method),
    ),
  );
  @override
  bool get discoveringSignInMethods => _discoveringMethods;
  @override
  bool get signInMethodsFailed => _methodsFailed;
  void _notifyMethods() {
    if (!_disposed) notifyListeners();
  }

  @override
  Duration get phoneCodeCooldown {
    final remaining = (_nextPhoneCodeAt ?? _clock()).difference(_clock());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  @override
  Future<void> prepareSignInMethods() => _discoverMethods();
  @override
  Future<void> signInWithProvider(OpenMuseSignInMethod method) =>
      _socialSignIn(method);
  @override
  Future<void> requestPhoneCode(String phone) => _sendPhoneCode(phone);
  @override
  Future<void> verifyPhoneCode(String phone, String code) =>
      _verifyPhoneCode(phone, code);
  @override
  void cancelAlternativeSignIn() {
    _alternativeRevision++;
    final wasActive = _alternativeActive || needsSocialPhone;
    if (_linkTicket case final ticket?) _dropTicket(ticket);
    _linkTicket = null;
    _alternativeActive = false;
    _phoneChallenge = null;
    _phoneChallengeAt = null;
    _methods = const {};
    _methodsFailed = false;
    _methodsFailure = null;
    _discoveringMethods = false;
    _discovery = null;
    unawaited(
      (oauthBrowser?.cancel() ?? Future<void>.value()).catchError(
        (Object _) {},
      ),
    );
    unawaited(
      (douyinAuthorization?.cancel() ?? Future<void>.value()).catchError(
        (Object _) {},
      ),
    );
    unawaited(wechatAuthorization?.cancel().catchError((Object _) {}));
    if (!_disposed) {
      if (wasActive && !snapshot.isAuthenticated)
        _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
      else
        notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    cancelAlternativeSignIn();
    super.dispose();
  }

  GoTrueSession? _session;
  GoTrueSession? _recoverySession;
  bool _signUpUsesSignInCode = false;
  Future<GoTrueSession>? _refreshInFlight;
  var _anonymous = false;
  OpenMuseAuthenticationSnapshot _snapshot =
      const OpenMuseAuthenticationSnapshot.restoring();

  @override
  OpenMuseAuthenticationSnapshot get snapshot => _snapshot;

  bool get _busy =>
      _signingOut != null ||
      _snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
      _snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping;

  @override
  Future<void> signUp(String email, String password) async {
    if (_busy) return;
    _signUpUsesSignInCode = false;
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      final result = await _provider.signUp(email, password);
      if (result.session != null) {
        // Older deployments auto-confirm signups. Require proof of mailbox
        // ownership with a fresh OTP before publishing that session.
        _signUpUsesSignInCode = true;
        await _provider.requestSignInCode(email);
      }
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.awaitingPasscode,
        ),
      );
    } on AuthFailure catch (error) {
      _publishFailure(error);
    } catch (_) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.server,
          'The account could not be created.',
        ),
      );
    }
  }

  @override
  Future<void> verifySignUpCode(String email, String code) async {
    if (_busy) return;
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      final session = _signUpUsesSignInCode
          ? await _provider.signInWithCode(email, code)
          : await _provider.verifySignUpCode(email, code);
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.bootstrapping,
        ),
      );
      await _finishSignIn(session);
      _signUpUsesSignInCode = false;
    } on AuthFailure catch (error) {
      _publishFailure(error);
    } catch (_) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.server,
          'The email code could not be verified.',
        ),
      );
    }
  }

  @override
  Future<void> resendSignUpCode(String email) => _requestCode(
    () => _signUpUsesSignInCode
        ? _provider.requestSignInCode(email)
        : _provider.resendSignUpCode(email),
  );

  @override
  Future<void> requestPasswordRecovery(String email) =>
      _requestCode(() => _provider.requestPasswordRecovery(email));

  Future<void> _requestCode(Future<void> Function() request) async {
    if (_busy) return;
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      await request();
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.awaitingPasscode,
        ),
      );
    } on AuthFailure catch (error) {
      _publishFailure(error);
    } catch (_) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.server,
          'The email could not be sent.',
        ),
      );
    }
  }

  @override
  Future<void> verifyRecoveryCode(String email, String code) async {
    if (_busy) return;
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      _recoverySession = await _provider.verifyRecoveryCode(email, code);
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.awaitingPasswordReset,
        ),
      );
    } on AuthFailure catch (error) {
      _publishFailure(error);
    } catch (_) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.server,
          'The recovery code could not be verified.',
        ),
      );
    }
  }

  @override
  Future<void> resetPassword(String password) async {
    final recovery = _recoverySession;
    if (_busy || recovery == null) return;
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      await _provider.updatePassword(recovery.accessToken, password);
      _recoverySession = null;
      final freshSession = await _provider.signInWithPassword(
        recovery.user.email,
        password,
      );
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.bootstrapping,
        ),
      );
      await _finishSignIn(freshSession);
    } on AuthFailure catch (error) {
      _publishFailure(error);
    } catch (_) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.server,
          'The password could not be updated.',
        ),
      );
    }
  }

  @override
  void cancelPendingFlow() {
    if (_alternativeActive) {
      cancelAlternativeSignIn();
      return;
    }
    if (_busy) return;
    _recoverySession = null;
    _signUpUsesSignInCode = false;
    _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
  }

  @override
  Future<void> restore() async {
    _recoverySession = null;
    _setSnapshot(const OpenMuseAuthenticationSnapshot.restoring());
    try {
      final pending = await _journal?.pendingLogout();
      if (pending != null) {
        _session = null;
        _anonymous = false;
        await _revoke(pending.token, pending.expires);
        _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
        return;
      }
      final restored = await _store.read();
      if (restored == null) {
        _session = null;
        _anonymous = false;
        _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
        return;
      }
      if (_isLocalAnonymous(restored)) {
        _session = null;
        _anonymous = true;
        _publishAnonymous();
        return;
      }
      _anonymous = false;
      _session = restored;
      final usable = await _usableSession();
      await _bootstrap(usable);
      _publishAuthenticated(usable);
    } on AuthFailure catch (error) {
      if (error.kind == AuthFailureKind.sessionExpired ||
          error.kind == AuthFailureKind.invalidResponse) {
        await _clearSession();
        _publishFailure(error);
      } else if (_session case final session?) {
        // A temporary network or bootstrap failure must not discard the
        // saved refresh token. Local work can continue and Cloud retries later.
        _authLog('restore deferred code=${error.code}');
        _publishAuthenticated(session);
      } else {
        _publishFailure(error);
      }
    } catch (error, stackTrace) {
      _authLog(
        'restore failed without deleting saved session '
        'type=${error.runtimeType} error=$error\n$stackTrace',
      );
      _publishFailure(
        const AuthFailure(AuthFailureKind.sessionStorage, '登录状态暂时无法读取，请稍后重试。'),
      );
    }
  }

  @override
  Future<void> signInWithPassword(String email, String password) async {
    if (_snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
        _snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping) {
      _authLog('password sign-in ignored phase=${_snapshot.phase.name}');
      return;
    }
    _authLog('password sign-in started');
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      final session = await _provider.signInWithPassword(email, password);
      _authLog('password sign-in accepted user=${session.user.id}');
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.bootstrapping,
        ),
      );
      await _finishSignIn(session);
    } on AuthFailure catch (error) {
      _authLog(
        'password sign-in AuthFailure code=${error.code} status=${error.statusCode} message=${error.safeMessage}',
      );
      _publishFailure(error);
    } catch (error, stackTrace) {
      _authLog(
        'password sign-in failed type=${error.runtimeType} error=$error\n$stackTrace',
      );
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.bootstrap,
          'The account workspace could not be initialized.',
        ),
      );
    }
  }

  @override
  Future<void> requestSignInCode(String email) async {
    if (_snapshot.phase == OpenMuseAuthenticationPhase.submitting) return;
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      await _provider.requestSignInCode(email);
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.awaitingPasscode,
        ),
      );
    } on AuthFailure catch (error) {
      _publishFailure(error);
    } catch (_) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.server,
          'The sign-in email could not be sent.',
        ),
      );
    }
  }

  @override
  Future<void> signInWithCode(String email, String code) async {
    if (_snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
        _snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping) {
      return;
    }
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      final session = await _provider.signInWithCode(email, code);
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.bootstrapping,
        ),
      );
      await _finishSignIn(session);
    } on AuthFailure catch (error) {
      _publishFailure(error);
    } catch (error, stackTrace) {
      debugPrint('OpenMuse code sign-in failed: $error\n$stackTrace');
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.bootstrap,
          'The account workspace could not be initialized.',
        ),
      );
    }
  }

  /// Local workspace entry from the previous desktop sign-in screen.
  /// No GoTrue request is made and no credential is exposed to Cloud calls.
  Future<void> signInAnonymously() async {
    if (_snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
        _snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping) {
      return;
    }
    _session = null;
    _recoverySession = null;
    _refreshInFlight = null;
    _anonymous = true;
    try {
      await _store.write(_localAnonymousMarker());
    } catch (error, stackTrace) {
      _authLog(
        'anonymous persist failed type=${error.runtimeType} error=$error\n$stackTrace',
      );
    }
    _publishAnonymous();
  }

  @override
  Future<String?> accessToken({bool forceRefresh = false}) async {
    if (_anonymous || _session == null) return null;
    checkAuthNetwork(networkGuard);
    try {
      final session = forceRefresh
          ? await _refreshSession()
          : await _usableSession();
      checkAuthNetwork(networkGuard);
      return session.accessToken;
    } on AuthFailure catch (error) {
      if (error.kind == AuthFailureKind.sessionExpired) {
        await _clearSession();
        _publishFailure(error);
      }
      rethrow;
    }
  }

  @override
  Future<void> signOut() {
    final running = _signingOut;
    if (running != null) return running;
    final current = _session;
    if (!_anonymous && current != null) _journal?.recordLogoutIntent(current);
    return _signingOut = _signOut().whenComplete(() => _signingOut = null);
  }

  Future<void> _revoke(String token, DateTime expires) async {
    try {
      if (expires.isAfter(_clock().toUtc())) {
        await _provider.logout(token).timeout(const Duration(seconds: 5));
      }
      if ((await _journal?.pendingLogout())?.token == token) {
        await _store.delete();
      }
    } catch (_) {
      // Leave the encrypted marker for the next startup, never refresh it.
    }
  }

  Future<void> _signOut() async {
    cancelAlternativeSignIn();
    _recoverySession = null;
    final session = _anonymous ? null : _session;
    _anonymous = false;
    final journal = _journal;
    if (session != null && journal != null) {
      _session = null;
      _recoverySession = null;
      _refreshInFlight = null;
      // Serialize with a refresh already writing to the same secure-store key.
      await _persistenceTail;
      try {
        await journal.markForLogout(session);
      } catch (_) {
        await _clearSession();
      }
      _setSnapshot(const OpenMuseAuthenticationSnapshot.restoring());
      await _revoke(session.accessToken, session.expiresAt);
      _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
      return;
    }
    // Local revocation must complete before waiting for a remote service.
    // A slow/offline logout must not leave credentials available to a reload.
    await _clearSession();
    _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
    try {
      if (session != null) await _provider.logout(session.accessToken);
    } catch (_) {
      // Local sign-out is authoritative; remote revocation is best effort.
    }
  }

  Future<GoTrueSession> _usableSession() async {
    final session = _session;
    if (session == null) throw const AuthFailure.sessionExpired();
    if (!session.expiresAt.isAfter(_clock().toUtc().add(refreshSkew))) {
      return _refreshSession();
    }
    return session;
  }

  Future<GoTrueSession> _refreshSession() {
    final running = _refreshInFlight;
    if (running != null) return running;
    final session = _session;
    if (session == null) {
      return Future<GoTrueSession>.error(const AuthFailure.sessionExpired());
    }
    _setSnapshot(
      OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.refreshing,
        identity: OpenMuseAuthenticatedIdentity(
          subject: session.user.id,
          email: session.user.email,
          phone: session.user.phone,
          displayName: session.user.displayName,
          provider: session.user.oauthProvider,
        ),
      ),
    );
    late final Future<GoTrueSession> tracked;
    tracked = _provider
        .refresh(session.refreshToken)
        .then((next) async {
          void checkCurrent() {
            if (_disposed || !identical(_session, session)) {
              throw const AuthFailure(
                AuthFailureKind.canceled,
                'The session changed during refresh.',
              );
            }
          }

          checkCurrent();
          _session = next;
          _publishAuthenticated(next);
          try {
            await _persistWithRetry(
              next,
              isCurrent: () => !_disposed && identical(_session, next),
            );
          } catch (error, stackTrace) {
            // A rotated refresh token must remain usable in memory even when
            // Windows credential storage is temporarily unavailable.
            _authLog(
              'refresh persist failed type=${error.runtimeType} error=$error\n$stackTrace',
            );
          }
          if (_disposed || !identical(_session, next)) {
            throw const AuthFailure(
              AuthFailureKind.canceled,
              'The session changed during refresh.',
            );
          }
          return next;
        })
        .onError((Object error, StackTrace stackTrace) {
          if (identical(_session, session) &&
              _snapshot.phase == OpenMuseAuthenticationPhase.refreshing) {
            _publishAuthenticated(session);
          }
          Error.throwWithStackTrace(error, stackTrace);
        })
        .whenComplete(() {
          if (identical(_refreshInFlight, tracked)) _refreshInFlight = null;
        });
    _refreshInFlight = tracked;
    return tracked;
  }

  Future<void> _finishSignIn(
    GoTrueSession session, {
    bool Function()? isCurrent,
  }) async {
    bool current() => !_disposed && (isCurrent?.call() ?? true);
    void checkCurrent() {
      if (!current()) throw const _AuthFlowCanceled();
    }

    checkCurrent();
    _anonymous = false;
    _authLog('bootstrap started');
    await _bootstrap(session);
    checkCurrent();
    _authLog('bootstrap finished');
    try {
      _authLog('session persist started');
      await _persistWithRetry(session, isCurrent: current);
      _authLog('session persist finished');
    } on _AuthFlowCanceled {
      rethrow;
    } catch (error, stackTrace) {
      // Keychain entitlement or ACL failures must not discard a session that
      // GoTrue and the account workspace already accepted.
      _authLog(
        'session persist failed type=${error.runtimeType} error=$error\n$stackTrace',
      );
      if (requirePersistedSession) {
        throw const AuthFailure(
          AuthFailureKind.sessionStorage,
          '无法安全保存登录状态，请检查设备存储后重试。',
        );
      }
    }
    checkCurrent();
    _alternativeActive = false;
    _session = session;
    _publishAuthenticated(session);
    _authLog('sign-in completed phase=${_snapshot.phase.name}');
  }

  Future<void> _persistWithRetry(
    GoTrueSession session, {
    bool Function()? isCurrent,
  }) {
    final result = _persistenceTail.then(
      (_) => _persistSessionWithRetry(session, isCurrent: isCurrent),
    );
    _persistenceTail = result.catchError((Object _) {});
    return result;
  }

  Future<void> _persistSessionWithRetry(
    GoTrueSession session, {
    bool Function()? isCurrent,
  }) async {
    Object? failure;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (isCurrent?.call() == false) throw const _AuthFlowCanceled();
        await _store.write(session);
        if (isCurrent?.call() == false) {
          final saved = await _store.read();
          if (saved?.accessToken == session.accessToken) await _store.delete();
          throw const _AuthFlowCanceled();
        }
        if (!requirePersistedSession) return;
        final verified = await _store.read();
        if (isCurrent?.call() == false) {
          if (verified?.accessToken == session.accessToken)
            await _store.delete();
          throw const _AuthFlowCanceled();
        }
        if (verified?.refreshToken == session.refreshToken &&
            verified?.user.id == session.user.id)
          return;
        failure = StateError('session read-back mismatch');
      } on _AuthFlowCanceled {
        rethrow;
      } on Object catch (error) {
        failure = error;
      }
      if (attempt < 2) {
        await Future<void>.delayed(Duration(milliseconds: 100 * (attempt + 1)));
      }
    }
    throw StateError('session persistence failed: $failure');
  }

  Future<void> _bootstrap(GoTrueSession session) async {
    try {
      await _bootstrapper.bootstrap(session);
    } on AuthFailure catch (error) {
      _authLog(
        'bootstrap AuthFailure code=${error.code} status=${error.statusCode} message=${error.safeMessage}',
      );
      rethrow;
    } catch (error, stackTrace) {
      _authLog(
        'bootstrap failed type=${error.runtimeType} error=$error\n$stackTrace',
      );
      throw const AuthFailure(
        AuthFailureKind.bootstrap,
        'The account workspace could not be initialized.',
      );
    }
  }

  void _authLog(String message) {
    debugPrint('OpenMuse auth: $message');
  }

  void _publishAnonymous() {
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.authenticated,
        identity: OpenMuseAuthenticatedIdentity(
          subject: localAnonymousUserId,
          email: 'Anonymous mode',
        ),
      ),
    );
  }

  Future<void> _clearSession() async {
    _session = null;
    _recoverySession = null;
    _anonymous = false;
    _refreshInFlight = null;
    try {
      await _store.delete();
    } catch (_) {
      // A Keychain ACL or transient storage failure must not leave the UI in
      // the restoring phase forever. The in-memory credential is still gone.
    }
  }

  void _publishAuthenticated(GoTrueSession session) {
    _setSnapshot(
      OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.authenticated,
        identity: OpenMuseAuthenticatedIdentity(
          subject: session.user.id,
          email: session.user.email,
          phone: session.user.phone,
          displayName: session.user.displayName,
          provider: session.user.oauthProvider,
        ),
      ),
    );
  }

  void _publishFailure(AuthFailure failure) {
    _setSnapshot(
      OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.failure,
        failureCode: failure.code,
        failureMessage: failure.safeMessage,
      ),
    );
  }

  void _setSnapshot(OpenMuseAuthenticationSnapshot value) {
    if (_disposed) return;
    _snapshot = value;
    notifyListeners();
  }
}
