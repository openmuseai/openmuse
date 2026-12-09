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
    this.failure,
  });
  final OpenMuseAuthenticationController authentication;
  final OpenMuseAlternativeAuthenticationController? alternative;
  final bool accepted;
  final ValueChanged<OpenMuseSignInMethod> onProvider;
  final VoidCallback onPhone, onEmail, onCancel;
  final String? failure;
  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final busy = _authBusy(authentication);
    final catalog = alternative;
    final configured = catalog is OpenMuseConfiguredSignInMethods
        ? (catalog as OpenMuseConfiguredSignInMethods).configuredSignInMethods
        : catalog?.signInMethods ?? const <OpenMuseSignInMethod>{};
    final verified =
        alternative?.signInMethods ?? const <OpenMuseSignInMethod>{};
    final methods =
        !accepted ||
            alternative?.discoveringSignInMethods == true ||
            alternative?.signInMethodsFailed == true
        ? configured
        : verified;
    bool canUse(OpenMuseSignInMethod method) =>
        accepted && !busy && verified.contains(method);
    final social = OpenMuseSignInMethod.values
        .where((m) => m != OpenMuseSignInMethod.phone && methods.contains(m))
        .toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final method in social) ...[
          if (method == social.first)
            _PrimaryButton(
              key: ValueKey('auth.provider-${method.name}'),
              label: s.format('auth.${method.name}SignIn'),
              onPressed: canUse(method) ? () => onProvider(method) : null,
            )
          else
            SizedBox(
              width: double.infinity,
              height: 54,
              child: OutlinedButton(
                key: ValueKey('auth.provider-${method.name}'),
                onPressed: canUse(method) ? () => onProvider(method) : null,
                child: Text(s.format('auth.${method.name}SignIn')),
              ),
            ),
          const SizedBox(height: 12),
        ],
        SizedBox(
          width: double.infinity,
          height: 54,
          child: social.isEmpty
              ? FilledButton.icon(
                  key: const ValueKey('auth.start-email'),
                  onPressed: accepted && !busy ? onEmail : null,
                  icon: const Icon(Icons.mail_outline, size: 20),
                  label: Text(s.authEmailSignIn()),
                )
              : OutlinedButton.icon(
                  key: const ValueKey('auth.start-email'),
                  onPressed: accepted && !busy ? onEmail : null,
                  icon: const Icon(Icons.mail_outline, size: 20),
                  label: Text(s.authEmailSignIn()),
                ),
        ),
        if (methods.contains(OpenMuseSignInMethod.phone))
          TextButton.icon(
            key: const ValueKey('auth.start-phone'),
            onPressed: canUse(OpenMuseSignInMethod.phone) ? onPhone : null,
            icon: const Icon(Icons.phone_iphone_outlined, size: 20),
            label: Text(s.format('auth.phoneSignIn')),
          ),
        if (alternative?.discoveringSignInMethods == true)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              s.format('auth.checkingMethods'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (alternative?.signInMethodsFailed == true)
          Column(
            children: [
              Text(s.format('auth.methodsLoadFailed')),
              TextButton(
                key: const ValueKey('auth.retry-methods'),
                onPressed: !accepted || busy
                    ? null
                    : () => unawaited(alternative!.prepareSignInMethods()),
                child: Text(s.commonRetry()),
              ),
            ],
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

final class _PhoneLoginPage extends StatefulWidget {
  const _PhoneLoginPage({
    required this.authentication,
    required this.alternative,
    required this.requireConsent,
    required this.onBack,
  });
  final OpenMuseAuthenticationController authentication;
  final OpenMuseAlternativeAuthenticationController alternative;
  final bool Function() requireConsent;
  final VoidCallback onBack;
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
    widget.alternative.cancelAlternativeSignIn();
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
