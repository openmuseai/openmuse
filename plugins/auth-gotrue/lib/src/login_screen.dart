import 'dart:async';
import 'dart:convert';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:url_launcher/url_launcher.dart';

import 'auth_localizations.dart';
import 'auth_controller.dart';
import 'login_theme.dart';
part 'alternative_login.dart';
part 'mobile_login.dart';

/// Signed store builds start from bundled data until the user opts in.
const _channel = String.fromEnvironment('OPENMUSE_DISTRIBUTION_CHANNEL');
const deferMobileDiscovery = _channel == 'android-cn' || _channel == 'ios-store';

enum OpenMuseLoginPage {
  welcome,
  phone,
  email,
  password,
  passcode,
  signUp,
  signUpCode,
  recoveryCode,
  resetPassword,
}

final class OpenMuseLoginScreen extends StatefulWidget {
  const OpenMuseLoginScreen({
    super.key,
    required this.authentication,
    this.mobileLayout = false,
    bool? deferMethodDiscovery,
    this.cloudLabel,
    this.onSettings,
    this.onAnonymous,
    this.termsUri,
    this.privacyUri,
    this.onOpenLegalUri,
  }) : deferMethodDiscovery =
           deferMethodDiscovery ?? (mobileLayout && deferMobileDiscovery);

  final OpenMuseAuthenticationController authentication;
  final bool mobileLayout;

  /// Show locally configured choices before requesting provider availability.
  final bool deferMethodDiscovery;
  final String? cloudLabel;
  final VoidCallback? onSettings;
  final VoidCallback? onAnonymous;
  final Uri? termsUri;
  final Uri? privacyUri;
  final void Function(Uri uri)? onOpenLegalUri;

  @override
  State<OpenMuseLoginScreen> createState() => _OpenMuseLoginScreenState();
}

final class _OpenMuseLoginScreenState extends State<OpenMuseLoginScreen> {
  final _emailController = TextEditingController();
  OpenMuseLoginPage _page = OpenMuseLoginPage.welcome;

  /// Kept as a flag rather than a message so the error follows the active
  /// locale instead of freezing the language it was raised in.
  OpenMuseLoginPage _signUpEntry = OpenMuseLoginPage.email;
  bool _emailInvalid = false;
  bool _accepted = false;
  bool _changingCountry = false;
  void _updateMobile(VoidCallback change) => setState(change);
  bool _agreementError = false;
  String? _consentBinding;
  OpenMuseAuthenticationController? _discoveryOwner;
  String? _discoveryBinding;
  bool _cancelMethodsForBinding = false;
  bool _methodsFailureNotified = false;
  int _methodsNoticeRevision = 0;

  @override
  void initState() {
    super.initState();
    widget.authentication.addListener(_onMethodsChanged);
  }

  void _onMethodsChanged() {
    final alternative = _alternative;
    if (alternative?.signInMethodsFailed != true) {
      _methodsFailureNotified = false;
      _methodsNoticeRevision++;
      return;
    }
    if (_methodsFailureNotified) return;
    _methodsFailureNotified = true;
    final noticeRevision = ++_methodsNoticeRevision;
    final owner = widget.authentication;
    final kind = alternative is OpenMuseSignInMethodsDiagnostics
        ? (alternative as OpenMuseSignInMethodsDiagnostics).signInMethodsFailure
        : null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(owner, widget.authentication) ||
          noticeRevision != _methodsNoticeRevision ||
          _alternative?.signInMethodsFailed != true)
        return;
      final strings = stringsOf(context);
      final message = strings.format(switch (kind) {
        OpenMuseSignInMethodsFailure.network => 'auth.connectionNetworkError',
        OpenMuseSignInMethodsFailure.service => 'auth.connectionServiceError',
        _ => 'auth.connectionOtherError',
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          key: const ValueKey('auth.connection-toast'),
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
        ),
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final config = RuntimeConfigScope.maybeOf(context);
    // Bind every installed legal translation together, so UI language alone
    // cannot invalidate (or grant) consent for the same country and terms.
    final binding = config == null
        ? '${widget.termsUri}|${widget.privacyUri}'
        : '${config.identity}|${RegionSelection.legalRevision}|${jsonEncode(config.json['links'])}';
    _resetConsentIfChanged(binding);
    _ensureMethodsLoaded(binding);
  }

