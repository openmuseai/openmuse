part of 'login_screen.dart';

ThemeData _mobileTheme(BuildContext context) {
  final base = Theme.of(context);
  final dark = base.brightness == Brightness.dark;
  final fg = Color(dark ? 0xffedf0f5 : 0xff202124);
  final primary = Color(dark ? 0xffedf0f5 : 0xff1b1c1e);
  final bg = Color(dark ? 0xff191b20 : 0xfff7f7f7);
  final colors = base.colorScheme.copyWith(
    primary: primary,
    onPrimary: Color(dark ? 0xff181c22 : 0xffffffff),
    surface: Color(dark ? 0xff242830 : 0xffffffff),
    onSurface: fg,
    onSurfaceVariant: Color(dark ? 0xffaeb5bf : 0xff72777b),
    secondary: Color(dark ? 0xffaabbff : 0xff4c63d9),
    surfaceContainer: Color(dark ? 0xff2c3139 : 0xffeeeeee),
    outlineVariant: Color(dark ? 0xff373d46 : 0xffe9e9e9),
  );
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(13),
    borderSide: BorderSide(color: colors.outlineVariant),
  );
  return base.copyWith(
    scaffoldBackgroundColor: bg,
    colorScheme: colors,
    textTheme: base.textTheme.apply(bodyColor: fg, displayColor: fg),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surface,
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: BorderSide(color: colors.secondary),
      ),
      contentPadding: const EdgeInsets.all(15),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(double.infinity, 54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

Future<T?> _mobileChoices<T>(
  BuildContext context,
  String title,
  Map<T, String> labels, {
  T? current,
}) {
  final theme = Theme.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: theme.scaffoldBackgroundColor,
    barrierColor: const Color(0x55000000),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
    ),
    builder: (ctx) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * .82,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 11, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: .3,
                  ),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                  ),
                  SizedBox.square(
                    dimension: 44,
                    child: IconButton(
                      tooltip: MaterialLocalizations.of(ctx).closeButtonTooltip,
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              for (final entry in labels.entries) ...[
                if (entry.key != labels.keys.first)
                  Divider(height: 1, color: theme.colorScheme.outlineVariant),
                Semantics(
                  selected: entry.key == current,
                  button: true,
                  child: InkWell(
                    key: ValueKey('auth.choice-${entry.key}'),
                    onTap: () => Navigator.pop(ctx, entry.key),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 65),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 15,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              entry.value,
                              style: const TextStyle(fontSize: 15),
                            ),
                          ),
                          if (entry.key == current)
                            Icon(
                              Icons.check,
                              size: 20,
                              color: theme.colorScheme.secondary,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

extension _MobileLogin on _OpenMuseLoginScreenState {
  Future<void> _chooseCountry(
    BuildContext ctx,
    OpenMuseServiceCountryScope scope,
  ) async {
    final s = stringsOf(ctx);
    final id = await _mobileChoices(ctx, s.commonServiceRegion(), {
      for (final r in scope.regions)
        if (r.available && (scope.canChange || r.id == scope.region.id))
          r.id: r.label(s.locale),
    }, current: scope.region.id);
    if (!mounted ||
        id == null ||
        id == scope.region.id ||
        !scope.canChange ||
        _authBusy(widget.authentication))
      return;
    _alternative?.cancelAlternativeSignIn();
    _emailController.clear();
    _updateMobile(() {
      _accepted = false;
      _agreementError = false;
      _emailInvalid = false;
      _changingCountry = true;
    });
    try {
      await scope.onSelect(id);
    } catch (_) {
      if (ctx.mounted)
        ScaffoldMessenger.of(
          ctx,
        ).showSnackBar(SnackBar(content: Text(s.commonRegionFailed())));
    } finally {
      if (mounted) _updateMobile(() => _changingCountry = false);
    }
  }

  void _startProvider(OpenMuseSignInMethod m) {
    if (_requireConsent() && !_authBusy(widget.authentication))
      unawaited(_alternative!.signInWithProvider(m));
  }

  Widget? _mobilePage(BuildContext ctx) {
    final scope = OpenMuseServiceCountryScope.maybeOf(ctx);
    final s = stringsOf(ctx);
    final methods = _alternative;
    final available = methods is OpenMuseConfiguredSignInMethods
        ? (methods as OpenMuseConfiguredSignInMethods).configuredSignInMethods
        : methods?.signInMethods ?? const <OpenMuseSignInMethod>{};
    final busy = _authBusy(widget.authentication) || _changingCountry;
    final t = Theme.of(ctx);
    final c = t.colorScheme;
    final auth = widget.authentication;
    final consent = _Agreement(
      accepted: _accepted,
      onAccepted: _accept,
      termsUri: widget.termsUri,
      privacyUri: widget.privacyUri,
      onOpen: widget.onOpenLegalUri,
      mobile: true,
    );
    final failure = _failure(ctx);
    final linking =
        auth is GoTrueAuthenticationController && auth.needsSocialPhone;
    final issue = _agreementError
        ? s.authAgreementRequired()
        : auth.snapshot.failureCode == 'social_conflict'
        ? s.authSocialConflict()
        : failure;
    final notice = issue == null
        ? const SizedBox.shrink()
        : Semantics(
            liveRegion: true,
            child: Text(
              issue,
              key: ValueKey(
                _agreementError ? 'auth.agreement-error' : 'auth.error',
              ),
              style: TextStyle(fontSize: 12, color: c.error),
            ),
          );
    if (linking || _page == OpenMuseLoginPage.phone) {
      return _PhoneLoginPage(
        authentication: auth,
        alternative: methods!,
        requireConsent: _requireConsent,
        onBack: _backToWelcome,
        linking: linking,
        mobileConsent: consent,
        mobileNotice: notice,
      );
    }
    if (_page == OpenMuseLoginPage.email) {
      final l = openMuseAuthLocalizations(ctx);
      final useCode = auth is OpenMuseEmailCodeAuthenticationController;
      return _MobileForm(
        title: s.authMobileEmailTitle(),
        back: _backToWelcome,
        children: [
          TextField(
            key: const ValueKey('auth.email'),
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            decoration: InputDecoration(
              hintText: l.emailHint,
              errorText: _emailInvalid ? l.invalidEmail : null,
            ),
            enabled: !busy,
            onSubmitted: busy
                ? null
                : (_) =>
                      useCode ? _continueWithEmail() : _continueWithPassword(),
          ),
          notice,
          consent,
          FilledButton(
            key: const ValueKey('auth.continue-email'),
            onPressed: busy
                ? null
                : useCode
                ? _continueWithEmail
                : _continueWithPassword,
            child: Text(l.continueAction),
          ),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              if (useCode)
                TextButton(
                  onPressed: busy ? null : _continueWithPassword,
                  child: Text(l.continueWithPassword),
                ),
              if (auth is OpenMuseAccountAuthenticationController)
                TextButton(
                  key: const ValueKey('auth.start-sign-up'),
                  onPressed: busy
                      ? null
                      : () => _openSignUp(OpenMuseLoginPage.email),
                  child: Text(s.authEmailSignUpShort()),
                ),
            ],
          ),
        ],
      );
    }
    if (_page != OpenMuseLoginPage.welcome) return null;
    final social = available
        .where((m) => m != OpenMuseSignInMethod.phone)
        .toList();
    final compact = MediaQuery.sizeOf(ctx).height < 700;
    void email() => _updateMobile(() => _page = OpenMuseLoginPage.email);
    Widget loginButton(
      OpenMuseSignInMethod? method, {
      bool secondary = false,
    }) => FilledButton(
      style: secondary
          ? FilledButton.styleFrom(
              backgroundColor: c.surface,
              foregroundColor: c.onSurface,
              side: BorderSide(color: c.outlineVariant),
            )
          : null,
      key: ValueKey(
        method == null ? 'auth.start-email' : 'auth.provider-${method.name}',
      ),
      onPressed: busy
          ? null
          : method == null
          ? email
          : () => _startProvider(method),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          switch (method) {
            OpenMuseSignInMethod.google => const Text(
              'G',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
            OpenMuseSignInMethod.apple => const Icon(Icons.apple),
            OpenMuseSignInMethod.wechat => const Icon(Icons.wechat),
            OpenMuseSignInMethod.douyin => const Icon(Icons.music_note),
            _ => const Icon(Icons.mail_outline),
          },
          const SizedBox(width: 9),
          Flexible(
            child: Text(
              method == null
                  ? s.authEmailSignIn()
                  : s.format('auth.${method.name}SignIn'),
            ),
          ),
        ],
      ),
    );
    final shortcuts = <Widget>[];
    void shortcut(String key, Widget icon, String label, VoidCallback action) {
      shortcuts.add(
        Semantics(
          button: true,
          child: InkWell(
            key: ValueKey(key),
            onTap: busy ? null : action,
            borderRadius: BorderRadius.circular(22),
            child: SizedBox(
              width: 62,
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 24,
                    backgroundColor: c.surfaceContainer,
                    foregroundColor: c.onSurface,
                    child: icon,
                  ),
                  const SizedBox(height: 9),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (available.contains(OpenMuseSignInMethod.phone)) {
      shortcut(
        'auth.start-phone',
        const Icon(Icons.phone_iphone_outlined, size: 20),
        s.authMobilePhone(),
        () => _updateMobile(() => _page = OpenMuseLoginPage.phone),
      );
    }
    if (social.isNotEmpty)
      shortcut(
        'auth.start-email',
        const Icon(Icons.mail_outline, size: 20),
        s.authMobileEmail(),
        email,
      );
    final extra = <String, String>{
      if (auth is OpenMuseAccountAuthenticationController)
        'signup': s.authEmailSignUp(),
      'email': s.authEmailSignIn(),
    };
    shortcut(
      'auth.more',
      const Icon(Icons.more_horiz, size: 20),
      s.authMobileMore(),
      () async {
        final key = await _mobileChoices(ctx, s.authOtherMethods(), extra);
        if (!mounted || key == null) return;
        if (key == 'email') {
          email();
          return;
        }
        if (key == 'signup') {
          _openSignUp(OpenMuseLoginPage.welcome);
          return;
        }
      },
    );
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          if (scope != null)
                            TextButton(
                              key: const ValueKey('auth.service-country'),
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                foregroundColor: c.onSurfaceVariant,
                              ),
                              onPressed: busy
                                  ? null
                                  : () => _chooseCountry(ctx, scope),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    scope.region.label(s.locale),
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  const Icon(
                                    Icons.keyboard_arrow_down,
                                    size: 15,
                                  ),
                                ],
                              ),
                            ),
                          const Spacer(),
                          if (widget.onAnonymous != null)
                            TextButton(
                              key: const ValueKey('auth.anonymous'),
                              onPressed: busy ? null : widget.onAnonymous,
                              style: TextButton.styleFrom(
                                backgroundColor: c.surface,
                                minimumSize: const Size(60, 42),
                              ),
                              child: Text(s.authSkip()),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Container(
                        alignment: Alignment.center,
                        constraints: BoxConstraints(
                          minHeight: compact ? 160 : 215,
                        ),
                        padding: EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: compact ? 8 : 22,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox.square(
                              dimension: compact ? 64 : 104,
                              child: const CustomPaint(
                                painter: _WelcomeMarkPainter(),
                              ),
                            ),
                            SizedBox(height: compact ? 10 : 28),
                            Text(
                              s.authHeroTitle(),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 29,
                                height: 1.35,
                                letterSpacing: -1,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              s.authHeroBody(),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.7,
                                color: c.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Container(
                      constraints: const BoxConstraints(maxWidth: 430),
                      padding: EdgeInsets.fromLTRB(28, 0, 28, compact ? 8 : 32),
                      child: Column(
                        children: [
                          if (social.isEmpty) loginButton(null),
                          for (final method in social) ...[
                            if (method != social.first)
                              const SizedBox(height: 12),
                            loginButton(
                              method,
                              secondary: method != social.first,
                            ),
                          ],
                          SizedBox(height: compact ? 12 : 24),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 20,
                            runSpacing: 12,
                            children: shortcuts,
                          ),
                          SizedBox(height: compact ? 8 : 22),
                          consent,
                          notice,
                          if (busy) ...[
                            Text(s.authSigningIn()),
                            if (!_changingCountry)
                              TextButton(
                                key: const ValueKey('auth.cancel-provider'),
                                onPressed: methods?.cancelAlternativeSignIn,
                                child: Text(s.authCancelSignIn()),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _MobileForm extends StatelessWidget {
  const _MobileForm({
    required this.title,
    required this.back,
    required this.children,
  });
  final String title;
  final VoidCallback back;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: Container(
          alignment: Alignment.topCenter,
          constraints: const BoxConstraints(maxWidth: 430),
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: IconButton(
                  key: const ValueKey('auth.back-welcome'),
                  onPressed: back,
                  icon: const Icon(Icons.arrow_back),
                ),
              ),
              const SizedBox(height: 26),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 27,
                  letterSpacing: -.7,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 23),
              ...children,
            ],
          ),
        ),
      ),
    ),
  );
}
