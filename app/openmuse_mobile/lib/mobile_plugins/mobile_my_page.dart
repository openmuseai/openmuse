import '../mobile_build_locale.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_registry_provider/openmuse_registry_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../account_deletion.dart';
import '../task_conversation_gate.dart';
import '../developer_config.dart';
import '../speech_model_manager.dart';
import '../workbuddy/workbuddy_models.dart';

Future<void> _openExternal(BuildContext context, Uri uri) async {
  if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          stringsOf(context).mobileUnableToOpenThisLinkRightNowC8600c59(),
        ),
      ),
    );
  }
}

String? _accountTitle(OpenMuseAuthenticatedIdentity identity) {
  final name = identity.displayName?.trim() ?? '';
  final phone = identity.phone?.replaceAll(RegExp(r'\D'), '') ?? '';
  if (phone.isEmpty) return name.isNotEmpty ? name : identity.contactLabel;

  final local = phone.startsWith('86') && phone.length == 13
      ? phone.substring(2)
      : phone;
  // Some providers use the phone number itself as a default profile name.
  final normalizedName = name.replaceAll(RegExp(r'[+\s()-]'), '');
  if (name.isNotEmpty && normalizedName != phone && normalizedName != local) {
    return name;
  }
  if (local.length <= 4) return '****';
  final prefix = RegExp(r'^1[3-9]\d{9}$').hasMatch(local)
      ? local.substring(0, 3)
      : '';
  return '$prefix****${local.substring(local.length - 4)}';
}

final class MobileMyPage extends StatefulWidget {
  const MobileMyPage({
    super.key,
    required this.themeMode,
    required this.onThemeMode,
    required this.workspaces,
    required this.deviceName,
    this.authentication,
    this.configGate,
    this.onSignIn,
    this.onSignOut,
    this.onDeleteAccount,
    this.onDevices,
    this.onPlugins,
    this.registryProviders,
    this.speechModels,
    this.onNotifications,
    this.creditRow,
  });
  final TaskConversationGate? configGate;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeMode;
  final List<WbWorkspace> workspaces;
  final String deviceName;
  final OpenMuseAuthenticationController? authentication;
  final VoidCallback? onSignIn;
  final VoidCallback? onSignOut;
  final Future<void> Function()? onDeleteAccount;
  final VoidCallback? onDevices;
  final VoidCallback? onPlugins;
  final McpRegistryProviders? registryProviders;
  final SpeechModelManager? speechModels;
  final VoidCallback? onNotifications;
  final Widget? creditRow;
  @override
  State<MobileMyPage> createState() => _MobileMyPageState();
}