  @override
  void didUpdateWidget(OpenMuseLoginScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.authentication, oldWidget.authentication)) {
      oldWidget.authentication.removeListener(_onMethodsChanged);
      widget.authentication.addListener(_onMethodsChanged);
      _methodsFailureNotified = false;
      final oldAuth = oldWidget.authentication;
      if (oldAuth is OpenMuseAlternativeAuthenticationController) {
        (oldAuth as OpenMuseAlternativeAuthenticationController)
            .cancelAlternativeSignIn();
      }
      _accepted = false;
      _page = OpenMuseLoginPage.welcome;
    }
    if (RuntimeConfigScope.maybeOf(context) == null) {
      _resetConsentIfChanged('${widget.termsUri}|${widget.privacyUri}');
    }
    _ensureMethodsLoaded(_consentBinding!);
  }

  void _ensureMethodsLoaded(String binding) {
    final owner = widget.authentication;
    if (identical(_discoveryOwner, owner) && _discoveryBinding == binding)
      return;
    _discoveryOwner = owner;
    _discoveryBinding = binding;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          identical(widget.authentication, owner) &&
          _consentBinding == binding) {
        if (_cancelMethodsForBinding) {
          _alternative?.cancelAlternativeSignIn();
          _cancelMethodsForBinding = false;
        }
        if (!widget.deferMethodDiscovery) {
          unawaited(
            _alternative?.prepareSignInMethods() ?? Future<void>.value(),
          );
        }
      }
    });
  }

  void _resetConsentIfChanged(String binding) {
    if (_consentBinding != null && _consentBinding != binding) {
      _accepted = false;
      _agreementError = false;
      _page = OpenMuseLoginPage.welcome;
      _cancelMethodsForBinding = true;
      final auth = widget.authentication;
      if (auth is OpenMuseAccountAuthenticationController) {
        (auth as OpenMuseAccountAuthenticationController).cancelPendingFlow();
      }
    }
    _consentBinding = binding;
  }

  OpenMuseAlternativeAuthenticationController? get _alternative {
    final auth = widget.authentication;
    return auth is OpenMuseAlternativeAuthenticationController
        ? auth as OpenMuseAlternativeAuthenticationController
        : null;
  }

  void _accept(bool value) {
    setState(() {
      _accepted = value;
      _agreementError = false;
    });
    if (!value) {
      _alternative?.cancelAlternativeSignIn();
    }
    // Deferred discovery starts only on opt-in, never on withdrawal.
    final shouldDiscover = widget.deferMethodDiscovery ? value : !value;
    if (shouldDiscover) {
      unawaited(_alternative?.prepareSignInMethods() ?? Future<void>.value());
    }
  }

  void _backToWelcome() {
    _alternative?.cancelAlternativeSignIn();
    setState(() => _page = OpenMuseLoginPage.welcome);
    if (_accepted)
      unawaited(_alternative?.prepareSignInMethods() ?? Future<void>.value());
  }

  bool _requireConsent() {
    if (_accepted) return true;
    setState(() => _agreementError = true);
    return false;
  }

  @override
  void dispose() {
    widget.authentication.removeListener(_onMethodsChanged);
    // Authentication can outlive this screen; invalidate only unfinished work.
    if (!widget.authentication.snapshot.isAuthenticated) {
      final alternative = _alternative;
      scheduleMicrotask(() => alternative?.cancelAlternativeSignIn());
    }
    _emailController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.authentication,
    builder: (context, _) => Theme(
      data: widget.mobileLayout
          ? _mobileTheme(context)
          : OpenMuseLoginTheme.data(
              brightness: Theme.of(context).brightness,
              base: Theme.of(context),
            ),
      child: Builder(
        builder: (context) {
          final l10n = openMuseAuthLocalizations(context);
          if (widget.mobileLayout) {
            final page = _mobilePage(context);
            if (page != null) return page;
          }
          return switch (_page) {
            OpenMuseLoginPage.welcome => _WelcomePage(
              accepted: _accepted,
              onAccepted: _accept,
              alternative: _alternative,
              authentication: widget.authentication,
              failure: _failure(context),
              onPhone: () {
                if (_requireConsent())
                  setState(() => _page = OpenMuseLoginPage.phone);
              },
              onProvider: (method) {
                if (_requireConsent())
                  unawaited(_alternative!.signInWithProvider(method));
              },
              onCancel: () {
                _alternative?.cancelAlternativeSignIn();
                if (_accepted)
                  unawaited(
                    _alternative?.prepareSignInMethods() ??
                        Future<void>.value(),
                  );
              },
              onEmail: () {
                if (_requireConsent())
                  setState(() => _page = OpenMuseLoginPage.email);
              },
              onSignUp:
                  widget.authentication
                      is OpenMuseAccountAuthenticationController
                  ? () => _openSignUp(OpenMuseLoginPage.welcome)
                  : null,
              agreementError: _agreementError,
              onAnonymous: widget.onAnonymous,
              onSettings: widget.onSettings,
              termsUri: widget.termsUri,
              privacyUri: widget.privacyUri,
              onOpenLegalUri: widget.onOpenLegalUri,
            ),
            OpenMuseLoginPage.phone => _PhoneLoginPage(
              authentication: widget.authentication,
              alternative: _alternative!,
              requireConsent: _requireConsent,
              onBack: _backToWelcome,
            ),
            OpenMuseLoginPage.email => _EmailPage(
              onBack: () => setState(() => _page = OpenMuseLoginPage.welcome),
              controller: _emailController,
              accepted: _accepted,
              agreementError: _agreementError,
              onAccepted: _accept,
              errorText: _emailInvalid ? l10n.invalidEmail : null,
              cloudLabel: widget.cloudLabel,
              onSettings: widget.onSettings,
              onAnonymous: widget.onAnonymous,
              termsUri: widget.termsUri,
              privacyUri: widget.privacyUri,
              onOpenLegalUri: widget.onOpenLegalUri,
              onContinueWithEmail:
                  widget.authentication
                      is OpenMuseEmailCodeAuthenticationController
                  ? _continueWithEmail
                  : null,
              onContinueWithPassword: _continueWithPassword,
              onSignUp:
                  widget.authentication
                      is OpenMuseAccountAuthenticationController
                  ? () => _openSignUp(OpenMuseLoginPage.email)
                  : null,
              failure: _page == OpenMuseLoginPage.email
                  ? _failure(context)
                  : null,
            ),
            OpenMuseLoginPage.password => _PasswordPage(
              authentication: widget.authentication,
              email: _emailController.text.trim(),
              onBack: _backToEmail,
              onForgotPassword:
                  widget.authentication
                      is OpenMuseAccountAuthenticationController
                  ? _requestRecovery
                  : null,
            ),
            OpenMuseLoginPage.passcode => _PasscodePage(
              listenable: widget.authentication,
              email: _emailController.text.trim(),
              onBack: _backToEmail,
              onVerify: (code) =>
                  (widget.authentication
                          as OpenMuseEmailCodeAuthenticationController)
                      .signInWithCode(_emailController.text.trim(), code),
              onResend: () =>
                  (widget.authentication
                          as OpenMuseEmailCodeAuthenticationController)
                      .requestSignInCode(_emailController.text.trim()),
            ),
            OpenMuseLoginPage.signUp => _SignUpPage(
              authentication:
                  widget.authentication
                      as OpenMuseAccountAuthenticationController,
              listenable: widget.authentication,
              emailController: _emailController,
              onBack: _backFromSignUp,
              onCodeSent: () =>
                  setState(() => _page = OpenMuseLoginPage.signUpCode),
            ),
            OpenMuseLoginPage.signUpCode => _PasscodePage(
              listenable: widget.authentication,
              email: _emailController.text.trim(),
              onBack: _backFromSignUp,
              onVerify: (code) =>
                  (widget.authentication
                          as OpenMuseAccountAuthenticationController)
                      .verifySignUpCode(_emailController.text.trim(), code),
              onResend: () =>
                  (widget.authentication
                          as OpenMuseAccountAuthenticationController)
                      .resendSignUpCode(_emailController.text.trim()),
              description: l10n.signUpCodeSent(_emailController.text.trim()),
            ),
            OpenMuseLoginPage.recoveryCode => _PasscodePage(
              listenable: widget.authentication,
              email: _emailController.text.trim(),
              onBack: _backToEmail,
              onVerify: _verifyRecovery,
              onResend: () =>
                  (widget.authentication
                          as OpenMuseAccountAuthenticationController)
                      .requestPasswordRecovery(_emailController.text.trim()),
              description: l10n.recoveryCodeSent(_emailController.text.trim()),
            ),
            OpenMuseLoginPage.resetPassword => _ResetPasswordPage(
              authentication:
                  widget.authentication
                      as OpenMuseAccountAuthenticationController,
              listenable: widget.authentication,
              onBack: _backToEmail,
            ),
          };
        },
      ),
    ),
  );

  String? _failure(BuildContext context) {
    final snapshot = widget.authentication.snapshot;
    if (snapshot.phase != OpenMuseAuthenticationPhase.failure) return null;
    return openMuseAuthFailureMessage(
      context,
      code: snapshot.failureCode,
      fallback: snapshot.failureMessage,
    );
  }

  void _openSignUp(OpenMuseLoginPage entry) {
    if (!_requireConsent()) return;
    setState(() {
      _signUpEntry = entry;
      _page = OpenMuseLoginPage.signUp;
    });
  }

  void _backFromSignUp() {
    (widget.authentication as OpenMuseAccountAuthenticationController)
        .cancelPendingFlow();
    setState(() => _page = _signUpEntry);
  }

  void _backToEmail() {
    if (widget.authentication is OpenMuseAccountAuthenticationController) {
      (widget.authentication as OpenMuseAccountAuthenticationController)
          .cancelPendingFlow();
    }
    setState(() => _page = OpenMuseLoginPage.email);
  }

  Future<void> _requestRecovery() async {
    final account =
        widget.authentication as OpenMuseAccountAuthenticationController;
    await account.requestPasswordRecovery(_emailController.text.trim());
    if (mounted &&
        widget.authentication.snapshot.phase ==
            OpenMuseAuthenticationPhase.awaitingPasscode) {
      setState(() => _page = OpenMuseLoginPage.recoveryCode);
    }
  }

  Future<void> _verifyRecovery(String code) async {
    final account =
        widget.authentication as OpenMuseAccountAuthenticationController;
    await account.verifyRecoveryCode(_emailController.text.trim(), code);
    if (mounted &&
        widget.authentication.snapshot.phase ==
            OpenMuseAuthenticationPhase.awaitingPasswordReset) {
      setState(() => _page = OpenMuseLoginPage.resetPassword);
    }
  }

  void _continueWithPassword() {
    if (!_requireConsent()) return;
    final email = _emailController.text.trim();
    if (!_looksLikeEmail(email)) {
      setState(() => _emailInvalid = true);
      return;
    }
    setState(() {
      _emailInvalid = false;
      _page = OpenMuseLoginPage.password;
    });
  }

  Future<void> _continueWithEmail() async {
    if (!_requireConsent()) return;
    final binding = _consentBinding;
    final email = _validatedEmail();
    if (email == null) return;
    final authentication =
        widget.authentication as OpenMuseEmailCodeAuthenticationController;
    await authentication.requestSignInCode(email);
    if (mounted &&
        _accepted &&
        binding == _consentBinding &&
        widget.authentication.snapshot.phase ==
            OpenMuseAuthenticationPhase.awaitingPasscode) {
      setState(() => _page = OpenMuseLoginPage.passcode);
    }
  }

  String? _validatedEmail() {
    final email = _emailController.text.trim();
    if (!_looksLikeEmail(email)) {
      setState(() => _emailInvalid = true);
      return null;
    }
    setState(() => _emailInvalid = false);
    return email;
  }
}

