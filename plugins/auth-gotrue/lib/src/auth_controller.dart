import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';

import 'auth_models.dart';
import 'auth_ports.dart';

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
        OpenMuseAccountAuthenticationController {
  GoTrueAuthenticationController({
    required GoTrueAuthProvider provider,
    required AuthSessionStore store,
    CloudAccountBootstrapper bootstrapper =
        const NoopCloudAccountBootstrapper(),
    DateTime Function()? clock,
    this.refreshSkew = const Duration(minutes: 2),
    this.requirePersistedSession = false,
    this.networkGuard,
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

  bool _disposed = false;
  Future<void> _storeMutation = Future<void>.value();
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
    if (_busy) return;
    _recoverySession = null;
    _signUpUsesSignInCode = false;
    _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
  }

  @override
  Future<void> restore() async {
    final trace = StartupTrace()..mark('auth.restore.begin');
    _recoverySession = null;
    _setSnapshot(const OpenMuseAuthenticationSnapshot.restoring());
    try {
      final restored = await trace.measure(
        'auth.keychain_read',
        () => _mutateStore(_store.read),
      );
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
      // A persisted session was already bootstrapped at sign-in. Token refresh
      // remains mandatory when needed; repeat cloud provisioning must not hold
      // the local workspace behind a network timeout on every process start.
      _publishAuthenticated(usable);
      unawaited(_revalidateRestoredSession(usable, trace));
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
    } finally {
      trace.mark('auth.restore.end', ok: _snapshot.failureCode == null);
    }
  }

  Future<void> _revalidateRestoredSession(
    GoTrueSession session,
    StartupTrace trace,
  ) async {
    try {
      await trace.measure('auth.restore_bootstrap', () => _bootstrap(session));
    } on AuthFailure catch (error) {
      if (_disposed ||
          !identical(_session, session) ||
          !_snapshot.isAuthenticated)
        return;
      if (error.kind == AuthFailureKind.sessionExpired ||
          error.kind == AuthFailureKind.invalidResponse) {
        final clearing = _clearSession();
        _publishFailure(error);
        await clearing;
      } else {
        _authLog('restore bootstrap deferred code=${error.code}');
      }
    } catch (_) {
      // No background error may escape into an unhandled async exception.
      _authLog('restore bootstrap deferred');
    }
  }

  Future<T> _mutateStore<T>(Future<T> Function() action) {
    final operation = _storeMutation.then((_) => action());
    _storeMutation = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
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
      final session = await StartupTrace().measure(
        'auth.password',
        () => _provider.signInWithPassword(email, password),
      );
      _authLog('password sign-in accepted');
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
  Future<void> signOut() async {
    _recoverySession = null;
    final session = _anonymous ? null : _session;
    _anonymous = false;
    try {
      if (session != null) await _provider.logout(session.accessToken);
    } catch (_) {
      // Local sign-out is authoritative; remote revocation is best effort.
    } finally {
      await _clearSession();
      _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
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
        ),
      ),
    );
    late final Future<GoTrueSession> tracked;
    tracked = _provider
        .refresh(session.refreshToken)
        .then((next) async {
          _session = next;
          _publishAuthenticated(next);
          try {
            await _persistWithRetry(next);
          } catch (error, stackTrace) {
            // A rotated refresh token must remain usable in memory even when
            // Windows credential storage is temporarily unavailable.
            _authLog(
              'refresh persist failed type=${error.runtimeType} error=$error\n$stackTrace',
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

  Future<void> _finishSignIn(GoTrueSession session) async {
    _anonymous = false;
    _authLog('bootstrap started');
    await StartupTrace().measure('auth.bootstrap', () => _bootstrap(session));
    _authLog('bootstrap finished');
    try {
      _authLog('session persist started');
      await StartupTrace().measure(
        'auth.persist',
        () => _persistWithRetry(session),
      );
      _authLog('session persist finished');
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
    _session = session;
    _publishAuthenticated(session);
    _authLog('sign-in completed phase=${_snapshot.phase.name}');
  }

  Future<void> _persistWithRetry(GoTrueSession session) =>
      _mutateStore(() async {
        Object? failure;
        for (var attempt = 0; attempt < 3; attempt++) {
          try {
            await _store.write(session);
            if (!requirePersistedSession) return;
            final verified = await _store.read();
            if (verified?.refreshToken == session.refreshToken &&
                verified?.user.id == session.user.id)
              return;
            failure = StateError('session read-back mismatch');
          } on Object catch (error) {
            failure = error;
          }
          if (attempt < 2) {
            await Future<void>.delayed(
              Duration(milliseconds: 100 * (attempt + 1)),
            );
          }
        }
        throw StateError('session persistence failed: $failure');
      });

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
      await _mutateStore(_store.delete);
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
    _snapshot = value;
    notifyListeners();
  }
}
