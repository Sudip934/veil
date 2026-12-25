import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../widgets/common_widgets.dart';
import 'dm_chat_screen.dart';

/// User Profile screen:
/// - Display name + @username in semantic green
/// - Green Message action tile + Save/Remove contact tile
/// - Conversation stats (message count + encryption protocol)
/// - Per-user notification mute timer (1h, 3h, 6h, 12h, 1d, Until I unmute)
/// - Top-down vertical scroll-unroll Safety Key
class UserProfileScreen extends ConsumerStatefulWidget {
  const UserProfileScreen({
    super.key,
    required this.user,
    this.fromChat = false,
    this.heroTag,
  });

  final UserProfile user;
  final bool fromChat;
  final Object? heroTag;

  @override
  ConsumerState<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends ConsumerState<UserProfileScreen>
    with SingleTickerProviderStateMixin {
  bool _savingContact = false;
  bool _openingChat = false;
  bool _keyRevealed = false;
  bool _keyVerified = false;
  bool _blocked = false;
  bool _togglingBlock = false;
  String? _conversationId;
  int _messageCount = 0;
  DateTime? _mutedUntil;
  int _disappearingSeconds = 0;

  late final AnimationController _scrollController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );
  late final Animation<double> _scrollAnimation = CurvedAnimation(
    parent: _scrollController,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_loadStats());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadStats() async {
    final service = ref.read(appServiceProvider);
    final stats = await service.getPeerStats(widget.user.userId);
    final verified = await service.isSafetyKeyVerified(
      widget.user.userId,
      widget.user.publicKey,
    );
    var blocked = false;
    try {
      blocked = await service.isUserBlocked(widget.user.userId);
    } catch (_) {}
    var disappear = 0;
    if (stats.conversationId != null) {
      disappear = await service.getDisappearingSeconds(stats.conversationId!);
    }
    if (mounted) {
      setState(() {
        _conversationId = stats.conversationId;
        _messageCount = stats.messageCount;
        _mutedUntil = stats.mutedUntil;
        _disappearingSeconds = disappear;
        _keyVerified = verified;
        _blocked = blocked;
      });
    }
  }