final class _EmailPage extends StatelessWidget {
  const _EmailPage({
    required this.controller,
    required this.onBack,
    required this.errorText,
    required this.onContinueWithPassword,
    required this.accepted,
    required this.agreementError,
    required this.onAccepted,
    this.onSignUp,
    this.failure,
    this.onContinueWithEmail,
    this.cloudLabel,
    this.onSettings,
    this.onAnonymous,
    this.termsUri,
    this.privacyUri,
    this.onOpenLegalUri,
  });

  final TextEditingController controller;
  final VoidCallback onBack;
  final String? errorText;
  final VoidCallback onContinueWithPassword;
  final bool accepted;
  final bool agreementError;
  final ValueChanged<bool> onAccepted;
  final VoidCallback? onSignUp;
  final String? failure;
  final VoidCallback? onContinueWithEmail;
  final String? cloudLabel;
  final VoidCallback? onSettings;
  final VoidCallback? onAnonymous;
  final Uri? termsUri;
  final Uri? privacyUri;
  final void Function(Uri uri)? onOpenLegalUri;

  @override
  Widget build(BuildContext context) {
    final l10n = openMuseAuthLocalizations(context);
    return _ResponsiveLoginScaffold(
      bottom: _loginFooter(
        context,
        l10n: l10n,
        onSettings: onSettings,
        onAnonymous: null,
      ),
      child: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                key: const ValueKey('auth.back-welcome'),
                tooltip: l10n.backToLogin,
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back),
              ),
            ),
            _LogoTitle(title: l10n.welcomeTitle),

            const SizedBox(height: OpenMuseLoginSpacing.xxl),
            _FocusHint(
              builder: (node, focused) => TextField(
                key: const ValueKey('auth.email'),
                controller: controller,
                focusNode: node,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.email],
                decoration: InputDecoration(
                  hintText: focused ? null : l10n.emailHint,
                  errorText: errorText,
                ),
                onSubmitted: (_) => onContinueWithPassword(),
              ),
            ),
            if (onContinueWithEmail != null) ...[
              const SizedBox(height: OpenMuseLoginSpacing.l),
              _PrimaryButton(
                key: const ValueKey('auth.continue-email'),
                label: l10n.continueWithEmail,
                onPressed: onContinueWithEmail,
              ),
            ],
            const SizedBox(height: OpenMuseLoginSpacing.l),
            _OutlinedButton(
              key: const ValueKey('auth.continue-password'),
              label: l10n.continueWithPassword,
              onPressed: onContinueWithPassword,
            ),
            if (onSignUp != null) ...[
              const SizedBox(height: OpenMuseLoginSpacing.m),
              TextButton(
                key: const ValueKey('auth.sign-up'),
                onPressed: onSignUp,
                child: Text(l10n.createAccount),
              ),
            ],
            if (failure != null) ...[
              const SizedBox(height: OpenMuseLoginSpacing.m),
              Text(failure!, style: const TextStyle(color: Colors.red)),
            ],
            const SizedBox(height: OpenMuseLoginSpacing.xxl),
            _Agreement(
              accepted: accepted,
              onAccepted: onAccepted,
              termsUri: termsUri,
              privacyUri: privacyUri,
              onOpen: onOpenLegalUri,
            ),
            if (agreementError)
              Semantics(
                liveRegion: true,
                child: Text(
                  stringsOf(context).authAgreementRequired(),
                  key: const ValueKey('auth.agreement-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

final class _PasscodePage extends StatefulWidget {
  const _PasscodePage({
    required this.listenable,
    required this.email,
    required this.onBack,
    required this.onResend,
    required this.onVerify,
    this.description,
  });

  final OpenMuseAuthenticationController listenable;
  final String email;
  final VoidCallback onBack;
  final Future<void> Function() onResend;
  final Future<void> Function(String) onVerify;
  final String? description;

  @override
  State<_PasscodePage> createState() => _PasscodePageState();
}

final class _PasscodePageState extends State<_PasscodePage> {
  final _codeController = TextEditingController();
  Timer? _resendTimer;
  int _resendSeconds = 30;

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_changed);
    _startResendTimer();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_changed);
    _resendTimer?.cancel();
    _codeController.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = openMuseAuthLocalizations(context);
    final snapshot = widget.listenable.snapshot;
    final busy =
        snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
        snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping;
    final error = snapshot.phase == OpenMuseAuthenticationPhase.failure
        ? openMuseAuthFailureMessage(
            context,
            code: snapshot.failureCode,
            fallback: snapshot.failureMessage,
          )
        : null;
    return _ResponsiveLoginScaffold(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _LogoTitle(title: l10n.checkYourEmailTitle),
          const SizedBox(height: OpenMuseLoginSpacing.l),
          Text(
            widget.description ?? l10n.signInCodeSent(widget.email),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: OpenMuseLoginSpacing.xxl),
          _FocusHint(
            builder: (node, focused) => TextField(
              key: const ValueKey('auth.passcode'),
              controller: _codeController,
              focusNode: node,
              enabled: !busy,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                hintText: focused ? null : l10n.passcodeHint,
                errorText: error,
              ),
              onSubmitted: busy ? null : (_) => _submit(),
            ),
          ),
          const SizedBox(height: OpenMuseLoginSpacing.xxl),
          _PrimaryButton(
            key: const ValueKey('auth.submit-passcode'),
            label: busy ? l10n.verifying : l10n.continueAction,
            onPressed: busy ? null : _submit,
            busy: busy,
          ),
          const SizedBox(height: OpenMuseLoginSpacing.m),
          TextButton(
            key: const ValueKey('auth.resend-code'),
            onPressed: busy || _resendSeconds > 0 ? null : _resend,
            child: Text(
              _resendSeconds > 0
                  ? l10n.resendCodeCountdown(_resendSeconds)
                  : l10n.resendCode,
            ),
          ),
          const SizedBox(height: OpenMuseLoginSpacing.l),
          TextButton(
            key: const ValueKey('auth.back'),
            onPressed: busy ? null : widget.onBack,
            child: Text(l10n.backToLogin),
          ),
        ],
      ),
    );
  }

  void _submit() {
    final code = _codeController.text.trim();
    if (code.isEmpty) return;
    unawaited(widget.onVerify(code));
  }

  void _startResendTimer() {
    _resendTimer?.cancel();
    _resendSeconds = 30;
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _resendSeconds--);
      if (_resendSeconds <= 0) timer.cancel();
    });
  }

  Future<void> _resend() async {
    await widget.onResend();
    if (mounted &&
        widget.listenable.snapshot.phase ==
            OpenMuseAuthenticationPhase.awaitingPasscode) {
      setState(_startResendTimer);
    }
  }
}

