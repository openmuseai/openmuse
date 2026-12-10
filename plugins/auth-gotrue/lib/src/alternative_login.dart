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
    this.onSignUp,
    this.failure,
  });
  final OpenMuseAuthenticationController authentication;
  final OpenMuseAlternativeAuthenticationController? alternative;
  final bool accepted;
  final ValueChanged<OpenMuseSignInMethod> onProvider;
  final VoidCallback onEmail, onCancel;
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
          _LoginMethodButton(
            key: ValueKey('auth.provider-${method.name}'),
            label: s.format('auth.${method.name}SignIn'),
            onPressed: canUse(method) ? () => onProvider(method) : null,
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
  });
  final String label;
  final VoidCallback? onPressed;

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
        child: Text(label, textAlign: TextAlign.center),
      ),
    );
  }
}
