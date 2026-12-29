part of 'login_screen.dart';

bool _authBusy(OpenMuseAuthenticationController auth) =>
    auth.snapshot.phase == OpenMuseAuthenticationPhase.submitting ||
    auth.snapshot.phase == OpenMuseAuthenticationPhase.bootstrapping;

final class _AlternativeLoginActions extends StatelessWidget {
  const _AlternativeLoginActions({
    required this.authentication,
    required this.alternative,
    required this.accepted,
    required this.onProvider,
    required this.onPhone,
    required this.onEmail,
    required this.onCancel,
    this.onSignUp,
    this.failure,
  });
  final OpenMuseAuthenticationController authentication;
  final OpenMuseAlternativeAuthenticationController? alternative;
  final bool accepted;
  final ValueChanged<OpenMuseSignInMethod> onProvider;
  final VoidCallback onPhone, onEmail, onCancel;
  final VoidCallback? onSignUp;
  final String? failure;
  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final busy = _authBusy(authentication);
    final catalog = alternative;
    final configured = catalog is OpenMuseConfiguredSignInMethods
        ? (catalog as OpenMuseConfiguredSignInMethods).configuredSignInMethods
        : catalog?.signInMethods ?? const <OpenMuseSignInMethod>{};
    // Installed choices stay stable while public metadata loads or fails.
    final methods = configured;
    bool canUse(OpenMuseSignInMethod method) => !busy;
    final social = OpenMuseSignInMethod.values
        .where((m) => m != OpenMuseSignInMethod.phone && methods.contains(m))
        .toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final method in social) ...[
          _LoginMethodButton(
            key: ValueKey('auth.provider-${method.name}'),
            label: s.format('auth.${method.name}SignIn'),
            onPressed: canUse(method) ? () => onProvider(method) : null,
          ),
          const SizedBox(height: 12),
        ],
        if (methods.contains(OpenMuseSignInMethod.phone)) ...[
          _LoginMethodButton(
            key: const ValueKey('auth.start-phone'),
            label: s.format('auth.phoneSignIn'),
            icon: Icons.phone_iphone_outlined,
            onPressed: canUse(OpenMuseSignInMethod.phone) ? onPhone : null,
          ),
          const SizedBox(height: 12),
        ],
        _EmailLoginActions(
          onSignIn: !busy ? onEmail : null,
          onSignUp: !busy ? onSignUp : null,
          showSignUp: onSignUp != null,
        ),
        if (busy) ...[
          const SizedBox(height: 12),
          Semantics(liveRegion: true, child: Text(s.format('auth.signingIn'))),
          TextButton(
            key: const ValueKey('auth.cancel-provider'),
            onPressed: onCancel,
            child: Text(s.format('auth.cancelSignIn')),
          ),
        ],
        if (failure != null && !busy)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                failure!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
      ],
    );
  }
}

/// Two independent email actions share the final login row.
final class _EmailLoginActions extends StatelessWidget {
  const _EmailLoginActions({
    required this.onSignIn,
    required this.onSignUp,
    required this.showSignUp,
  });