final class _PasswordPage extends StatefulWidget {
  const _PasswordPage({
    required this.authentication,
    required this.email,
    required this.onBack,
    this.onForgotPassword,
  });

  final OpenMuseAuthenticationController authentication;
  final String email;
  final VoidCallback onBack;
  final Future<void> Function()? onForgotPassword;

  @override
  State<_PasswordPage> createState() => _PasswordPageState();
}

final class _PasswordPageState extends State<_PasswordPage> {
  final _passwordController = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    widget.authentication.addListener(_onAuthenticationChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _passwordFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    widget.authentication.removeListener(_onAuthenticationChanged);
    _passwordController.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _onAuthenticationChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = openMuseAuthLocalizations(context);
    final snapshot = widget.authentication.snapshot;
    final submitting =
        snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
        snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping;
    final error = snapshot.phase == OpenMuseAuthenticationPhase.failure
        ? openMuseAuthFailureMessage(
            context,
            code: snapshot.failureCode,
            fallback: snapshot.failureMessage,
          )
        : null;
    return _ResponsiveLoginScaffold(
      child: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _LogoTitle(title: l10n.enterPasswordTitle),
            const SizedBox(height: OpenMuseLoginSpacing.xxl),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: l10n.loginAsLabel),
                  TextSpan(
                    text: ' ${widget.email}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            const SizedBox(height: OpenMuseLoginSpacing.xxl),
            _FocusHint(
              focusNode: _passwordFocus,
              builder: (node, focused) => TextField(
                key: const ValueKey('auth.password'),
                controller: _passwordController,
                focusNode: node,
                enabled: !submitting,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  hintText: focused ? null : l10n.passwordHint,
                  errorText: error,
                  suffixIcon: IconButton(
                    key: const ValueKey('auth.password-visibility'),
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 20,
                    ),
                  ),
                ),
                onSubmitted: submitting ? null : (_) => _submit(),
              ),
            ),
            const SizedBox(height: OpenMuseLoginSpacing.m),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: submitting ? null : widget.onForgotPassword,
                style: const ButtonStyle(
                  padding: WidgetStatePropertyAll(EdgeInsets.zero),
                ),
                child: Text(l10n.forgotPassword),
              ),
            ),
            const SizedBox(height: OpenMuseLoginSpacing.xxl),
            _PrimaryButton(
              key: const ValueKey('auth.submit-password'),
              label: submitting ? l10n.verifying : l10n.continueAction,
              onPressed: submitting ? null : _submit,
              busy: submitting,
            ),
            const SizedBox(height: OpenMuseLoginSpacing.xxl),
            TextButton(
              key: const ValueKey('auth.back'),
              onPressed: submitting ? null : widget.onBack,
              child: Text(l10n.backToLogin),
            ),
          ],
        ),
      ),
    );
  }

  void _submit() {
    if (_passwordController.text.isEmpty) return;
    TextInput.finishAutofillContext();
    widget.authentication.signInWithPassword(
      widget.email,
      _passwordController.text,
    );
  }
}