  Future<void> _toggleBlock() async {
    if (_togglingBlock) return;
    final willBlock = !_blocked;
    final confirmed = await showVeilConfirmSheet(
      context,
      title: willBlock
          ? 'Block ${widget.user.effectiveName}?'
          : 'Unblock ${widget.user.effectiveName}?',
      message: willBlock
          ? 'They will no longer be able to send you messages or wakeup notifications.'
          : 'They will be able to message you again.',
      confirmLabel: willBlock ? 'Block' : 'Unblock',
      destructive: willBlock,
    );
    if (!confirmed || !mounted) return;
    setState(() => _togglingBlock = true);
    try {
      final service = ref.read(appServiceProvider);
      if (willBlock) {
        await service.blockUser(widget.user.userId);
      } else {
        await service.unblockUser(widget.user.userId);
      }
      if (mounted) {
        setState(() => _blocked = willBlock);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              willBlock
                  ? 'Blocked ${widget.user.effectiveName}'
                  : 'Unblocked ${widget.user.effectiveName}',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userFacingError(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _togglingBlock = false);
    }
  }

  Future<void> _reportUser() async {
    final colors = context.veil;
    const reasons = ['Spam', 'Harassment', 'Impersonation', 'Scam', 'Other'];
    final reason = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Container(
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(24),
            ),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: colors.muted.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Report ${widget.user.effectiveName}',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  'Select a reason. Your report is confidential and never exposes your private messages.',
                  style: Theme.of(
                    ctx,
                  ).textTheme.bodySmall?.copyWith(color: colors.muted),
                ),
                const SizedBox(height: 12),
                for (final r in reasons)
                  VeilTap(
                    label: r,
                    onTap: () => Navigator.of(ctx).pop(r),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 13,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            PhosphorIconsRegular.flag,
                            size: 18,
                            color: colors.danger,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              r,
                              style: Theme.of(ctx).textTheme.titleSmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (reason == null || !mounted) return;
    try {
      await ref
          .read(appServiceProvider)
          .reportUser(reportedUserId: widget.user.userId, reason: reason);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Reported ${widget.user.effectiveName}')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userFacingError(error))),
        );
      }
    }
  }

  String _disappearingLabel() {
    return switch (_disappearingSeconds) {
      0 => 'Off',
      300 => '5 minutes',
      3600 => '1 hour',
      86400 => '24 hours',
      604800 => '7 days',
      _ => '${_disappearingSeconds}s',
    };
  }

  Future<void> _pickDisappearing() async {
    var convId = _conversationId;
    if (convId == null) {
      try {
        final conv = await ref
            .read(appServiceProvider)
            .openOrCreateDm(widget.user);
        convId = conv.id;
        if (mounted) setState(() => _conversationId = convId);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(userFacingError(error))),
          );
        }
        return;
      }
    }
    if (!mounted) return;
    final colors = context.veil;
    const options = <(String, int)>[
      ('Off', 0),
      ('5 minutes', 300),
      ('1 hour', 3600),
      ('24 hours', 86400),
      ('7 days', 604800),
    ];
    final chosen = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Container(
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(24),
            ),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: colors.muted.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Disappearing messages',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  'New messages in this chat will automatically delete after the chosen timer.',
                  style: Theme.of(
                    ctx,
                  ).textTheme.bodySmall?.copyWith(color: colors.muted),
                ),
                const SizedBox(height: 12),
                for (final (label, secs) in options)
                  VeilTap(
                    label: label,
                    onTap: () => Navigator.of(ctx).pop(secs),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 13,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            PhosphorIconsRegular.timer,
                            size: 18,
                            color: _disappearingSeconds == secs
                                ? colors.accent
                                : colors.muted,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              label,
                              style: Theme.of(ctx).textTheme.titleSmall,
                            ),
                          ),
                          if (_disappearingSeconds == secs)
                            Icon(
                              PhosphorIconsFill.checkCircle,
                              size: 18,
                              color: colors.accent,
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    await ref.read(appServiceProvider).setDisappearingSeconds(convId, chosen);
    if (mounted) {
      setState(() => _disappearingSeconds = chosen);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            chosen == 0
                ? 'Disappearing messages turned off'
                : 'Disappearing timer set to ${_disappearingLabel()}',
          ),
        ),
      );
    }
  }

  void _toggleSafetyKey() {
    setState(() => _keyRevealed = !_keyRevealed);
    if (_keyRevealed) {
      _scrollController.forward();
    } else {
      _scrollController.reverse();
    }
  }

  bool get _isMuted =>
      _mutedUntil != null && _mutedUntil!.isAfter(DateTime.now().toUtc());

  String _muteLabel() {
    if (!_isMuted) return 'Notifications on';
    final until = _mutedUntil!;
    if (until.year >= 2090) return 'Muted until you unmute';
    final diff = until.difference(DateTime.now().toUtc());
    if (diff.inHours >= 24) return 'Muted for ${diff.inDays}d';
    if (diff.inHours >= 1) return 'Muted for ${diff.inHours}h';
    final mins = diff.inMinutes.clamp(1, 59);
    return 'Muted for ${mins}m';
  }

  Future<void> _pickMute() async {
    var convId = _conversationId;
    if (convId == null) {
      try {
        final conv = await ref
            .read(appServiceProvider)
            .openOrCreateDm(widget.user);
        convId = conv.id;
        if (mounted) setState(() => _conversationId = convId);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(userFacingError(error))),
          );
        }
        return;
      }
    }
    if (!mounted) return;
    final choice = await showVeilMuteSheet(
      context,
      currentlyMuted: _isMuted,
      title: 'Mute ${widget.user.effectiveName}',
    );
    if (choice == null || !mounted) return;
    await ref
        .read(dmConversationsProvider.notifier)
        .setMute(convId, choice.until);
    if (mounted) {
      setState(() => _mutedUntil = choice.until);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            choice.until == null
                ? 'Notifications unmuted'
                : 'Notifications muted',
          ),
        ),
      );
    }
  }

  Future<void> _toggleContact(bool isSaved) async {
    if (_savingContact) return;
    setState(() => _savingContact = true);
    try {
      if (isSaved) {
        await ref
            .read(contactsProvider.notifier)
            .removeOptimistic(widget.user.userId);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Removed ${widget.user.effectiveName}')),
          );
        }
      } else {
        await ref.read(contactsProvider.notifier).addOptimistic(widget.user);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Saved ${widget.user.effectiveName}')),
          );
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userFacingError(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _savingContact = false);
    }
  }

  Future<void> _openChat() async {
    if (widget.fromChat) {
      Navigator.of(context).pop();
      return;
    }
    if (_openingChat) return;
    setState(() => _openingChat = true);
    try {
      final conv = await ref
          .read(appServiceProvider)
          .openOrCreateDm(widget.user);
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        VeilPageRoute<void>(
          builder: (_) => DmChatScreen(conversation: conv),
        ),
      );
      if (mounted) {
        unawaited(ref.read(dmConversationsProvider.notifier).load());
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(userFacingError(error))),
        );
      }
    } finally {
      if (mounted) setState(() => _openingChat = false);
    }
  }

  String _formatFingerprint(String key) {
    if (key.isEmpty) return 'Not initialized yet';
    return [
      for (var i = 0; i < key.length; i += 8)
        key.substring(i, i + 8 > key.length ? key.length : i + 8),
    ].join('  ');
  }

  Future<void> _copyKey() async {
    final key = widget.user.publicKey;
    if (key.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: key));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Safety key copied')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final contacts =
        ref.watch(contactsProvider).asData?.value ?? const <UserProfile>[];
    final isSaved = contacts.any((c) => c.userId == widget.user.userId);
    final formattedKey = _formatFingerprint(widget.user.publicKey);
    final hasKey = widget.user.publicKey.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        leading: VeilIconButton(
          icon: PhosphorIconsRegular.arrowLeft,
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
              children: [
                Center(
                  child: VeilAvatar(
                    name: widget.user.effectiveName,
                    radius: 46,
                    heroTag: widget.heroTag,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  widget.user.effectiveName,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 3),
                Text(
                  widget.user.handle,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: _ActionTile(
                        icon: PhosphorIconsRegular.chatCircleText,
                        label: 'Message',
                        greenPrimary: true,
                        busy: _openingChat,
                        onTap: _openChat,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _ActionTile(
                        icon: isSaved
                            ? PhosphorIconsRegular.userMinus
                            : PhosphorIconsRegular.userPlus,
                        label: isSaved ? 'Remove' : 'Add contact',
                        accentIcon: !isSaved,
                        danger: isSaved,
                        busy: _savingContact,
                        onTap: () => _toggleContact(isSaved),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                VeilGroupedCard(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _StatColumn(
                              label: 'Messages',
                              value: '$_messageCount',
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 28,
                            color: colors.border.withValues(alpha: 0.7),
                          ),
                          const Expanded(
                            child: _StatColumn(
                              label: 'Encryption',
                              value: 'OpenMLS',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                VeilGroupedCard(
                  children: [
                    VeilTap(
                      label: 'Notifications',
                      onTap: _pickMute,
                      borderRadius: BorderRadius.zero,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _isMuted
                                  ? PhosphorIconsRegular.bellSlash
                                  : PhosphorIconsRegular.bell,
                              size: 20,
                              color: _isMuted
                                  ? colors.muted
                                  : colors.foreground,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Notifications',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleSmall,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _muteLabel(),
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: colors.muted),
                                  ),
                                ],
                              ),
                            ),
                            VeilIcon(
                              icon: PhosphorIconsRegular.caretRight,
                              color: colors.muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                    VeilTap(
                      label: 'Disappearing messages',
                      onTap: _pickDisappearing,
                      borderRadius: BorderRadius.zero,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              PhosphorIconsRegular.timer,
                              size: 20,
                              color: _disappearingSeconds > 0
                                  ? colors.accent
                                  : colors.foreground,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Disappearing messages',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleSmall,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _disappearingLabel(),
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: colors.muted),
                                  ),
                                ],
                              ),
                            ),
                            VeilIcon(
                              icon: PhosphorIconsRegular.caretRight,
                              color: colors.muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                    VeilTap(
                      label: _keyRevealed
                          ? 'Hide safety key'
                          : 'Reveal safety key',
                      onTap: _toggleSafetyKey,
                      borderRadius: BorderRadius.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  _keyVerified
                                      ? PhosphorIconsFill.shieldCheck
                                      : PhosphorIconsRegular.lockKey,
                                  size: 20,
                                  color: colors.accent,
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            'Safety key',
                                            style: Theme.of(
                                              context,
                                            ).textTheme.titleSmall,
                                          ),
                                          if (_keyVerified) ...[
                                            const SizedBox(width: 8),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 7,
                                                    vertical: 2,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: colors.accent
                                                    .withValues(alpha: 0.14),
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              child: Text(
                                                'Verified',
                                                style: TextStyle(
                                                  color: colors.accent,
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _keyRevealed
                                            ? 'Tap to hide'
                                            : _keyVerified
                                            ? 'Verified in person via QR'
                                            : 'Tap to reveal encryption key',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(
                                              color: colors.muted,
                                              fontSize: 12,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  _keyRevealed
                                      ? PhosphorIconsRegular.caretUp
                                      : PhosphorIconsRegular.caretDown,
                                  size: 18,
                                  color: colors.muted,
                                ),
                              ],
                            ),
                            ClipRect(
                              child: SizeTransition(
                                sizeFactor: _scrollAnimation,
                                axis: Axis.vertical,
                                alignment: Alignment.topCenter,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const SizedBox(height: 14),
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: colors.background,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        formattedKey,
                                        style: TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 12.5,
                                          height: 1.55,
                                          color: colors.foreground,
                                        ),
                                      ),
                                    ),
                                    if (hasKey) ...[
                                      const SizedBox(height: 10),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            'Verified on-device key',
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall
                                                ?.copyWith(
                                                  color: colors.muted,
                                                  fontSize: 11.5,
                                                ),
                                          ),
                                          VeilTap(
                                            label: 'Copy key',
                                            onTap: _copyKey,
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    PhosphorIconsRegular.copy,
                                                    size: 14,
                                                    color: colors.foreground,
                                                  ),
                                                  const SizedBox(width: 5),
                                                  Text(
                                                    'Copy',
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .labelMedium
                                                        ?.copyWith(
                                                          color:
                                                              colors.foreground,
                                                          letterSpacing: 0,
                                                          fontSize: 12,
                                                        ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                VeilGroupedCard(
                  children: [
                    VeilTap(
                      label: _blocked ? 'Unblock user' : 'Block user',
                      onTap: _togglingBlock ? null : _toggleBlock,
                      borderRadius: BorderRadius.zero,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              PhosphorIconsRegular.prohibit,
                              size: 20,
                              color: colors.danger,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(
                                _blocked
                                    ? 'Unblock ${widget.user.effectiveName}'
                                    : 'Block ${widget.user.effectiveName}',
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(color: colors.danger),
                              ),
                            ),
                            if (_togglingBlock) const VeilSpinner(size: 16),
                          ],
                        ),
                      ),
                    ),
                    VeilTap(
                      label: 'Report user',
                      onTap: _reportUser,
                      borderRadius: BorderRadius.zero,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              PhosphorIconsRegular.flag,
                              size: 20,
                              color: colors.danger,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(
                                'Report ${widget.user.effectiveName}',
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(color: colors.danger),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatColumn extends StatelessWidget {
  const _StatColumn({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colors.muted,
            fontSize: 11.5,
          ),
        ),
      ],
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.greenPrimary = false,
    this.accentIcon = false,
    this.danger = false,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool greenPrimary;
  final bool accentIcon;
  final bool danger;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final bg = greenPrimary ? colors.accent : colors.surface;
    final fg = greenPrimary
        ? colors.onAccent
        : danger
        ? colors.danger
        : colors.foreground;
    final iconColor = accentIcon ? colors.accent : fg;

    return VeilTap(
      label: label,
      onTap: busy ? null : onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: 68,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
        ),
        child: busy
            ? Center(child: VeilSpinner(size: 18, color: fg))
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 22, color: iconColor),
                  const SizedBox(height: 5),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: fg,
                      letterSpacing: 0.1,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