  final VoidCallback? onSignIn, onSignUp;
  final bool showSignUp;

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final colors = Theme.of(context).colorScheme;
    final style = TextButton.styleFrom(
      foregroundColor: colors.onSurface,
      disabledForegroundColor: colors.onSurface,
      backgroundColor: colors.surfaceContainerLowest,
      disabledBackgroundColor: colors.surfaceContainerLowest,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    );
    return Material(
      key: const ValueKey('auth.email-actions'),
      color: colors.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: double.infinity,
          minHeight: 54,
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Semantics(
                  label: s.authEmailSignIn(),
                  onTap: onSignIn,
                  enabled: onSignIn != null,
                  button: true,
                  excludeSemantics: true,
                  child: TextButton(
                    key: const ValueKey('auth.start-email'),
                    onPressed: onSignIn,
                    style: style,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.mail_outline, size: 20),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(s.format('auth.emailSignInShort')),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (showSignUp) ...[
                Center(
                  child: SizedBox(height: 20, child: VerticalDivider(width: 1)),
                ),
                Expanded(
                  child: Semantics(
                    label: s.authEmailSignUp(),
                    onTap: onSignUp,
                    enabled: onSignUp != null,
                    button: true,
                    excludeSemantics: true,
                    child: TextButton(
                      key: const ValueKey('auth.start-sign-up'),
                      onPressed: onSignUp,
                      style: style,
                      child: Text(s.format('auth.emailSignUpShort')),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Consent is enforced by the parent action before any authentication request.
/// Discovery may temporarily disable a row without changing its visual weight.
final class _LoginMethodButton extends StatelessWidget {
  const _LoginMethodButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.onSurface,
          disabledForegroundColor: colors.onSurface,
          backgroundColor: colors.surfaceContainerLowest,
          disabledBackgroundColor: colors.surfaceContainerLowest,
          side: BorderSide(color: colors.outlineVariant),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 20),
              const SizedBox(width: 8),
            ],
            Flexible(child: Text(label, textAlign: TextAlign.center)),
          ],
        ),
      ),
    );
  }
}

final class _PhoneLoginPage extends StatefulWidget {
  const _PhoneLoginPage({
    required this.authentication,
    required this.alternative,
    required this.requireConsent,
    required this.onBack,
    this.mobileConsent,
    this.mobileNotice,
    this.linking = false,
  });
  final OpenMuseAuthenticationController authentication;
  final OpenMuseAlternativeAuthenticationController alternative;
  final bool Function() requireConsent;
  final VoidCallback onBack;
  final Widget? mobileConsent, mobileNotice;
  final bool linking;
  @override
  State<_PhoneLoginPage> createState() => _PhoneLoginPageState();
}

final class _PhoneLoginPageState extends State<_PhoneLoginPage> {
  final _phone = TextEditingController(), _code = TextEditingController();
  Timer? _timer;
  bool _sent = false;
  String? _sentTo;
  int _seconds = 0;
  @override
  void initState() {
    super.initState();
    _tick();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    final next = (widget.alternative.phoneCodeCooldown.inMilliseconds / 1000)
        .ceil();
    if (mounted && next != _seconds) setState(() => _seconds = next);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (!widget.requireConsent()) return;
    final phone = _phone.text.trim();
    await widget.alternative.requestPhoneCode(phone);
    if (mounted) _tick();
    if (mounted &&
        widget.authentication.snapshot.phase ==
            OpenMuseAuthenticationPhase.awaitingPasscode) {
      setState(() {
        _sent = true;
        _sentTo = phone;
        _code.clear();
      });
      _tick();
    }
  }

  void _verify() {
    if (widget.requireConsent())
      unawaited(widget.alternative.verifyPhoneCode(_sentTo!, _code.text));
  }