final class _SignUpPage extends StatelessWidget {
  const _SignUpPage({
    required this.authentication,
    required this.listenable,
    required this.emailController,
    required this.onBack,
    required this.onCodeSent,
  });

  final OpenMuseAccountAuthenticationController authentication;
  final OpenMuseAuthenticationController listenable;
  final TextEditingController emailController;
  final VoidCallback onBack;
  final VoidCallback onCodeSent;

  @override
  Widget build(BuildContext context) => _PasswordFormPage(
    title: openMuseAuthLocalizations(context).createAccountTitle,
    emailController: emailController,
    listenable: listenable,
    onBack: onBack,
    onSubmit: (password) async {
      await authentication.signUp(emailController.text.trim(), password);
      if (listenable.snapshot.phase ==
          OpenMuseAuthenticationPhase.awaitingPasscode) {
        onCodeSent();
      }
    },
  );
}

final class _ResetPasswordPage extends StatelessWidget {
  const _ResetPasswordPage({
    required this.authentication,
    required this.listenable,
    required this.onBack,
  });

  final OpenMuseAccountAuthenticationController authentication;
  final OpenMuseAuthenticationController listenable;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => _PasswordFormPage(
    title: openMuseAuthLocalizations(context).resetPasswordTitle,
    listenable: listenable,
    onBack: onBack,
    onSubmit: authentication.resetPassword,
  );
}

final class _PasswordFormPage extends StatefulWidget {
  const _PasswordFormPage({
    required this.title,
    required this.listenable,
    required this.onBack,
    required this.onSubmit,
    this.emailController,
  });

  final String title;
  final TextEditingController? emailController;
  final OpenMuseAuthenticationController listenable;
  final VoidCallback onBack;
  final Future<void> Function(String) onSubmit;