final class _MobileMyPageState extends State<MobileMyPage> {
  late final _package = PackageInfo.fromPlatform();
  // Never apply a confirmation from a stale details page to a new session.
  Future<void> _deleteDisplayedAccount(
    String subject,
    OpenMuseStrings s,
  ) async {
    final delete = mounted ? widget.onDeleteAccount : null;
    if (delete == null ||
        widget.authentication?.snapshot.identity?.subject != subject) {
      throw AccountDeletionException(
        s.mobileYourSessionHasExpiredSignInAgainAnd9fd9856b(),
      );
    }
    await delete();
  }

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final colors = Theme.of(context).colorScheme;
    final identity = widget.authentication?.snapshot.identity;
    final config = RuntimeConfigScope.maybeOf(context);
    final filing = config?.appFilingNumber;
    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 24),
            child: Text(
              s.mobileAccountA10e8da3(),
              textAlign: TextAlign.start,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                letterSpacing: -.4,
              ),
            ),
          ),
          SettingsGroup(
            children: [
              SettingsRow(
                key: const ValueKey('my-account'),
                leading: _AccountAvatar(email: identity?.email, size: 44),
                title: identity == null
                    ? s.mobileNotSignedIn3c4f1f91()
                    : _accountTitle(identity) ??
                          s.format('auth.accountSectionTitle'),
                subtitle: identity == null
                    ? s.mobileSignInToSyncDevicesAndPlugins2fba3876()
                    : s.mobileAccountSettings(),
                onTap: identity == null
                    ? widget.onSignIn
                    : () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => _AccountDetailsPage(
                            userId: identity.subject,
                            email: identity.email,
                            phone: identity.phone,
                            onSignOut: widget.onSignOut,
                            onDelete: widget.onDeleteAccount == null
                                ? null
                                : () => _deleteDisplayedAccount(
                                    identity.subject,
                                    s,
                                  ),
                          ),
                        ),
                      ),
              ),
              if (identity != null && widget.creditRow != null)
                widget.creditRow!,
            ],
          ),
          const SizedBox(height: 20),
          SettingsGroup(
            children: [
              SettingsRow(
                key: const ValueKey('my-settings'),
                icon: Icons.settings_outlined,
                title: s.commonSettings(),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => _GeneralSettingsPage(
                      themeMode: widget.themeMode,
                      onThemeMode: widget.onThemeMode,
                    ),
                  ),
                ),
              ),
              SettingsRow(
                key: const ValueKey('my-legal'),
                icon: Icons.shield_outlined,
                title: s.mobileLegalTitle(),
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  builder: (ctx) => SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final link in [LinkId.terms, LinkId.privacy])
                          ListTile(
                            title: Text(
                              link == LinkId.terms
                                  ? s.mobileTermsOfServiceEd11dce1()
                                  : s.mobilePrivacyPolicy9233e2fb(),
                            ),
                            onTap: config == null
                                ? null
                                : () => _openExternal(
                                    ctx,
                                    config.linkUri(link, locale: s.locale),
                                  ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          _SectionCaption(s.mobileAppsServices()),
          SettingsGroup(
            children: [
              SettingsRow(
                key: const ValueKey('my-plugins'),
                icon: Icons.widgets_outlined,
                title: s.marketMyPlugins(),
                subtitle: s.mobilePluginsSummary(),
                onTap: widget.onPlugins,
              ),

              SettingsRow(
                key: const ValueKey('my-speech-models'),
                icon: Icons.mic_none_outlined,
                title: s.mobileModels(),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) =>
                        MobileSpeechModelsPage(manager: widget.speechModels),
                  ),
                ),
              ),
              SettingsRow(
                key: const ValueKey('my-store-provider'),
                icon: Icons.storefront_outlined,
                title: s.mobileStoreProviderTitle(),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) =>
                        _StoreProviderPage(providers: widget.registryProviders),
                  ),
                ),
              ),
            ],
          ),
          if (widget.onNotifications != null)
            SettingsGroup(
              children: [
                SettingsRow(
                  key: const ValueKey('my-notifications'),
                  icon: Icons.notifications_none,
                  title: s.format('notifications.title'),
                  subtitle: s.format('notifications.description'),
                  onTap: widget.onNotifications,
                ),
              ],
            ),
          const SizedBox(height: 20),
          SettingsGroup(
            children: [
              SettingsRow(
                key: const ValueKey('my-about'),
                icon: Icons.info_outline,
                title: s.mobileAboutOpenmuse86b0c36e(),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => _MobileAboutPage(
                      package: _package,
                      gate: widget.configGate,
                    ),
                  ),
                ),
              ),
            ],
          ),
          FutureBuilder<PackageInfo>(
            future: _package,
            builder: (context, result) => Padding(
              key: const ValueKey('my-app-version'),
              padding: const EdgeInsets.only(top: 14),
              child: Text(
                '${s.mobileVersion()} ${_version(result.data)}',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
          ),
          if (filing != null)
            Center(
              child: TextButton(
                key: const ValueKey('my-app-filing-number'),
                onPressed: () =>
                    _openExternal(context, config!.linkUri(LinkId.filing)),
                child: Text(s.mobileFilingNumber(number: filing)),
              ),
            ),
        ],
      ),
    );
  }
}

String _version(PackageInfo? info) => info == null ? '—' : 'V${info.version}';

final class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    borderRadius: BorderRadius.circular(18),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0)
            Divider(
              height: 1,
              indent: 51,
              color: Theme.of(
                context,
              ).colorScheme.outlineVariant.withValues(alpha: .55),
            ),
          children[i],
        ],
      ],
    ),
  );
}

