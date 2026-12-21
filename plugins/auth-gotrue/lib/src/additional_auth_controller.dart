part of 'auth_controller.dart';

final class _AuthFlowCanceled implements Exception {
  const _AuthFlowCanceled();
}

extension _AlternativeSignIn on GoTrueAuthenticationController {
  bool _currentAlternative(int revision) =>
      !_disposed && revision == _alternativeRevision;
  GoTrueAlternativeProvider get _alternativeProvider {
    final provider = _provider;
    if (provider is! GoTrueAlternativeProvider)
      throw const AuthFailure(
        AuthFailureKind.unavailable,
        'This sign-in method is unavailable.',
      );
    return provider as GoTrueAlternativeProvider;
  }

  Future<void> _discoverMethods() async {
    if (_disposed ||
        signInPolicy.methods.isEmpty ||
        _provider is! GoTrueAlternativeProvider)
      return;
    final existing = _discovery;
    if (existing != null) return existing;
    final revision = _alternativeRevision;
    _discoveringMethods = true;
    _methodsFailed = false;
    _methodsFailure = null;
    _notifyMethods();
    late Future<void> work;
    work = Future<void>.microtask(() async {
      try {
        checkAuthNetwork(networkGuard);
        final websites = signInPolicy.websiteMethods;
        final settings = signInPolicy.methods.any((m) => !websites.contains(m))
            ? await _provider.settings()
            : null;
        if (!_currentAlternative(revision)) return;
        final websiteSettings = websites.isEmpty
            ? null
            : await websiteProvider?.settings();
        if (!_currentAlternative(revision)) return;
        _methods = Set.unmodifiable(
          signInPolicy.methods.where((method) {
            if (method == OpenMuseSignInMethod.phone) {
              return settings?.phoneEnabled == true;
            }
            final website = websites.contains(method);
            final nativeDouyin =
                method == OpenMuseSignInMethod.douyin && !website;
            final supported = nativeDouyin
                ? douyinAuthorization != null &&
                      _provider is GoTrueDouyinProvider
                : oauthBrowser != null;
            final catalog = website ? websiteSettings : settings;
            return supported &&
                catalog?.providers.contains(signInPolicy.provider(method)) ==
                    true;
          }),
        );
      } on Object catch (error) {
        if (_currentAlternative(revision)) {
          _methods = const {};
          _methodsFailed = true;
          _methodsFailure = switch (error) {
            AuthFailure(kind: AuthFailureKind.network) =>
              OpenMuseSignInMethodsFailure.network,
            AuthFailure(
              kind: AuthFailureKind.server || AuthFailureKind.invalidResponse,
            ) =>
              OpenMuseSignInMethodsFailure.service,
            _ => OpenMuseSignInMethodsFailure.other,
          };
        }
      } finally {
        if (identical(_discovery, work)) _discovery = null;
        if (_currentAlternative(revision)) {
          _discoveringMethods = false;
          _notifyMethods();
        }
      }
    });
    _discovery = work;
    await work;
  }