  @override
  State<_PasswordFormPage> createState() => _PasswordFormPageState();
}

final class _PasswordFormPageState extends State<_PasswordFormPage> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  String? _validation;
  bool _emailInvalid = false;
  bool _obscure = true;

  @override
  void dispose() {
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = openMuseAuthLocalizations(context);
    final snapshot = widget.listenable.snapshot;
    final busy =
        snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
        snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping;
    final failure = snapshot.phase == OpenMuseAuthenticationPhase.failure
        ? openMuseAuthFailureMessage(
            context,
            code: snapshot.failureCode,
            fallback: snapshot.failureMessage,
          )
        : null;
    return _ResponsiveLoginScaffold(
      child: AutofillGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _LogoTitle(title: widget.title),
            if (widget.emailController != null) ...[
              const SizedBox(height: OpenMuseLoginSpacing.xxl),
              _FocusHint(
                builder: (node, focused) => TextField(
                  key: const ValueKey('auth.signup-email'),
                  controller: widget.emailController,
                  focusNode: node,
                  enabled: !busy,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  decoration: InputDecoration(
                    hintText: focused ? null : l10n.emailHint,
                    errorText: _emailInvalid ? l10n.invalidEmail : null,
                  ),
                ),
              ),
            ],
            const SizedBox(height: OpenMuseLoginSpacing.l),
            _FocusHint(
              builder: (node, focused) => TextField(
                key: const ValueKey('auth.new-password'),
                controller: _password,
                focusNode: node,
                enabled: !busy,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.newPassword],
                decoration: InputDecoration(
                  hintText: focused ? null : l10n.newPassword,
                  suffixIcon: IconButton(
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: OpenMuseLoginSpacing.l),
            _FocusHint(
              builder: (node, focused) => TextField(
                key: const ValueKey('auth.confirm-password'),
                controller: _confirmation,
                focusNode: node,
                enabled: !busy,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.newPassword],
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  hintText: focused ? null : l10n.confirmPassword,
                  errorText: _validation ?? failure,
                ),
                onSubmitted: busy ? null : (_) => _submit(),
              ),
            ),
            const SizedBox(height: OpenMuseLoginSpacing.xxl),
            _PrimaryButton(
              key: const ValueKey('auth.submit-new-password'),
              label: busy
                  ? l10n.verifying
                  : widget.emailController == null
                  ? l10n.setNewPassword
                  : l10n.createAccount,
              onPressed: busy ? null : _submit,
              busy: busy,
            ),
            const SizedBox(height: OpenMuseLoginSpacing.l),
            TextButton(
              key: const ValueKey('auth.back'),
              onPressed: busy ? null : widget.onBack,
              child: Text(l10n.backToLogin),
            ),
          ],
        ),
      ),
    );
  }

  void _submit() {
    final l10n = openMuseAuthLocalizations(context);
    if (widget.emailController != null &&
        !_looksLikeEmail(widget.emailController!.text.trim())) {
      setState(() => _emailInvalid = true);
      return;
    }
    _emailInvalid = false;
    if (_password.text.length < 8) {
      setState(() => _validation = l10n.passwordTooShort);
      return;
    }
    if (_password.text != _confirmation.text) {
      setState(() => _validation = l10n.passwordMismatch);
      return;
    }
    setState(() => _validation = null);
    TextInput.finishAutofillContext();
    unawaited(widget.onSubmit(_password.text));
  }
}

final class _ResponsiveLoginScaffold extends StatelessWidget {
  const _ResponsiveLoginScaffold({required this.child, this.bottom});

  final Widget child;
  final Widget? bottom;

  @override
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: true,
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final mobile = constraints.maxWidth < 600;
          final horizontal = mobile ? 24.0 : 32.0;
          return SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.symmetric(horizontal: horizontal, vertical: 38),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (constraints.maxHeight - 76).clamp(
                  0,
                  double.infinity,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 384),
                      child: child,
                    ),
                  ),
                  if (bottom != null) ...[const SizedBox(height: 24), bottom!],
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

final class _LogoTitle extends StatelessWidget {
  const _LogoTitle({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _OpenMuseLoginMark(),
        const SizedBox(height: OpenMuseLoginSpacing.xxl),
        Text(title, style: Theme.of(context).textTheme.headlineSmall),
      ],
    );
  }
}

final class _OpenMuseLoginMark extends StatelessWidget {
  const _OpenMuseLoginMark();

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey('auth.brand'),
    padding: const EdgeInsets.only(bottom: 20),
    child: Image.asset(
      'packages/openmuse_i18n/assets/brand/openmuse-mark.png',
      width: 112,
      height: 112,
      semanticLabel: 'OpenMuse',
    ),
  );
}

final class _LanguageSwitch extends StatelessWidget {
  const _LanguageSwitch({
    required this.selected,
    required this.onSelect,
    required this.options,
  });

  final List<LocaleOption> options;

  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 4,
    runSpacing: 4,
    children: [
      for (final option in options) ...[
        if (option != options.first) const Text(' / '),
        _chip(
          context,
          label: option.label,
          language: option.tag,
          uiKey: option.uiKey,
        ),
      ],
    ],
  );

  Widget _chip(
    BuildContext context, {
    required String label,
    required String language,
    required String uiKey,
  }) {
    final active = selected == language;
    return TextButton(
      key: ValueKey('auth.locale-$uiKey'),
      onPressed: active ? null : () => onSelect(language),
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        disabledForegroundColor: Theme.of(context).colorScheme.onSurface,
        padding: const EdgeInsets.symmetric(horizontal: 2),
        minimumSize: const Size(48, 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          height: 1.1,
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }
}

final class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: 54,
    child: FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: busy
          ? SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Theme.of(context).colorScheme.onPrimary,
              ),
            )
          : Text(label),
    ),
  );
}

