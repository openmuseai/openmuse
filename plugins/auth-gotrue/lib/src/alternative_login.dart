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
    required this.onEmail,
    required this.onCancel,
    this.failure,
  });
  final OpenMuseAuthenticationController authentication;
  final OpenMuseAlternativeAuthenticationController? alternative;
  final bool accepted;
  final ValueChanged<OpenMuseSignInMethod> onProvider;
  final VoidCallback onEmail, onCancel;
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
        .where(
          (m) =>
              (m == OpenMuseSignInMethod.google ||
                  m == OpenMuseSignInMethod.apple) &&
              methods.contains(m),
        )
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