final class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    this.icon,
    this.leading,
    required this.title,
    this.subtitle,
    this.subtitleMaxLines = 2,
    this.value,
    this.onTap,
    this.trailing,
  });
  final IconData? icon;
  final Widget? leading;
  final String title;
  final String? subtitle;
  final int? subtitleMaxLines;
  final String? value;
  final VoidCallback? onTap;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 13),
        child: Row(
          children: [
            if (leading != null || icon != null) ...[
              leading ?? Icon(icon, color: c.onSurfaceVariant, size: 21),
              const SizedBox(width: 14),
            ],
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: c.onSurface,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitle!,
                      maxLines: subtitleMaxLines,
                      overflow: subtitleMaxLines == null
                          ? TextOverflow.clip
                          : TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: c.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: 12),
              Expanded(
                flex: 4,
                child: Text(
                  value!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 14, color: c.onSurfaceVariant),
                ),
              ),
            ],
            if (trailing != null)
              trailing!
            else if (onTap != null) ...[
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                color: c.onSurfaceVariant,
                size: 20,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

final class _SectionCaption extends StatelessWidget {
  const _SectionCaption(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 23, 4, 10),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

final class _AccountAvatar extends StatelessWidget {
  const _AccountAvatar({this.email, this.size = 80});
  final String? email;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: c.primary.withValues(alpha: .12),
      child: email?.isNotEmpty == true
          ? Text(
              email!.substring(0, 1).toUpperCase(),
              style: TextStyle(
                fontSize: size * .38,
                fontWeight: FontWeight.w600,
                color: c.primary,
              ),
            )
          : Icon(
              Icons.person_outline_rounded,
              color: c.primary,
              size: size * .45,
            ),
    );
  }
}

final class MobileSettingsPage extends StatelessWidget {
  const MobileSettingsPage({
    super.key,
    required this.title,
    required this.children,
    this.footer,
  });
  final String title;
  final List<Widget> children;
  final Widget? footer;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: BackButton(
        key: const ValueKey('settings-back'),
        onPressed: () => Navigator.of(context).maybePop(),
      ),
      title: Text(
        title,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
      centerTitle: true,
    ),
    bottomNavigationBar: footer == null
        ? null
        : SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: footer,
            ),
          ),
    body: SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: children,
      ),
    ),
  );
}

final class _AccountDetailsPage extends StatefulWidget {
  const _AccountDetailsPage({
    required this.userId,
    required this.email,
    this.phone,
    this.onSignOut,
    this.onDelete,
  });
  final String userId;
  final String? email, phone;
  final VoidCallback? onSignOut;
  final Future<void> Function()? onDelete;
  @override
  State<_AccountDetailsPage> createState() => _AccountDetailsPageState();
}