  Future<void> _socialSignIn(OpenMuseSignInMethod method) async {
    if (_busy || _disposed) return;
    final website = signInPolicy.websiteMethods.contains(method);
    final nativeDouyin = method == OpenMuseSignInMethod.douyin && !website;
    if (method == OpenMuseSignInMethod.phone ||
        !configuredSignInMethods.contains(method) ||
        (website && websiteProvider == null) ||
        (nativeDouyin
            ? douyinAuthorization == null || _provider is! GoTrueDouyinProvider
            : oauthBrowser == null)) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.unavailable,
          'This sign-in method is unavailable.',
        ),
      );
      return;
    }
    final revision = ++_alternativeRevision;
    // Keep the advertised website choices while a popup is open.
    _discovery = null;
    _discoveringMethods = false;
    _methodsFailed = false;
    _methodsFailure = null;
    _alternativeActive = true;
    _setSnapshot(
      const OpenMuseAuthenticationSnapshot(
        phase: OpenMuseAuthenticationPhase.submitting,
      ),
    );
    try {
      checkAuthNetwork(networkGuard);
      final GoTrueSession session;
      if (nativeDouyin) {
        final code = await douyinAuthorization!.authorize(
          joinPreviewWhitelist: douyinPreviewWhitelist,
        );
        if (!_currentAlternative(revision)) return;
        checkAuthNetwork(networkGuard);
        session = await (_provider as GoTrueDouyinProvider).exchangeDouyinCode(
          code,
        );
        if (kDebugMode) debugPrint('OpenMuseDouyin session_issued');
      } else {
        final transaction = GoTruePkceTransaction(
          oauthBrowser!.callbackUri,
          now: _clock(),
        );
        final broker = website ? websiteProvider! : _alternativeProvider;
        final uri = broker.authorizationUri(
          provider: signInPolicy.provider(method),
          redirectTo: transaction.redirectTo,
          challenge: transaction.challenge,
        );
        final callback = await oauthBrowser!.authenticate(uri);
        if (!_currentAlternative(revision)) return;
        final code = transaction.consume(callback, now: _clock());
        checkAuthNetwork(networkGuard);
        session = await broker.exchangeAuthorizationCode(
          code,
          transaction.verifier,
        );
      }
      if (!_currentAlternative(revision)) return;
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.bootstrapping,
        ),
      );
      await _finishSignIn(
        session,
        isCurrent: () => _currentAlternative(revision),
      );
      if (kDebugMode && method == OpenMuseSignInMethod.douyin) {
        debugPrint('OpenMuseDouyin sign_in_completed');
      }
    } on _AuthFlowCanceled {
      // The user canceled; a stale result cannot become a session.
    } on AuthFailure catch (error) {
      if (_currentAlternative(revision)) {
        if (error.kind == AuthFailureKind.canceled) {
          _setSnapshot(const OpenMuseAuthenticationSnapshot.signedOut());
        } else {
          _publishFailure(error);
        }
      }
    } on Object {
      if (_currentAlternative(revision))
        _publishFailure(
          const AuthFailure(
            AuthFailureKind.server,
            'Sign-in did not complete. Please retry.',
          ),
        );
    } finally {
      if (_currentAlternative(revision)) _alternativeActive = false;
    }
  }

  Future<void> _sendPhoneCode(String value) async {
    if (_busy || _disposed) return;
    if (!signInPolicy.methods.contains(OpenMuseSignInMethod.phone)) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.unavailable,
          'Phone sign-in is unavailable.',
        ),
      );
      return;
    }
    if (phoneCodeCooldown > Duration.zero) {
      _publishFailure(
        const AuthFailure(
          AuthFailureKind.rateLimited,
          'Please wait before requesting another code.',
        ),
      );
      return;
    }
    final revision = ++_alternativeRevision;
    // Discovery is advisory. A configured choice can start immediately; the
    // authorization service remains authoritative for provider availability.
    _discovery = null;
    _discoveringMethods = false;
    _methodsFailed = false;
    _methodsFailure = null;
    _alternativeActive = true;
    try {
      final phone = normalizeChinaPhone(value);
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.submitting,
        ),
      );
      checkAuthNetwork(networkGuard);
      await _alternativeProvider.requestPhoneCode(phone);
      if (!_currentAlternative(revision)) return;
      _phoneChallenge = phone;
      _phoneChallengeAt = _clock();
      _nextPhoneCodeAt = _clock().add(const Duration(seconds: 60));
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.awaitingPasscode,
        ),
      );
    } on AuthFailure catch (error) {
      if (_currentAlternative(revision)) {
        if (error.kind == AuthFailureKind.rateLimited)
          _nextPhoneCodeAt = _clock().add(const Duration(seconds: 60));
        _publishFailure(error);
      }
    } on Object {
      if (_currentAlternative(revision))
        _publishFailure(
          const AuthFailure(
            AuthFailureKind.network,
            'The verification code could not be sent.',
          ),
        );
    }
  }

  Future<void> _verifyPhoneCode(String value, String code) async {
    if (_busy || _disposed) return;
    final revision = _alternativeRevision;
    try {
      final phone = normalizeChinaPhone(value);
      if (!signInPolicy.methods.contains(OpenMuseSignInMethod.phone) ||
          phone != _phoneChallenge ||
          _phoneChallengeAt == null ||
          _clock().difference(_phoneChallengeAt!) >
              const Duration(minutes: 5) ||
          !RegExp(r'^[0-9]{6}$').hasMatch(code.trim())) {
        throw const AuthFailure(
          AuthFailureKind.invalidCode,
          'The code is invalid or has expired.',
        );
      }
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.submitting,
        ),
      );
      checkAuthNetwork(networkGuard);
      final session = await _alternativeProvider.verifyPhoneCode(
        phone,
        code.trim(),
      );
      if (!_currentAlternative(revision)) return;
      _setSnapshot(
        const OpenMuseAuthenticationSnapshot(
          phase: OpenMuseAuthenticationPhase.bootstrapping,
        ),
      );
      await _finishSignIn(
        session,
        isCurrent: () => _currentAlternative(revision),
      );
      if (_currentAlternative(revision)) _phoneChallenge = null;
    } on _AuthFlowCanceled {
    } on AuthFailure catch (error) {
      if (_currentAlternative(revision)) _publishFailure(error);
    } on Object {
      if (_currentAlternative(revision))
        _publishFailure(
          const AuthFailure(
            AuthFailureKind.server,
            'Phone sign-in did not complete.',
          ),
        );
    }
  }
}