final class _OutlinedButton extends StatelessWidget {
  const _OutlinedButton({
    super.key,
    required this.label,
    required this.onPressed,
  });
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: 54,
    child: OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: Text(label),
    ),
  );
}

final class _Agreement extends StatelessWidget {
  const _Agreement({
    required this.accepted,
    required this.onAccepted,
    this.termsUri,
    this.privacyUri,
    this.onOpen,
    this.mobile = false,
  });
  final bool accepted;
  final bool mobile;
  final ValueChanged<bool> onAccepted;
  final Uri? termsUri;
  final Uri? privacyUri;
  final void Function(Uri uri)? onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = openMuseAuthLocalizations(context);
    final style = Theme.of(context).textTheme.bodySmall;
    return Row(
      mainAxisAlignment: mobile
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
      crossAxisAlignment: mobile
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: mobile ? 26 : null,
          child: Checkbox(
            key: const ValueKey('auth.agreement'),
            value: accepted,
            onChanged: (value) => onAccepted(value ?? false),
          ),
        ),
        Flexible(
          fit: mobile ? FlexFit.loose : FlexFit.tight,
          child: Padding(
            padding: EdgeInsets.only(top: mobile ? 0 : 12),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: mobile
                        ? stringsOf(context).authMobileAgree()
                        : l10n.agreementPrefix,
                  ),
                  WidgetSpan(
                    alignment: PlaceholderAlignment.baseline,
                    baseline: TextBaseline.alphabetic,
                    child: _LegalLink(
                      label: mobile
                          ? stringsOf(context).authMobileTerms()
                          : l10n.termsOfService,
                      uri: termsUri,
                      linkKey: const ValueKey('auth.terms'),
                      style: style,
                      onOpen: onOpen,
                    ),
                  ),
                  TextSpan(text: l10n.agreementConjunction),
                  WidgetSpan(
                    alignment: PlaceholderAlignment.baseline,
                    baseline: TextBaseline.alphabetic,
                    child: _LegalLink(
                      label: l10n.privacyPolicy,
                      uri: privacyUri,
                      linkKey: const ValueKey('auth.privacy'),
                      style: style,
                      onOpen: onOpen,
                    ),
                  ),
                  TextSpan(text: l10n.agreementSuffix),
                ],
                style: style,
              ),
              textAlign: mobile ? TextAlign.center : TextAlign.start,
              textWidthBasis: mobile ? TextWidthBasis.longestLine : null,
            ),
          ),
        ),
      ],
    );
  }
}

final class _LegalLink extends StatelessWidget {
  const _LegalLink({
    required this.label,
    required this.uri,
    required this.linkKey,
    required this.style,
    required this.onOpen,
  });

  final String label;
  final Uri? uri;
  final Key linkKey;
  final TextStyle? style;
  final void Function(Uri uri)? onOpen;

  @override
  Widget build(BuildContext context) {
    final linked = uri != null;
    final color = Theme.of(context).brightness == Brightness.dark
        ? OpenMuseLoginColors.linkDark
        : OpenMuseLoginColors.linkLight;
    return Semantics(
      link: linked,
      child: TextButton(
        key: linkKey,
        onPressed: linked ? () => _open(uri!) : null,
        style: TextButton.styleFrom(
          foregroundColor: color,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text(
          label,
          style: style?.copyWith(
            color: linked
                ? color
                : Theme.of(context).colorScheme.onSurfaceVariant,
            decoration: linked ? TextDecoration.underline : null,
            decorationColor: color,
          ),
        ),
      ),
    );
  }

  void _open(Uri uri) {
    final opener = onOpen;
    if (opener != null) {
      opener(uri);
      return;
    }
    unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
  }
}

Widget _loginFooter(
  BuildContext context, {
  required OpenMuseAuthLocalizations l10n,
  required VoidCallback? onSettings,
  required VoidCallback? onAnonymous,
}) {
  final controller = OpenMuseUiLocaleScope.maybeOf(context);
  final language = _LanguageSwitch(
    options: controller?.options ?? OpenMuseCatalog.builtIn.locales,
    selected:
        controller?.tag ??
        OpenMuseCatalog.builtIn.resolve([
          Localizations.localeOf(context).toLanguageTag(),
        ]),
    onSelect: (value) => controller?.selectTag(value),
  );
  final settings = onSettings == null
      ? null
      : TextButton.icon(
          key: const ValueKey('auth.settings'),
          onPressed: onSettings,
          icon: const Icon(Icons.settings_outlined, size: 20),
          label: Text(l10n.settings),
        );
  final anonymous = onAnonymous == null
      ? null
      : TextButton.icon(
          key: const ValueKey('auth.anonymous'),
          onPressed: onAnonymous,
          icon: const Icon(Icons.person_outline, size: 20),
          label: Text(l10n.anonymousMode),
        );
  return Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    runSpacing: 8,
    children: [
      ?settings,
      if (settings != null && anonymous != null) const SizedBox(width: 12),
      ?anonymous,
      if (settings != null || anonymous != null) const SizedBox(width: 8),
      language,
    ],
  );
}

bool _looksLikeEmail(String value) {
  final at = value.indexOf('@');
  final dot = value.lastIndexOf('.');
  return at > 0 && dot > at + 1 && dot < value.length - 1;
}

