import 'package:flutter/widgets.dart';

enum OpenMuseAuthenticationPhase {
  restoring,
  signedOut,
  submitting,
  bootstrapping,
  awaitingPasscode,
  awaitingPasswordReset,
  authenticated,
  refreshing,
  failure,
}

@immutable
final class OpenMuseAuthenticatedIdentity {
  const OpenMuseAuthenticatedIdentity({
    required this.subject,
    required this.email,
    this.phone,
    this.displayName,
    this.provider,
  });

  final String subject;
  final String email;
  final String? phone;
  final String? displayName, provider;
  String? get contactLabel => email.isNotEmpty
      ? email
      : phone?.isNotEmpty == true
      ? phone
      : null;
  String get displayLabel => displayName ?? contactLabel ?? subject;
}

@immutable
final class OpenMuseAuthenticationSnapshot {
  const OpenMuseAuthenticationSnapshot({
    required this.phase,
    this.identity,
    this.failureCode,
    this.failureMessage,
  });

  const OpenMuseAuthenticationSnapshot.restoring()
    : this(phase: OpenMuseAuthenticationPhase.restoring);

  const OpenMuseAuthenticationSnapshot.signedOut()
    : this(phase: OpenMuseAuthenticationPhase.signedOut);

  final OpenMuseAuthenticationPhase phase;
  final OpenMuseAuthenticatedIdentity? identity;
  final String? failureCode;
  final String? failureMessage;

  bool get isAuthenticated =>
      phase == OpenMuseAuthenticationPhase.authenticated ||
      phase == OpenMuseAuthenticationPhase.refreshing;
}

abstract interface class OpenMuseAuthenticationController
    implements Listenable {
  OpenMuseAuthenticationSnapshot get snapshot;

  Future<void> restore();

  Future<void> signInWithPassword(String email, String password);

  Future<String?> accessToken({bool forceRefresh = false});

  Future<void> signOut();
}

/// Optional email magic-link/passcode capability. Hosts and login surfaces
/// feature-detect it instead of forcing every authentication provider to
/// implement GoTrue-specific flows.
abstract interface class OpenMuseEmailCodeAuthenticationController {
  Future<void> requestSignInCode(String email);

  Future<void> signInWithCode(String email, String code);
}

/// Optional account lifecycle capability used by the shared auth screen.
abstract interface class OpenMuseAccountAuthenticationController {
  Future<void> signUp(String email, String password);
  Future<void> verifySignUpCode(String email, String code);
  Future<void> resendSignUpCode(String email);
  Future<void> requestPasswordRecovery(String email);
  Future<void> verifyRecoveryCode(String email, String code);
  Future<void> resetPassword(String password);
  void cancelPendingFlow();
}

/// Optional, privileged contribution supplied by a built-in authentication
/// plugin. Hosts select it explicitly when more than one provider is active.
abstract interface class OpenMuseAuthenticationContributor {
  OpenMuseAuthenticationController get authentication;

  Widget buildAuthenticationGate(
    BuildContext context, {
    required Widget authenticatedChild,
  });
}

/// Optional methods owned by an authentication plugin. Public metadata may load
/// before consent; actual authentication still requires explicit consent.
enum OpenMuseSignInMethod { wechat, google, apple, phone, douyin }

/// Optional, local-only catalogue for presenting sign-in choices before consent.
/// Values come from the installed policy, never a network request. They describe
/// configured choices, not verified availability or permission to authenticate.
abstract interface class OpenMuseConfiguredSignInMethods {
  Set<OpenMuseSignInMethod> get configuredSignInMethods;
}

/// Optional, non-sensitive discovery diagnostic for user-facing notices.
enum OpenMuseSignInMethodsFailure { network, service, other }

abstract interface class OpenMuseSignInMethodsDiagnostics {
  OpenMuseSignInMethodsFailure? get signInMethodsFailure;
}

abstract interface class OpenMuseAlternativeAuthenticationController {
  Set<OpenMuseSignInMethod> get signInMethods;
  bool get discoveringSignInMethods;
  bool get signInMethodsFailed;
  Duration get phoneCodeCooldown;
  Future<void> prepareSignInMethods();
  Future<void> signInWithProvider(OpenMuseSignInMethod method);
  Future<void> requestPhoneCode(String phone);
  Future<void> verifyPhoneCode(String phone, String code);
  void cancelAlternativeSignIn();
}