  void _changeNumber() {
    if (widget.linking) {
      (widget.authentication as GoTrueAuthenticationController)
          .resetPhoneInput();
    } else {
      widget.alternative.cancelAlternativeSignIn();
    }
    setState(() {
      _sent = false;
      _sentTo = null;
      _code.clear();
    });
    unawaited(widget.alternative.prepareSignInMethods());
  }

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final l10n = openMuseAuthLocalizations(context);
    final busy = _authBusy(widget.authentication);
    final snapshot = widget.authentication.snapshot;
    final error = snapshot.phase == OpenMuseAuthenticationPhase.failure
        ? openMuseAuthFailureMessage(
            context,
            code: snapshot.failureCode,
            fallback: snapshot.failureMessage,
          )
        : null;
    if (widget.mobileConsent != null) {
      final valid = RegExp(r'^1[3-9][0-9]{9}$').hasMatch(_phone.text);
      return _MobileForm(
        title: widget.linking
            ? s.authSocialPhoneTitle()
            : s.authMobilePhoneTitle(),
        back: widget.onBack,
        children: [
          TextField(
            key: const ValueKey('auth.phone-number'),
            controller: _phone,
            enabled: !busy,
            autofillHints: const [AutofillHints.telephoneNumberNational],
            keyboardType: TextInputType.phone,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(11),
            ],
            decoration: InputDecoration(
              prefixIcon: const Padding(
                padding: EdgeInsets.all(15),
                child: Text('+86'),
              ),
              hintText: s.authPhoneNumber(),
            ),
            onChanged: (v) {
              if (_sent && v != _sentTo)
                _changeNumber();
              else
                setState(() {});
            },
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('auth.phone-code'),
            controller: _code,
            enabled: !busy,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            onChanged: (_) => setState(() {}),
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            decoration: InputDecoration(
              hintText: s.authPhoneCode(),
              suffixIcon: TextButton(
                key: const ValueKey('auth.send-phone-code'),
                onPressed: valid && !busy && _seconds == 0 ? _send : null,
                child: Text(
                  _seconds > 0
                      ? s.format('auth.phoneResend', {
                          'seconds': _seconds.toString(),
                        })
                      : s.authSendPhoneCode(),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (error != null)
            Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else
            widget.mobileNotice!,
          if (widget.linking) Text(s.authSocialPhoneNotice()),
          widget.mobileConsent!,
          FilledButton(
            key: const ValueKey('auth.verify-phone-code'),
            onPressed: _sent && valid && _code.text.length == 6 && !busy
                ? _verify
                : null,
            child: Text(
              widget.linking
                  ? s.authSocialPhoneSubmit()
                  : s.authVerifyPhoneCode(),
            ),
          ),
        ],
      );
    }
    return _ResponsiveLoginScaffold(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: IconButton(
              key: const ValueKey('auth.phone-back'),
              tooltip: l10n.backToLogin,
              onPressed: widget.onBack,
              icon: const Icon(Icons.arrow_back),
            ),
          ),
          _LogoTitle(title: s.format('auth.phoneSignIn')),
          const SizedBox(height: 32),
          if (!_sent)
            TextField(
              key: const ValueKey('auth.phone-number'),
              controller: _phone,
              enabled: !busy,
              keyboardType: TextInputType.phone,
              autofillHints: const [AutofillHints.telephoneNumberNational],
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(11),
              ],
              decoration: InputDecoration(
                prefixIcon: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Text('+86'),
                ),
                labelText: s.format('auth.phoneNumber'),
              ),
              onSubmitted: busy || _seconds > 0 ? null : (_) => _send(),
            )
          else ...[
            Text(
              s.format('auth.phoneCodeSent', {'phone': '+86 $_sentTo'}),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TextField(
              key: const ValueKey('auth.phone-code'),
              controller: _code,
              enabled: !busy,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              decoration: InputDecoration(
                labelText: s.format('auth.phoneCode'),
              ),
              onSubmitted: busy ? null : (_) => _verify(),
            ),
          ],
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          const SizedBox(height: 24),
          _PrimaryButton(
            key: ValueKey(_sent ? 'auth.verify-phone' : 'auth.send-phone'),
            label: s.format(
              _sent ? 'auth.verifyPhoneCode' : 'auth.sendPhoneCode',
            ),
            busy: busy,
            onPressed: busy || (!_sent && _seconds > 0)
                ? null
                : _sent
                ? _verify
                : _send,
          ),
          if (_sent)
            TextButton(
              key: const ValueKey('auth.resend-phone'),
              onPressed: busy || _seconds > 0 ? null : _send,
              child: Text(
                _seconds > 0
                    ? s.format('auth.phoneResend', {'seconds': _seconds})
                    : s.format('auth.sendPhoneCode'),
              ),
            ),
          if (_sent)
            TextButton(
              key: const ValueKey('auth.change-phone'),
              onPressed: _changeNumber,
              child: Text(s.format('auth.changePhoneNumber')),
            ),
        ],
      ),
    );
  }
}