/// Hides [hint] text while the field is focused so the caret is not covered.
final class _FocusHint extends StatefulWidget {
  const _FocusHint({this.focusNode, required this.builder});

  final FocusNode? focusNode;
  final Widget Function(FocusNode node, bool focused) builder;

  @override
  State<_FocusHint> createState() => _FocusHintState();
}

final class _FocusHintState extends State<_FocusHint> {
  FocusNode? _owned;
  late bool _focused;

  FocusNode get _node => widget.focusNode ?? _owned!;

  @override
  void initState() {
    super.initState();
    if (widget.focusNode == null) _owned = FocusNode();
    _focused = _node.hasFocus;
    _node.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(covariant _FocusHint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode == widget.focusNode) return;
    (oldWidget.focusNode ?? _owned)?.removeListener(_onFocus);
    if (widget.focusNode == null) {
      _owned ??= FocusNode();
    } else {
      _owned?.dispose();
      _owned = null;
    }
    _focused = _node.hasFocus;
    _node.addListener(_onFocus);
  }

  void _onFocus() {
    final focused = _node.hasFocus;
    if (focused == _focused || !mounted) return;
    setState(() => _focused = focused);
  }

  @override
  void dispose() {
    _node.removeListener(_onFocus);
    _owned?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_node, _focused);
}

final class _WelcomePage extends StatelessWidget {
  const _WelcomePage({
    required this.accepted,
    required this.onAccepted,
    required this.onEmail,
    required this.agreementError,
    this.onSignUp,
    required this.authentication,
    required this.onProvider,
    required this.onPhone,
    required this.onCancel,
    this.alternative,
    this.failure,
    this.onAnonymous,
    this.onSettings,
    this.termsUri,
    this.privacyUri,
    this.onOpenLegalUri,
  });
  final OpenMuseAuthenticationController authentication;
  final OpenMuseAlternativeAuthenticationController? alternative;
  final ValueChanged<OpenMuseSignInMethod> onProvider;
  final VoidCallback onPhone, onCancel;
  final String? failure;
  final bool accepted;
  final ValueChanged<bool> onAccepted;
  final bool agreementError;
  final VoidCallback? onSignUp;
  final VoidCallback onEmail;
  final VoidCallback? onAnonymous, onSettings;
  final Uri? termsUri, privacyUri;
  final void Function(Uri)? onOpenLegalUri;

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final l10n = openMuseAuthLocalizations(context);
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: (constraints.maxHeight - 48).clamp(
                        0,
                        double.infinity,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            const Spacer(),
                            if (onAnonymous != null)
                              TextButton(
                                key: const ValueKey('auth.anonymous'),
                                onPressed: _authBusy(authentication)
                                    ? null
                                    : onAnonymous,
                                style: TextButton.styleFrom(
                                  backgroundColor: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerLowest,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 12,
                                  ),
                                ),
                                child: Text(s.authSkip()),
                              ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Column(
                            children: [
                              const SizedBox(
                                width: 112,
                                height: 112,
                                child: CustomPaint(
                                  painter: _WelcomeMarkPainter(),
                                ),
                              ),
                              const SizedBox(height: 32),
                              Text(
                                s.authHeroTitle(),
                                textAlign: TextAlign.center,
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineMedium
                                    ?.copyWith(
                                      fontSize: 28,
                                      fontWeight: FontWeight.w600,
                                      height: 1.4,
                                    ),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                s.authHeroBody(),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Column(
                          children: [
                            _AlternativeLoginActions(
                              authentication: authentication,
                              alternative: alternative,
                              accepted: accepted,
                              onProvider: onProvider,
                              onPhone: onPhone,
                              onEmail: onEmail,
                              onSignUp: onSignUp,
                              onCancel: onCancel,
                              failure: failure,
                            ),
                            const SizedBox(height: 24),
                            _Agreement(
                              accepted: accepted,
                              onAccepted: onAccepted,
                              termsUri: termsUri,
                              privacyUri: privacyUri,
                              onOpen: onOpenLegalUri,
                            ),
                            if (agreementError)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Semantics(
                                  liveRegion: true,
                                  child: Text(
                                    s.authAgreementRequired(),
                                    key: const ValueKey('auth.agreement-error'),
                                    style: TextStyle(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                ),
                              ),
                            const SizedBox(height: 16),
                            _loginFooter(
                              context,
                              l10n: l10n,
                              onSettings: onSettings,
                              onAnonymous: null,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Geometry inherited from the user-approved OpenMuse R1.4 vector source.
final class _WelcomeMarkPainter extends CustomPainter {
  const _WelcomeMarkPainter();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 100, size.height / 100);
    final main = Path()
      ..moveTo(48, 7)
      ..cubicTo(43, 31, 31, 43, 7, 49)
      ..cubicTo(31, 55, 43, 67, 48, 93)
      ..cubicTo(54, 67, 66, 55, 92, 49)
      ..cubicTo(66, 43, 54, 31, 48, 7)
      ..close();
    final small = Path()
      ..moveTo(81, 4)
      ..cubicTo(79, 13, 75, 17, 66, 19)
      ..cubicTo(75, 21, 79, 25, 81, 34)
      ..cubicTo(83, 25, 87, 21, 96, 19)
      ..cubicTo(87, 17, 83, 13, 81, 4)
      ..close();
    canvas.drawPath(main, Paint()..color = const Color(0xff4565b1));
    canvas.drawPath(
      small,
      Paint()..color = const Color(0xff4565b1).withValues(alpha: .4),
    );
  }

  @override
  bool shouldRepaint(_WelcomeMarkPainter oldDelegate) => false;
}
