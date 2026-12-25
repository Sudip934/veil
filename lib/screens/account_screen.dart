import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../services/account_lifecycle.dart';
import '../widgets/common_widgets.dart';
import 'account_entry_screen.dart';
import 'settings_screen.dart';
import 'username_screen.dart';

class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});
  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _enter() async {
    var authenticated = false;
    await Navigator.of(context).push(
      VeilPageRoute<void>(
        builder: (_) => AccountEntryScreen(
          allowBack: true,
          onAuthenticated: () async {
            await completeAccountAuthentication(ref);
            authenticated = true;
            if (mounted) {
              Navigator.of(context).popUntil((route) => route.isFirst);
            }
          },
        ),
      ),
    );
    if (mounted && !authenticated) {
      await ref.read(appServiceProvider).reloadAccount();
      setState(() {});
    }
  }

  Future<void> _signOut() async {
    final confirmed = await showVeilConfirmSheet(
      context,
      title: 'Sign out of Veil?',
      message:
          'Make sure your 24-word recovery passphrase is saved offline before signing out.',
      confirmLabel: 'Sign out',
      icon: PhosphorIconsRegular.signOut,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await prepareAccountAuthentication(ref);
      await ref.read(appServiceProvider).accounts.signOut();
      await completeAccountAuthentication(ref);
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (error) {
      if (mounted) setState(() => _error = userFacingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final service = ref.read(appServiceProvider);
    final profile = service.myProfile;
    final username = profile?.username ?? service.nickname;
    final displayName = profile?.effectiveName ?? username;
    final freeChange = profile?.freeUsernameChangeAvailable ?? false;

    return SettingsPage(
      title: 'Account',
      children: [
        if (username.isNotEmpty) ...[
          Center(child: VeilAvatar(name: displayName, radius: 38)),
          const SizedBox(height: 12),
          Text(
            displayName,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 2),
          Text(
            '@$username',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: colors.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 22),
        ],
        VeilGroupedCard(
          children: [
            SettingsRow(
              icon: PhosphorIconsRegular.user,
              title: 'Profile & username',
              subtitle: username.isEmpty
                  ? 'Not configured'
                  : freeChange
                  ? '@$username · instant change ready'
                  : '@$username · name editable anytime',
              onTap: _busy
                  ? null
                  : () async {
                      await Navigator.of(context).push(
                        VeilPageRoute<void>(
                          builder: (_) => UsernameScreen(
                            initialUsername: username,
                            initialDisplayName: profile?.displayName ?? '',
                            nextAllowedChangeAt: profile?.nextUsernameChangeAt,
                            freeChangeAvailable: freeChange,
                            allowBack: true,
                            onSaved: (_) async {
                              ref.invalidate(bootstrapProvider);
                              if (mounted) Navigator.of(this.context).pop();
                            },
                          ),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
            ),
            if (service.hasAccount)
              SettingsRow(
                icon: PhosphorIconsRegular.key,
                title: 'Recovery passphrase',
                subtitle: 'View and back up your 24 words',
                onTap: _busy
                    ? null
                    : () => Navigator.of(context).push(
                        VeilPageRoute<void>(
                          builder: (_) => const _BackupPhraseScreen(),
                        ),
                      ),
              ),
            if (!service.hasAccount)
              SettingsRow(
                icon: PhosphorIconsRegular.key,
                title: 'Sign in with passphrase',
                onTap: _busy ? null : _enter,
              ),
          ],
        ),
        if (service.hasAccount) ...[
          const SizedBox(height: 24),
          VeilButton(
            label: 'Sign out',
            secondary: true,
            busy: _busy,
            onPressed: _signOut,
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          StatusNotice(message: _error!, isError: true),
        ],
      ],
    );
  }
}

class _BackupPhraseScreen extends ConsumerStatefulWidget {
  const _BackupPhraseScreen();

  @override
  ConsumerState<_BackupPhraseScreen> createState() =>
      _BackupPhraseScreenState();
}

class _BackupPhraseScreenState extends ConsumerState<_BackupPhraseScreen> {
  String? _phrase;
  bool _loading = true;
  bool _revealed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final stored = await ref.read(appServiceProvider).readRecoveryPhrase();
    if (mounted) {
      setState(() {
        _phrase = stored;
        _loading = false;
      });
    }
  }

  Future<void> _copy() async {
    if (_phrase == null) return;
    await Clipboard.setData(ClipboardData(text: _phrase!));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Recovery passphrase copied')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final words =
        _phrase?.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList() ??
        const <String>[];

    return SettingsPage(
      title: 'Recovery passphrase',
      children: [
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: VeilSpinner()),
          )
        else if (words.isEmpty)
          VeilGroupedCard(
            padding: const EdgeInsets.all(18),
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        PhosphorIconsRegular.lockKey,
                        size: 20,
                        color: colors.accent,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Not stored on this session',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Veil is zero-knowledge and never stores your 24-word passphrase on any server. Accounts created or signed in on this version automatically cache an encrypted copy inside this device’s secure vault so you can view it anytime.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.muted,
                      height: 1.55,
                    ),
                  ),
                ],
              ),
            ],
          )
        else ...[
          VeilGroupedCard(
            padding: const EdgeInsets.all(16),
            children: [
              if (!_revealed)
                VeilTap(
                  label: 'Reveal recovery passphrase',
                  onTap: () => setState(() => _revealed = true),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      children: [
                        Icon(
                          PhosphorIconsRegular.eye,
                          size: 28,
                          color: colors.foreground,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Tap to reveal recovery phrase',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Ensure your screen is private before viewing.',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.muted),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Column(
                  children: [
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: words.length,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 3.4,
                          ),
                      itemBuilder: (context, i) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: colors.background,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        alignment: Alignment.centerLeft,
                        child: Row(
                          children: [
                            SizedBox(
                              width: 24,
                              child: Text(
                                '${i + 1}.',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: colors.muted,
                                      fontSize: 12,
                                    ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                words[i],
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodyMedium
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: VeilButton(
                            label: 'Hide',
                            secondary: true,
                            onPressed: () => setState(() => _revealed = false),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: VeilButton(
                            label: 'Copy phrase',
                            onPressed: _copy,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'Stored exclusively inside this device’s encrypted vault and never transmitted to any server. Keep an offline copy — anyone with these 24 words can access your account.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colors.muted,
                height: 1.55,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