final class _AccountDetailsPageState extends State<_AccountDetailsPage> {
  bool busy = false;
  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final c = Theme.of(context).colorScheme;
    final id = widget.userId.toLowerCase();
    final hasUserId = RegExp(
      r'^[a-f0-9]{8}-[a-f0-9]{4}-[1-8][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
    ).hasMatch(id);
    return MobileSettingsPage(
      title: s.mobileAccountSettings(),
      footer: widget.onDelete == null
          ? null
          : Center(
              heightFactor: 1,
              child: TextButton(
                key: const ValueKey('my-delete-account'),
                onPressed: busy ? null : _delete,
                style: TextButton.styleFrom(foregroundColor: c.error),
                child: Text(s.mobileDeleteAccount13c11365()),
              ),
            ),
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 32),
          child: Center(child: _AccountAvatar(email: widget.email)),
        ),
        if (hasUserId ||
            widget.email?.isNotEmpty == true ||
            widget.phone?.isNotEmpty == true)
          SettingsGroup(
            children: [
              if (widget.email?.isNotEmpty == true)
                SettingsRow(
                  icon: Icons.alternate_email_rounded,
                  title: s.mobileEmailAddress(),
                  subtitle: widget.email,
                ),
              if (hasUserId)
                SettingsRow(
                  key: const ValueKey('account-user-id'),
                  icon: Icons.badge_outlined,
                  title: s.mobileUserId(),
                  subtitle: id,
                  subtitleMaxLines: null,
                  trailing: Icon(
                    Icons.copy_rounded,
                    size: 19,
                    color: c.onSurfaceVariant,
                    semanticLabel: MaterialLocalizations.of(
                      context,
                    ).copyButtonLabel,
                  ),
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: id));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(s.mobileUserIdCopied())),
                    );
                  },
                ),
              if (widget.phone?.isNotEmpty == true)
                SettingsRow(
                  icon: Icons.phone_iphone_rounded,
                  title: s.format('auth.phoneNumber'),
                  subtitle: widget.phone,
                ),
            ],
          ),
        const SizedBox(height: 28),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            key: const ValueKey('my-sign-out'),
            onPressed: busy || widget.onSignOut == null
                ? null
                : () {
                    widget.onSignOut!();
                    if (context.mounted) Navigator.of(context).pop();
                  },
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(50),
              foregroundColor: c.onSurface,
              backgroundColor: c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              side: BorderSide.none,
            ),
            child: Text(s.mobileSignOutB67e6932()),
          ),
        ),
      ],
    );
  }

  Future<void> _delete() async {
    final s = stringsOf(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(s.mobilePermanentlyDeleteYourAccount4524c47f()),
        content: Text(s.mobileThisDeletesYourOpenmuseAccountTheWorDaf1a68b()),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(s.mobileCancelCda6010b()),
          ),
          TextButton(
            key: const ValueKey('confirm-delete-account'),
            onPressed: () => Navigator.pop(dialog, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(s.mobileDeletePermanently0cc7ee72()),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    try {
      await widget.onDelete!();
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s.mobileAccountDeletionDidNotComplete2bb8b0dd(value1: error),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}

final class _LanguagePage extends StatelessWidget {
  const _LanguagePage();
  @override
  Widget build(BuildContext context) {
    final locale = OpenMuseLocaleScope.maybeOf(context)!;
    final s = stringsOf(context);
    final options = [
      ('system', s.commonFollowSystem()),
      for (final option in locale.options) (option.tag, option.label),
    ];
    return MobileSettingsPage(
      title: s.mobileLanguageSelection(),
      children: [
        SettingsGroup(
          children: [
            for (final option in options)
              SettingsRow(
                title: option.$2,
                trailing:
                    (locale.followsSystem ? 'system' : locale.tag) == option.$1
                    ? Icon(
                        Icons.check_rounded,
                        color: Theme.of(context).colorScheme.primary,
                      )
                    : const SizedBox(width: 24),
                onTap: () {
                  if (option.$1 == 'system') {
                    locale.followSystem();
                  } else {
                    locale.selectTag(option.$1);
                  }
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
      ],
    );
  }
}

final class MobileSpeechModelsPage extends StatelessWidget {
  const MobileSpeechModelsPage({super.key, this.manager});
  final SpeechModelManager? manager;
  @override
  Widget build(BuildContext context) {
    final model = manager;
    if (model == null) {
      return MobileSettingsPage(
        title: stringsOf(context).mobileModels(),
        children: [Text(stringsOf(context).mobileModelUnavailable())],
      );
    }
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        final s = stringsOf(context);
        final c = Theme.of(context).colorScheme;
        return MobileSettingsPage(
          title: s.mobileModels(),
          children: [
            SettingsGroup(
              children: [
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 28,
                        color: c.primary,
                      ),
                      const SizedBox(height: 18),
                      Text(
                        s.mobileSpeechModelName(),
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          color: c.onSurface,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        s.mobileModelDescription(),
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.5,
                          color: c.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Icon(
                            model.installed
                                ? Icons.check_circle_outline
                                : Icons.download_rounded,
                            size: 17,
                            color: c.primary,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              model.busy
                                  ? s.mobileModelDownloading()
                                  : model.installed
                                  ? s.mobileModelInstalled()
                                  : s.mobileModelNotInstalled(),
                              style: const TextStyle(fontSize: 14),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 7),
                      Text(
                        s.mobileModelStorage(),
                        style: TextStyle(
                          fontSize: 12,
                          color: c.onSurfaceVariant,
                        ),
                      ),
                      if (model.busy) ...[
                        const SizedBox(height: 18),
                        LinearProgressIndicator(
                          value: model.removing ? null : model.progress,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${(model.progress * 100).round()}%',
                          style: TextStyle(
                            fontSize: 12,
                            color: c.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (model.failure != null) ...[
                        const SizedBox(height: 16),
                        Text(
                          model.failure == 'cancelled'
                              ? s.mobileModelDownloadCancelled()
                              : model.failure == 'busy'
                              ? s.mobileModelBusy()
                              : s.mobileModelDownloadFailed(),
                          style: TextStyle(
                            color: model.failure == 'cancelled'
                                ? c.onSurfaceVariant
                                : c.error,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                      const SizedBox(height: 22),
                      SizedBox(
                        width: double.infinity,
                        child: model.busy
                            ? OutlinedButton(
                                onPressed: model.removing ? null : model.cancel,
                                child: Text(s.mobileCancelDownload()),
                              )
                            : model.installed
                            ? OutlinedButton(
                                key: const ValueKey('speech-model-remove'),
                                onPressed: model.remove,
                                child: Text(s.mobileModelRemove()),
                              )
                            : FilledButton.icon(
                                key: const ValueKey('speech-model-install'),
                                onPressed: model.install,
                                icon: const Icon(
                                  Icons.download_rounded,
                                  size: 18,
                                ),
                                label: Text(s.mobileInstallModel()),
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

final class _StoreProviderPage extends StatefulWidget {
  const _StoreProviderPage({this.providers});
  final McpRegistryProviders? providers;
  @override
  State<_StoreProviderPage> createState() => _StoreProviderPageState();
}

final class _StoreProviderPageState extends State<_StoreProviderPage> {
  final input = TextEditingController();
  bool busy = false;
  String? failure;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final providers = widget.providers;
    return MobileSettingsPage(
      title: s.mobileStoreProviderTitle(),
      children: [
        Text(
          s.mobileStoreProviderDescription(),
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        if (providers != null)
          SettingsGroup(
            children: [
              for (final uri in providers.origins)
                SettingsRow(
                  title: uri.host,
                  subtitle: uri.toString(),
                  trailing: providers.selected == uri
                      ? Icon(
                          Icons.check_rounded,
                          color: Theme.of(context).colorScheme.primary,
                        )
                      : null,
                  onTap: busy ? null : () => _select(uri.toString()),
                ),
            ],
          ),
        const SizedBox(height: 28),
        Text(
          s.marketRegistryAddress(),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: input,
          enabled: !busy && providers != null,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(
            hintText: 'https://',
            border: OutlineInputBorder(),
          ),
        ),
        if (failure != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              failure!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 13,
              ),
            ),
          ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: busy || providers == null
              ? null
              : () => _select(input.text),
          child: Text(s.mobileSave()),
        ),
      ],
    );
  }

  Future<void> _select(String value) async {
    setState(() {
      busy = true;
      failure = null;
    });
    try {
      await widget.providers!.select(value);
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) {
        setState(() => failure = stringsOf(context).mobileInvalidProvider());
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
}

final class _MobileAboutPage extends StatefulWidget {
  const _MobileAboutPage({required this.package, this.gate});
  final TaskConversationGate? gate;
  @override
  State<_MobileAboutPage> createState() => _AboutState();
  final Future<PackageInfo> package;
}

class _AboutState extends State<_MobileAboutPage> {
  final Stopwatch timer = Stopwatch();
  int taps = 0;
  void tap() {
    final gate = widget.gate;
    if (!developerConfigBuild || gate == null || gate.closed || gate.unlocked) {
      return;
    }
    if (timer.elapsedMilliseconds > 900) taps = 0;
    timer
      ..reset()
      ..start();
    if (++taps == 5) setState(() => gate.unlocked = true);
  }

  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final config = RuntimeConfigScope.maybeOf(context);
    final filing = config?.appFilingNumber;
    final locale = Localizations.localeOf(context).toLanguageTag();
    return MobileSettingsPage(
      title: s.mobileAboutOpenmuse86b0c36e(),
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: GestureDetector(
            onTap: developerConfigBuild && widget.gate != null ? tap : null,
            child: const Text(
              'OpenMuse',
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w600,
                letterSpacing: -.6,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        FutureBuilder<PackageInfo>(
          future: widget.package,
          builder: (_, result) => Text(
            '${s.mobileVersion()} ${_version(result.data)}',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 13,
            ),
          ),
        ),
        const SizedBox(height: 18),
        if (filing != null)
          Text(
            s.mobileFilingNumber(number: filing),
            key: const ValueKey('app-filing-number'),
          ),
        const SizedBox(height: 28),
        SettingsGroup(
          children: [
            SettingsRow(
              title: s.mobilePrivacyPolicy9233e2fb(),
              icon: Icons.privacy_tip_outlined,
              onTap: config == null
                  ? null
                  : () => _openExternal(
                      context,
                      config.linkUri(LinkId.privacy, locale: locale),
                    ),
            ),
            SettingsRow(
              title: s.mobileTermsOfServiceEd11dce1(),
              icon: Icons.description_outlined,
              onTap: config == null
                  ? null
                  : () => _openExternal(
                      context,
                      config.linkUri(LinkId.terms, locale: locale),
                    ),
            ),
            SettingsRow(
              title: s.mobileContactSupportE159c0ac(),
              icon: Icons.mail_outline,
              subtitle: config?.supportEmail,
              onTap: config == null
                  ? null
                  : () => _openExternal(context, config.supportUri),
            ),
            SettingsRow(
              title: s.mobileAccountDeletionInformation85b039b1(),
              icon: Icons.person_remove_outlined,
              onTap: config == null
                  ? null
                  : () => _openExternal(
                      context,
                      config.linkUri(LinkId.accountDeletion, locale: locale),
                    ),
            ),
            if (developerConfigBuild &&
                widget.gate?.unlocked == true &&
                widget.gate?.closed == false)
              SettingsRow(
                icon: Icons.developer_mode_outlined,
                title: developerLabel(context),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DeveloperConfigPage(widget.gate!),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

final class _GeneralSettingsPage extends StatefulWidget {
  const _GeneralSettingsPage({
    required this.themeMode,
    required this.onThemeMode,
  });
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeMode;
  @override
  State<_GeneralSettingsPage> createState() => _GeneralSettingsState();
}

final class _GeneralSettingsState extends State<_GeneralSettingsPage> {
  late ThemeMode mode = widget.themeMode;
  @override
  Widget build(BuildContext context) {
    final s = stringsOf(context);
    final locale = OpenMuseLocaleScope.maybeOf(context);
    final labels = {
      ThemeMode.light: s.mobileLight3f812d90(),
      ThemeMode.dark: s.mobileDark30112ded(),
      ThemeMode.system: s.mobileSystem9a0c51db(),
    };
    return MobileSettingsPage(
      title: s.commonSettings(),
      children: [
        _SectionCaption(s.mobilePreferences()),
        SettingsGroup(
          children: [
            SettingsRow(
              key: const ValueKey('my-language'),
              icon: Icons.language_outlined,
              title: s.mobileLanguageA8ae4ccd(),
              value: locale?.followsSystem == true
                  ? s.commonFollowSystem()
                  : OpenMuseCatalog.builtIn
                        .option(locale?.tag ?? s.locale)
                        .label,
              onTap: locale == null
                  ? null
                  : () => Navigator.of(context).push<void>(
                      MaterialPageRoute(builder: (_) => const _LanguagePage()),
                    ),
            ),

            SettingsRow(
              key: const ValueKey('my-theme-mode'),
              title: s.mobileAppearance76acb029(),
              value: labels[mode],
              icon: Icons.contrast,
              onTap: () async {
                final next = await showModalBottomSheet<ThemeMode>(
                  context: context,
                  showDragHandle: true,
                  builder: (ctx) => SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final choice in ThemeMode.values)
                          ListTile(
                            title: Text(labels[choice]!),
                            trailing: choice == mode
                                ? const Icon(Icons.check)
                                : null,
                            onTap: () => Navigator.pop(ctx, choice),
                          ),
                      ],
                    ),
                  ),
                );
                if (next == null || !mounted) return;
                setState(() => mode = next);
                widget.onThemeMode(next);
              },
            ),
          ],
        ),
        _SectionCaption(s.mobileConnectionSupport()),
        SettingsGroup(
          children: [
            SettingsRow(
              key: const ValueKey('settings-service-connections'),
              icon: Icons.cloud_outlined,
              title: s.commonServiceConnections(),
              subtitle: s.mobileConnectionSummary(),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => const OpenMuseServiceConnectionsPage(),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          s.mobileConfigMaintenance(),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
