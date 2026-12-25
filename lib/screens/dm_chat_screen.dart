import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:record/record.dart';

import '../providers.dart';
import '../widgets/common_widgets.dart';
import 'user_profile_screen.dart';

class DmChatScreen extends ConsumerStatefulWidget {
  const DmChatScreen({super.key, required this.conversation});

  final DmConversation conversation;

  @override
  ConsumerState<DmChatScreen> createState() => _DmChatScreenState();
}

class _DmChatScreenState extends ConsumerState<DmChatScreen>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  final _searchInput = TextEditingController();
  final _searchFocus = FocusNode();
  final _recorder = AudioRecorder();
  final Map<String, GlobalKey> _messageKeys = {};

  Timer? _typingIdleTimer;
  Timer? _highlightTimer;
  Timer? _recordTimer;

  bool _sending = false;
  bool _hasInputText = false;
  bool _searchMode = false;
  int _activeMatchIdx = 0;
  String? _highlightedMessageId;
  String? _composerError;
  int _lastCount = 0;
  ChatMessage? _replyingTo;
  final Set<String> _selectedMessageIds = {};

  // Voice note recording state (24 kbps AAC-LC .m4a, max 10 minutes)
  static const int _maxVoiceSeconds = 600;
  bool _recording = false;
  bool _recordCanceled = false;
  int _recordSeconds = 0;
  DateTime? _recordStartedAt;
  String? _recordTempPath;

  bool get _selectingMessages => _selectedMessageIds.isNotEmpty;

  String get _avatarHeroTag => 'avatar_dm_${widget.conversation.peer.userId}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() async {
      try {
        await ref.read(appServiceProvider).connectDm(widget.conversation);
        unawaited(ref.read(dmConversationsProvider.notifier).load());
      } catch (error) {
        if (mounted) {
          setState(() => _composerError = userFacingError(error));
        }
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    ref.read(appServiceProvider).setDmAppActive(active);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _typingIdleTimer?.cancel();
    _highlightTimer?.cancel();
    _recordTimer?.cancel();
    unawaited(_recorder.dispose());
    _input.dispose();
    _inputFocus.dispose();
    _searchInput.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    unawaited(
      ref.read(appServiceProvider).disconnect().catchError((Object _) {}),
    );
    super.dispose();
  }

  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _onComposerChanged(String value) {
    final service = ref.read(appServiceProvider);
    final hasText = value.trim().isNotEmpty;
    if (hasText != _hasInputText) {
      setState(() => _hasInputText = hasText);
    }
    _typingIdleTimer?.cancel();
    if (hasText) {
      service.sendDmTyping(true);
      _typingIdleTimer = Timer(const Duration(milliseconds: 2400), () {
        service.sendDmTyping(false);
      });
    } else {
      service.sendDmTyping(false);
    }
  }

  GlobalKey _keyForMessage(String id) =>
      _messageKeys.putIfAbsent(id, () => GlobalKey());

  void _jumpToMessage(String messageId) {
    final key = _messageKeys[messageId];
    final ctx = key?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
        alignment: 0.42,
      );
    }
    _highlightTimer?.cancel();
    setState(() => _highlightedMessageId = messageId);
    _highlightTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _highlightedMessageId = null);
    });
  }

  List<ChatMessage> _searchMatches(List<ChatMessage> messages) {
    final q = _searchInput.text.trim().toLowerCase();
    if (!_searchMode || q.isEmpty) return const [];
    return messages
        .where((m) => !m.isSystem && m.text.toLowerCase().contains(q))
        .toList();
  }

  void _stepSearchMatch(List<ChatMessage> matches, int delta) {
    if (matches.isEmpty) return;
    final next = (_activeMatchIdx + delta) % matches.length;
    final safe = next < 0 ? matches.length - 1 : next;
    setState(() => _activeMatchIdx = safe);
    _jumpToMessage(matches[safe].id);
  }

  Future<void> _startVoiceRecord() async {
    if (_recording || _sending) return;
    final hasPerm = await _recorder.hasPermission();
    if (!hasPerm) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Microphone permission is required for voice notes.'),
          ),
        );
      }
      return;
    }
    final tempDir = await getTemporaryDirectory();
    final path = p.join(
      tempDir.path,
      'veil_voice_${DateTime.now().millisecondsSinceEpoch}.m4a',
    );
    HapticFeedback.mediumImpact();
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 24000,
        sampleRate: 24000,
        numChannels: 1,
        autoGain: true,
        echoCancel: true,
        noiseSuppress: true,
      ),
      path: path,
    );
    _recordStartedAt = DateTime.now();
    _recordTempPath = path;
    _recordCanceled = false;
    setState(() {
      _recording = true;
      _recordSeconds = 0;
      _composerError = null;
    });
    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_recording) return;
      final nextSec = _recordSeconds + 1;
      if (nextSec >= _maxVoiceSeconds) {
        unawaited(_finishVoiceRecord(cancel: false));
      } else {
        setState(() => _recordSeconds = nextSec);
      }
    });
  }

  Future<void> _finishVoiceRecord({required bool cancel}) async {
    if (!_recording) return;
    _recordTimer?.cancel();
    final startedAt = _recordStartedAt;
    final tempPath = _recordTempPath;
    setState(() {
      _recording = false;
      _recordSeconds = 0;
    });
    String? recordedPath;
    try {
      recordedPath = await _recorder.stop();
    } catch (_) {}

    final filePath = recordedPath ?? tempPath;
    final durationMs = startedAt == null
        ? 0
        : DateTime.now().difference(startedAt).inMilliseconds;

    if (cancel || _recordCanceled || filePath == null) {
      if (filePath != null) {
        try {
          await File(filePath).delete();
        } catch (_) {}
      }
      return;
    }

    if (durationMs < 600) {
      try {
        await File(filePath).delete();
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Hold the microphone button to record a voice note'),
          ),
        );
      }
      return;
    }

    final replyTarget = _replyingTo;
    setState(() {
      _sending = true;
      _replyingTo = null;
      _composerError = null;
    });
    try {
      final file = File(filePath);
      final bytes = await file.readAsBytes();
      // Immediately wipe temporary plaintext audio after reading into memory.
      try {
        await file.delete();
      } catch (_) {}

      await ref
          .read(appServiceProvider)
          .sendEncryptedVoiceNote(
            conversationId: widget.conversation.id,
            audioBytes: bytes,
            durationMs: durationMs.clamp(600, _maxVoiceSeconds * 1000),
            replyTo: replyTarget,
          );
      unawaited(ref.read(dmConversationsProvider.notifier).load());
    } catch (error) {
      if (mounted) {
        setState(() => _composerError = userFacingError(error));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _openPeerProfile() {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).push(
      VeilPageRoute<void>(
        builder: (_) => UserProfileScreen(
          user: widget.conversation.peer,
          fromChat: true,
          heroTag: _avatarHeroTag,
        ),
      ),
    );
  }

  void _startReply(ChatMessage msg) {
    setState(() => _replyingTo = msg);
    _inputFocus.requestFocus();
  }

  void _toggleSelectMessage(String id) {
    setState(() {
      if (!_selectedMessageIds.remove(id)) {
        _selectedMessageIds.add(id);
      }
    });
  }

  Future<void> _confirmDeleteSelectedMessages(
    List<ChatMessage> allMessages,
  ) async {
    final ids = _selectedMessageIds.toList();
    if (ids.isEmpty) return;
    final selected = allMessages
        .where((m) => _selectedMessageIds.contains(m.id))
        .toList();
    final canDeleteForEveryone =
        selected.isNotEmpty && selected.every((m) => m.isMine);
    final count = ids.length;
    final colors = context.veil;

    final choice = await showModalBottomSheet<String>(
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
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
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
                const SizedBox(height: 18),
                Text(
                  count == 1 ? 'Delete message?' : 'Delete $count messages?',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                Text(
                  canDeleteForEveryone
                      ? 'Choose whether to remove this for everyone in the chat or only on your device.'
                      : 'Messages sent by others can only be deleted from your device.',
                  style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                    color: colors.muted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 18),
                if (canDeleteForEveryone) ...[
                  VeilButton(
                    label: 'Delete for everyone',
                    destructive: true,
                    onPressed: () => Navigator.of(ctx).pop('everyone'),
                  ),
                  const SizedBox(height: 8),
                ],
                VeilButton(
                  label: 'Delete for me',
                  destructive: !canDeleteForEveryone,
                  secondary: canDeleteForEveryone,
                  onPressed: () => Navigator.of(ctx).pop('me'),
                ),
                const SizedBox(height: 8),
                VeilButton(
                  label: 'Cancel',
                  secondary: true,
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    setState(() => _selectedMessageIds.clear());
    if (choice == 'everyone') {
      await ref.read(appServiceProvider).deleteDmMessagesForEveryoneBatch(ids);
    } else if (choice == 'me') {
      await ref.read(appServiceProvider).deleteDmMessagesBatch(ids);
    }
  }

  Future<void> _showMessageMenu(ChatMessage msg) async {
    HapticFeedback.mediumImpact();
    final colors = context.veil;
    final myUserId = ref.read(appServiceProvider).myProfile?.userId;
    const quickEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
    final align = msg.isMine
        ? CrossAxisAlignment.end
        : CrossAxisAlignment.start;

    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Message actions',
      barrierColor: Colors.black.withValues(alpha: 0.28),
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (ctx, _, _) {
        return BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(ctx).pop(),
            child: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Material(
                    color: Colors.transparent,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: align,
                      children: [
                        // 1. TOP: Floating emoji reaction pill (one emoji per user)
                        GestureDetector(
                          onTap: () {},
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: colors.surface.withValues(alpha: 0.96),
                              borderRadius: BorderRadius.circular(30),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.14),
                                  blurRadius: 22,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final emoji in quickEmojis)
                                  Builder(
                                    builder: (_) {
                                      final isActive =
                                          myUserId != null &&
                                          (msg.reactions[emoji]?.contains(
                                                myUserId,
                                              ) ??
                                              false);
                                      return VeilTap(
                                        label: 'React $emoji',
                                        onTap: () {
                                          HapticFeedback.selectionClick();
                                          Navigator.of(ctx).pop();
                                          unawaited(
                                            ref
                                                .read(appServiceProvider)
                                                .toggleDmReaction(
                                                  msg.id,
                                                  emoji,
                                                ),
                                          );
                                        },
                                        borderRadius: BorderRadius.circular(20),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 5,
                                          ),
                                          decoration: isActive
                                              ? BoxDecoration(
                                                  color: colors.accent
                                                      .withValues(alpha: 0.16),
                                                  shape: BoxShape.circle,
                                                )
                                              : null,
                                          child: Text(
                                            emoji,
                                            style: const TextStyle(
                                              fontSize: 23,
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        // 2. MIDDLE: Highlighted selected message bubble
                        IgnorePointer(
                          child: _MessageBubble(
                            conversationId: widget.conversation.id,
                            message: msg,
                            timeLabel: _formatTime(msg.sentAt),
                            groupedWithPrev: false,
                            groupedWithNext: false,
                            onLongPress: () {},
                            onReactionTap: (_) {},
                          ),
                        ),
                        const SizedBox(height: 8),
                        // 3. BELOW: Floating action options card
                        GestureDetector(
                          onTap: () {},
                          child: Container(
                            width: 232,
                            decoration: BoxDecoration(
                              color: colors.surface.withValues(alpha: 0.96),
                              borderRadius: BorderRadius.circular(20),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.16),
                                  blurRadius: 26,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _PopupActionRow(
                                  icon: PhosphorIconsRegular.arrowBendUpLeft,
                                  label: 'Reply',
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    _startReply(msg);
                                  },
                                ),
                                if (msg.text.trim().isNotEmpty)
                                  _PopupActionRow(
                                    icon: PhosphorIconsRegular.copy,
                                    label: 'Copy',
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      Clipboard.setData(
                                        ClipboardData(text: msg.text),
                                      );
                                      if (mounted) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          const SnackBar(
                                            content: Text('Message copied'),
                                          ),
                                        );
                                      }
                                    },
                                  ),
                                _PopupActionRow(
                                  icon: PhosphorIconsRegular.pushPin,
                                  label: msg.pinned ? 'Unpin' : 'Pin',
                                  iconColor: colors.accent,
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    unawaited(
                                      ref
                                          .read(appServiceProvider)
                                          .toggleDmPinMessage(msg.id),
                                    );
                                  },
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 0.7,
                                  color: colors.border.withValues(alpha: 0.6),
                                ),
                                _PopupActionRow(
                                  icon: PhosphorIconsRegular.trash,
                                  label: 'Delete',
                                  danger: true,
                                  onTap: () {
                                    Navigator.of(ctx).pop();
                                    // Enter WhatsApp-style selection mode;
                                    // never delete without explicit confirmation.
                                    setState(() {
                                      _selectedMessageIds.add(msg.id);
                                    });
                                  },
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
            ),
          ),
        );
      },
      transitionBuilder: (_, anim, _, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutBack,
        );
        return FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.92, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  Future<void> _sendText() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    final replyTarget = _replyingTo;
    _typingIdleTimer?.cancel();
    ref.read(appServiceProvider).sendDmTyping(false);
    setState(() {
      _sending = true;
      _hasInputText = false;
      _composerError = null;
      _replyingTo = null;
    });
    _input.clear();
    try {
      await ref
          .read(appServiceProvider)
          .sendDmMessage(text: text, replyTo: replyTarget);
      unawaited(ref.read(dmConversationsProvider.notifier).load());
    } catch (error) {
      if (mounted) {
        _input.text = text;
        setState(() {
          _replyingTo = replyTarget;
          _composerError = userFacingError(error);
        });
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final min = local.minute.toString().padLeft(2, '0');
    final period = local.hour >= 12 ? 'PM' : 'AM';
    return '$hour12:$min $period';
  }

  bool _sameDay(DateTime a, DateTime b) {
    final la = a.toLocal();
    final lb = b.toLocal();
    return la.year == lb.year && la.month == lb.month && la.day == lb.day;
  }

  String _formatDayLabel(DateTime dt) {
    final local = dt.toLocal();
    final now = DateTime.now();
    if (_sameDay(local, now)) return 'Today';
    final yesterday = now.subtract(const Duration(days: 1));
    if (_sameDay(local, yesterday)) return 'Yesterday';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final month = months[local.month - 1];
    return local.year == now.year
        ? '$month ${local.day}'
        : '$month ${local.day}, ${local.year}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final peer = widget.conversation.peer;
    final state =
        ref.watch(chatStateProvider).asData?.value ?? const ChatRoomState();
    final messages = state.messages;
    if (messages.length != _lastCount) {
      _lastCount = messages.length;
      _scrollToBottom();
    }

    final matches = _searchMatches(messages);
    if (_activeMatchIdx >= matches.length && matches.isNotEmpty) {
      _activeMatchIdx = matches.length - 1;
    }

    return Scaffold(
      backgroundColor: colors.chatBackground,
      appBar: _selectingMessages
          ? AppBar(
              backgroundColor: colors.surface,
              surfaceTintColor: Colors.transparent,
              leadingWidth: 56,
              leading: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: VeilIconButton(
                  icon: PhosphorIconsRegular.x,
                  tooltip: 'Cancel selection',
                  onPressed: () =>
                      setState(() => _selectedMessageIds.clear()),
                ),
              ),
              title: Text(
                '${_selectedMessageIds.length} Selected',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            )
          : _searchMode
          ? AppBar(
              backgroundColor: colors.surface,
              surfaceTintColor: Colors.transparent,
              leadingWidth: 56,
              leading: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: VeilIconButton(
                  icon: PhosphorIconsRegular.arrowLeft,
                  tooltip: 'Close search',
                  onPressed: () {
                    _searchInput.clear();
                    setState(() {
                      _searchMode = false;
                      _activeMatchIdx = 0;
                    });
                  },
                ),
              ),
              title: TextField(
                controller: _searchInput,
                focusNode: _searchFocus,
                autofocus: true,
                onChanged: (_) {
                  final nextMatches = _searchMatches(messages);
                  setState(() {
                    _activeMatchIdx = nextMatches.isEmpty
                        ? 0
                        : nextMatches.length - 1;
                  });
                  if (nextMatches.isNotEmpty) {
                    _jumpToMessage(nextMatches.last.id);
                  }
                },
                decoration: InputDecoration(
                  hintText: 'Search in chat…',
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              actions: [
                if (matches.isNotEmpty)
                  Center(
                    child: Text(
                      '${_activeMatchIdx + 1}/${matches.length}',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: colors.muted),
                    ),
                  ),
                VeilIconButton(
                  icon: PhosphorIconsRegular.caretUp,
                  tooltip: 'Previous match',
                  onPressed: matches.isEmpty
                      ? null
                      : () => _stepSearchMatch(matches, -1),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: VeilIconButton(
                    icon: PhosphorIconsRegular.caretDown,
                    tooltip: 'Next match',
                    onPressed: matches.isEmpty
                        ? null
                        : () => _stepSearchMatch(matches, 1),
                  ),
                ),
              ],
            )
          : AppBar(
              backgroundColor: colors.surface,
              surfaceTintColor: Colors.transparent,
              leadingWidth: 56,
              leading: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: VeilIconButton(
                  icon: PhosphorIconsRegular.arrowLeft,
                  tooltip: 'Back',
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
              titleSpacing: 2,
              title: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _openPeerProfile,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      VeilAvatar(
                        name: peer.effectiveName,
                        radius: 19,
                        heroTag: _avatarHeroTag,
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              peer.effectiveName,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 1),
                            Text(
                              state.peerTyping
                                  ? 'typing…'
                                  : state.peerOnline
                                  ? 'Online'
                                  : 'Offline',
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color:
                                        (state.peerTyping || state.peerOnline)
                                        ? colors.accent
                                        : colors.muted,
                                    fontSize: 11.5,
                                    fontWeight:
                                        (state.peerTyping || state.peerOnline)
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: VeilIconButton(
                    icon: PhosphorIconsRegular.magnifyingGlass,
                    tooltip: 'Search in chat',
                    onPressed: () {
                      setState(() => _searchMode = true);
                      _searchFocus.requestFocus();
                    },
                  ),
                ),
              ],
            ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (messages.any((m) => m.pinned))
              _PinnedBanner(
                message: messages.lastWhere((m) => m.pinned),
                peerName: peer.effectiveName,
                onUnpin: () {
                  final pinnedMsg = messages.lastWhere((m) => m.pinned);
                  unawaited(
                    ref.read(appServiceProvider).toggleDmPinMessage(pinnedMsg.id),
                  );
                },
              ),
            if (_composerError != null || state.error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                child: StatusNotice(
                  message: _composerError ?? state.error!,
                  isError: true,
                ),
              ),
            Expanded(
              child: messages.isEmpty
                  ? Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surface,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              PhosphorIconsRegular.lockKey,
                              size: 14,
                              color: colors.accent,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'End-to-end encrypted',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: colors.muted),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                      itemCount: messages.length,
                      itemBuilder: (context, index) {
                        final msg = messages[index];
                        final prev = index > 0 ? messages[index - 1] : null;
                        final next = index + 1 < messages.length
                            ? messages[index + 1]
                            : null;
                        final showDate =
                            prev == null || !_sameDay(prev.sentAt, msg.sentAt);
                        final groupedWithPrev =
                            !showDate && prev.isMine == msg.isMine;
                        final groupedWithNext =
                            next != null &&
                            _sameDay(msg.sentAt, next.sentAt) &&
                            next.isMine == msg.isMine;

                        return Column(
                          key: _keyForMessage(msg.id),
                          children: [
                            if (showDate)
                              Padding(
                                padding: EdgeInsets.only(
                                  top: index == 0 ? 2 : 10,
                                  bottom: 10,
                                ),
                                child: _DatePill(
                                  label: _formatDayLabel(msg.sentAt),
                                ),
                              ),
                            if (msg.isSystem)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                  horizontal: 16,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.surface,
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        PhosphorIconsRegular.shieldWarning,
                                        size: 14,
                                        color: colors.accent,
                                      ),
                                      const SizedBox(width: 7),
                                      Flexible(
                                        child: Text(
                                          msg.text,
                                          textAlign: TextAlign.center,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                color: colors.muted,
                                                fontSize: 11.5,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onTap: _selectingMessages
                                    ? () => _toggleSelectMessage(msg.id)
                                    : null,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    if (_selectingMessages)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          right: 10,
                                          bottom: 8,
                                        ),
                                        child: AnimatedContainer(
                                          duration: const Duration(
                                            milliseconds: 160,
                                          ),
                                          width: 22,
                                          height: 22,
                                          decoration: BoxDecoration(
                                            color:
                                                _selectedMessageIds.contains(
                                                  msg.id,
                                                )
                                                ? colors.accent
                                                : Colors.transparent,
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color:
                                                  _selectedMessageIds.contains(
                                                    msg.id,
                                                  )
                                                  ? colors.accent
                                                  : colors.muted.withValues(
                                                      alpha: 0.45,
                                                    ),
                                              width: 1.8,
                                            ),
                                          ),
                                          child:
                                              _selectedMessageIds.contains(
                                                msg.id,
                                              )
                                              ? const Icon(
                                                  PhosphorIconsBold.check,
                                                  size: 13,
                                                  color: Colors.white,
                                                )
                                              : null,
                                        ),
                                      ),
                                    Expanded(
                                      child: _selectingMessages
                                          ? IgnorePointer(
                                              child: _MessageBubble(
                                                conversationId:
                                                    widget.conversation.id,
                                                message: msg,
                                                timeLabel: _formatTime(
                                                  msg.sentAt,
                                                ),
                                                groupedWithPrev:
                                                    groupedWithPrev,
                                                groupedWithNext:
                                                    groupedWithNext,
                                                onLongPress: () {},
                                                onReactionTap: (_) {},
                                              ),
                                            )
                                          : _SwipeToReplyWrapper(
                                              onReply: () => _startReply(msg),
                                              child: AnimatedContainer(
                                                duration: const Duration(
                                                  milliseconds: 260,
                                                ),
                                                decoration: BoxDecoration(
                                                  color:
                                                      _highlightedMessageId ==
                                                          msg.id
                                                      ? colors.accent
                                                            .withValues(
                                                              alpha: 0.16,
                                                            )
                                                      : Colors.transparent,
                                                  borderRadius:
                                                      BorderRadius.circular(18),
                                                ),
                                                child: _MessageBubble(
                                                  conversationId:
                                                      widget.conversation.id,
                                                  message: msg,
                                                  timeLabel: _formatTime(
                                                    msg.sentAt,
                                                  ),
                                                  groupedWithPrev:
                                                      groupedWithPrev,
                                                  groupedWithNext:
                                                      groupedWithNext,
                                                  onLongPress: () =>
                                                      _showMessageMenu(msg),
                                                  onReplyTap: msg.replyToId !=
                                                          null
                                                      ? () => _jumpToMessage(
                                                          msg.replyToId!,
                                                        )
                                                      : null,
                                                  onReactionTap: (emoji) {
                                                    HapticFeedback.selectionClick();
                                                    unawaited(
                                                      ref
                                                          .read(
                                                            appServiceProvider,
                                                          )
                                                          .toggleDmReaction(
                                                            msg.id,
                                                            emoji,
                                                          ),
                                                    );
                                                  },
                                                ),
                                              ),
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        );
                      },
                    ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutBack,
              switchOutCurve: Curves.easeInCubic,
              child: state.peerTyping
                  ? const Align(
                      key: ValueKey('typing'),
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(14, 0, 14, 6),
                        child: _TypingIndicator(),
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('not_typing')),
            ),
            if (_selectingMessages)
              Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 20, 10),
                color: colors.surface,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    VeilIconButton(
                      icon: PhosphorIconsRegular.trash,
                      tooltip: 'Delete selected',
                      iconColor: colors.danger,
                      onPressed: () => _confirmDeleteSelectedMessages(messages),
                    ),
                    Text(
                      '${_selectedMessageIds.length} Selected',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ],
                ),
              )
            else ...[
              if (_replyingTo != null)
                _ReplyPreviewBar(
                  sender: _replyingTo!.isMine ? 'You' : peer.effectiveName,
                  text: _replyingTo!.previewText,
                  onClose: () => setState(() => _replyingTo = null),
                ),
              _MessageComposer(
                controller: _input,
                focusNode: _inputFocus,
                sending: _sending,
                hasText: _hasInputText,
                recording: _recording,
                recordSeconds: _recordSeconds,
                recordCanceled: _recordCanceled,
                onChanged: _onComposerChanged,
                onSend: _sendText,
                onVoiceStart: () => unawaited(_startVoiceRecord()),
                onVoiceMove: (dx) {
                  if (_recording && dx < -90 && !_recordCanceled) {
                    HapticFeedback.selectionClick();
                    setState(() => _recordCanceled = true);
                  }
                },
                onVoiceEnd: () =>
                    unawaited(_finishVoiceRecord(cancel: _recordCanceled)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TypingIndicator extends StatefulWidget {
  const _TypingIndicator();

  @override
  State<_TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<_TypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(18),
          topRight: Radius.circular(18),
          bottomRight: Radius.circular(18),
          bottomLeft: Radius.circular(6),
        ),
      ),
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(3, (i) {
              final phase = (_controller.value - i * 0.18) % 1.0;
              final bounce = phase < 0.5
                  ? Curves.easeOut.transform(phase * 2)
                  : Curves.easeIn.transform((1.0 - phase) * 2);
              return Container(
                margin: EdgeInsets.only(right: i == 2 ? 0 : 4),
                child: Transform.translate(
                  offset: Offset(0, -3.5 * bounce),
                  child: Container(
                    width: 6.5,
                    height: 6.5,
                    decoration: BoxDecoration(
                      color: colors.muted.withValues(
                        alpha: 0.45 + 0.55 * bounce,
                      ),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              );
            }),
          );
        },
      ),
    );
  }
}

class _DatePill extends StatelessWidget {
  const _DatePill({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: colors.muted,
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class _MessageComposer extends StatelessWidget {
  const _MessageComposer({
    required this.controller,
    required this.focusNode,
    required this.sending,
    required this.hasText,
    required this.recording,
    required this.recordSeconds,
    required this.recordCanceled,
    required this.onChanged,
    required this.onSend,
    required this.onVoiceStart,
    required this.onVoiceMove,
    required this.onVoiceEnd,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sending;
  final bool hasText;
  final bool recording;
  final int recordSeconds;
  final bool recordCanceled;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;
  final VoidCallback onVoiceStart;
  final ValueChanged<double> onVoiceMove;
  final VoidCallback onVoiceEnd;

  String _formatTimer(int secs) {
    final m = secs ~/ 60;
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Container(
              constraints: const BoxConstraints(minHeight: 46),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(24),
              ),
              child: recording
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              color: recordCanceled
                                  ? colors.muted
                                  : colors.danger,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            _formatTimer(recordSeconds),
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(fontFeatures: const []),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              recordCanceled
                                  ? 'Release to cancel'
                                  : 'Slide left to cancel · release to send',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: colors.muted),
                            ),
                          ),
                        ],
                      ),
                    )
                  : TextField(
                      controller: controller,
                      focusNode: focusNode,
                      minLines: 1,
                      maxLines: 5,
                      onChanged: onChanged,
                      onTapOutside: (_) =>
                          FocusManager.instance.primaryFocus?.unfocus(),
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => onSend(),
                      style: Theme.of(context).textTheme.bodyMedium,
                      decoration: InputDecoration(
                        hintText: 'Message',
                        hintStyle: TextStyle(color: colors.muted),
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.fromLTRB(
                          18,
                          12,
                          18,
                          12,
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 8),
          if (hasText && !recording)
            VeilTap(
              label: 'Send',
              onTap: sending ? null : onSend,
              borderRadius: BorderRadius.circular(23),
              child: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: sending
                      ? colors.inverse.withValues(alpha: 0.55)
                      : colors.inverse,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: sending
                      ? VeilSpinner(size: 18, color: colors.onInverse)
                      : Icon(
                          PhosphorIconsRegular.paperPlaneTilt,
                          size: 20,
                          color: colors.onInverse,
                        ),
                ),
              ),
            )
          else
            Semantics(
              button: true,
              label: 'Hold to record voice note',
              child: GestureDetector(
                onLongPressStart: sending ? null : (_) => onVoiceStart(),
                onLongPressMoveUpdate: (d) =>
                    onVoiceMove(d.localOffsetFromOrigin.dx),
                onLongPressEnd: (_) => onVoiceEnd(),
                onLongPressCancel: onVoiceEnd,
                child: AnimatedScale(
                  duration: const Duration(milliseconds: 140),
                  scale: recording ? 1.18 : 1.0,
                  child: Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: recording
                          ? (recordCanceled ? colors.muted : colors.danger)
                          : (sending
                                ? colors.inverse.withValues(alpha: 0.55)
                                : colors.inverse),
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: sending
                          ? VeilSpinner(size: 18, color: colors.onInverse)
                          : Icon(
                              PhosphorIconsRegular.microphone,
                              size: 21,
                              color: recording
                                  ? Colors.white
                                  : colors.onInverse,
                            ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MessageBubble extends ConsumerStatefulWidget {
  const _MessageBubble({
    required this.conversationId,
    required this.message,
    required this.timeLabel,
    required this.groupedWithPrev,
    required this.groupedWithNext,
    required this.onLongPress,
    required this.onReactionTap,
    this.onReplyTap,
  });

  final String conversationId;
  final ChatMessage message;
  final String timeLabel;
  final bool groupedWithPrev;
  final bool groupedWithNext;
  final VoidCallback onLongPress;
  final ValueChanged<String> onReactionTap;
  final VoidCallback? onReplyTap;

  @override
  ConsumerState<_MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends ConsumerState<_MessageBubble> {
  File? _decryptedFile;
  bool _loadingFile = false;
  String? _fileError;
  AudioPlayer? _audioPlayer;
  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<Duration>? _positionSub;
  bool _playingAudio = false;
  Duration _audioPos = Duration.zero;
  Duration _audioDur = Duration.zero;

  @override
  void initState() {
    super.initState();
    final att = widget.message.attachment;
    if (att != null) {
      if (att.durationMs != null && att.durationMs! > 0) {
        _audioDur = Duration(milliseconds: att.durationMs!);
      }
      if (att.isImage) {
        unawaited(_loadAttachment());
      }
    }
  }

  @override
  void dispose() {
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    unawaited(_audioPlayer?.dispose());
    super.dispose();
  }

  Future<void> _togglePlayAudio() async {
    final att = widget.message.attachment;
    if (att == null || !att.isAudio) return;
    if (_decryptedFile == null) {
      await _loadAttachment();
      if (_decryptedFile == null || !mounted) return;
    }
    var player = _audioPlayer;
    if (player == null) {
      player = AudioPlayer();
      _audioPlayer = player;
      await player.setFilePath(_decryptedFile!.path);
      if (player.duration != null) {
        _audioDur = player.duration!;
      }
      _playerStateSub = player.playerStateStream.listen((ps) {
        if (!mounted) return;
        if (ps.processingState == ProcessingState.completed) {
          unawaited(player!.seek(Duration.zero));
          unawaited(player.pause());
          setState(() {
            _playingAudio = false;
            _audioPos = Duration.zero;
          });
        } else {
          setState(() => _playingAudio = ps.playing);
        }
      });
      _positionSub = player.positionStream.listen((pos) {
        if (mounted) setState(() => _audioPos = pos);
      });
    }
    if (player.playing) {
      await player.pause();
    } else {
      await player.play();
    }
  }

  String _fmtDuration(Duration d) {
    final total = d.inSeconds.clamp(0, 600);
    final m = total ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _loadAttachment() async {
    final att = widget.message.attachment;
    if (att == null || _loadingFile) return;
    setState(() {
      _loadingFile = true;
      _fileError = null;
    });
    try {
      final file = await ref
          .read(appServiceProvider)
          .downloadAndDecryptMedia(
            conversationId: widget.conversationId,
            attachment: att,
          );
      if (mounted) setState(() => _decryptedFile = file);
    } catch (error) {
      if (mounted) setState(() => _fileError = userFacingError(error));
    } finally {
      if (mounted) setState(() => _loadingFile = false);
    }
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Widget _buildDeliveryTick(VeilColors colors, bool isMe) {
    if (!isMe) return const SizedBox.shrink();
    final subtleOnMe = colors.onOutgoing.withValues(alpha: 0.72);
    const readMint = Color(0xFFA7F3D0);
    final (IconData icon, Color color) = switch (widget.message.delivery) {
      MessageDelivery.pending => (PhosphorIconsRegular.clock, subtleOnMe),
      MessageDelivery.sent => (PhosphorIconsRegular.check, subtleOnMe),
      MessageDelivery.delivered => (PhosphorIconsRegular.checks, subtleOnMe),
      MessageDelivery.read => (PhosphorIconsRegular.checks, readMint),
      MessageDelivery.failed => (
        PhosphorIconsRegular.warningCircle,
        colors.danger,
      ),
    };
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Icon(icon, size: 14, color: color),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final isMe = widget.message.isMine;
    final bg = isMe ? colors.outgoingBubble : colors.incomingBubble;
    final fg = isMe ? colors.onOutgoing : colors.foreground;
    final timeColor = isMe
        ? colors.onOutgoing.withValues(alpha: 0.65)
        : colors.muted;
    final att = widget.message.attachment;

    final topRight = isMe && widget.groupedWithPrev ? 6.0 : 18.0;
    final topLeft = !isMe && widget.groupedWithPrev ? 6.0 : 18.0;
    final bottomRight = isMe ? (widget.groupedWithNext ? 6.0 : 5.0) : 18.0;
    final bottomLeft = !isMe ? (widget.groupedWithNext ? 6.0 : 5.0) : 18.0;

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Column(
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onLongPress: widget.onLongPress,
            child: Container(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.78,
              ),
              margin: EdgeInsets.only(
                bottom: widget.message.reactions.isNotEmpty
                    ? 2
                    : (widget.groupedWithNext ? 3 : 9),
              ),
              padding: const EdgeInsets.fromLTRB(13, 8, 13, 7),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(topLeft),
                  topRight: Radius.circular(topRight),
                  bottomLeft: Radius.circular(bottomLeft),
                  bottomRight: Radius.circular(bottomRight),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.message.hasReply) ...[
                    GestureDetector(
                      onTap: widget.onReplyTap,
                      child: Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 7),
                        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                        decoration: BoxDecoration(
                          color: isMe
                              ? Colors.white.withValues(alpha: 0.12)
                              : colors.background,
                          borderRadius: BorderRadius.circular(10),
                          border: Border(
                            left: BorderSide(
                              color: isMe
                                  ? const Color(0xFFA7F3D0)
                                  : colors.accent,
                              width: 3,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.message.replyToSender ?? 'Reply',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isMe
                                    ? const Color(0xFFA7F3D0)
                                    : colors.accent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              widget.message.replyToText ?? '',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isMe
                                    ? colors.onOutgoing.withValues(alpha: 0.8)
                                    : colors.muted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
              if (att != null) ...[
                if (att.isAudio)
                  SizedBox(
                    width: 215,
                    child: Row(
                      children: [
                        VeilTap(
                          label: _playingAudio ? 'Pause voice note' : 'Play voice note',
                          onTap: _loadingFile ? null : _togglePlayAudio,
                          borderRadius: BorderRadius.circular(20),
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: isMe
                                  ? Colors.white.withValues(alpha: 0.18)
                                  : colors.accent.withValues(alpha: 0.14),
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: _loadingFile
                                  ? VeilSpinner(
                                      size: 16,
                                      color: isMe ? Colors.white : colors.accent,
                                    )
                                  : Icon(
                                      _playingAudio
                                          ? PhosphorIconsFill.pause
                                          : PhosphorIconsFill.play,
                                      size: 17,
                                      color: isMe ? Colors.white : colors.accent,
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(3),
                                child: LinearProgressIndicator(
                                  minHeight: 4,
                                  value: _audioDur.inMilliseconds > 0
                                      ? (_audioPos.inMilliseconds /
                                              _audioDur.inMilliseconds)
                                            .clamp(0.0, 1.0)
                                      : 0.0,
                                  backgroundColor: isMe
                                      ? Colors.white.withValues(alpha: 0.25)
                                      : colors.border,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    isMe
                                        ? const Color(0xFFA7F3D0)
                                        : colors.accent,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 5),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    _playingAudio || _audioPos > Duration.zero
                                        ? _fmtDuration(_audioPos)
                                        : att.formattedDuration,
                                    style: TextStyle(
                                      color: timeColor,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  Text(
                                    'Voice note',
                                    style: TextStyle(
                                      color: timeColor,
                                      fontSize: 10.5,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  )
                else if (att.isImage && _decryptedFile != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.file(
                      _decryptedFile!,
                      fit: BoxFit.cover,
                      width: 220,
                      height: 220,
                    ),
                  )
                else
                  GestureDetector(
                    onTap: _loadAttachment,
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: colors.background.withValues(alpha: .3),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_loadingFile)
                            const VeilSpinner(size: 18)
                          else
                            Icon(
                              att.isImage
                                  ? PhosphorIconsRegular.image
                                  : PhosphorIconsRegular.fileLock,
                              size: 20,
                              color: colors.accent,
                            ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  att.filename,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        color: fg,
                                        fontWeight: FontWeight.w600,
                                      ),
                                ),
                                Text(
                                  _decryptedFile != null
                                      ? 'Decrypted · ${_formatSize(att.sizeBytes)}'
                                      : 'Encrypted · ${_formatSize(att.sizeBytes)} · Tap to decrypt',
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: timeColor,
                                        fontSize: 11,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_fileError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      _fileError!,
                      style: TextStyle(color: colors.danger, fontSize: 11),
                    ),
                  ),
                if (widget.message.text.isNotEmpty) const SizedBox(height: 8),
              ],
              if (widget.message.text.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    widget.message.text,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(color: fg, height: 1.42),
                  ),
                ),
              const SizedBox(height: 3),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.message.pinned)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        PhosphorIconsRegular.pushPin,
                        size: 11,
                        color: colors.accent,
                      ),
                    ),
                  if (widget.message.expiresAt != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        PhosphorIconsRegular.timer,
                        size: 11,
                        color: timeColor,
                      ),
                    ),
                  Text(
                    widget.timeLabel,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: timeColor,
                      fontSize: 10.5,
                    ),
                  ),
                  _buildDeliveryTick(colors, isMe),
                ],
              ),
            ],
          ),
        ),
      ),
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.elasticOut,
        switchOutCurve: Curves.easeInBack,
        transitionBuilder: (child, anim) => ScaleTransition(
          scale: anim,
          child: FadeTransition(opacity: anim, child: child),
        ),
        child: widget.message.reactions.isEmpty
            ? const SizedBox.shrink(key: ValueKey('no_reactions'))
            : Padding(
                key: ValueKey(
                  widget.message.reactions.entries
                      .map((e) => '${e.key}:${e.value.length}')
                      .join(','),
                ),
                padding: EdgeInsets.only(bottom: widget.groupedWithNext ? 4 : 9),
                child: Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final entry in widget.message.reactions.entries)
                      _BouncyReactionChip(
                        key: ValueKey('${entry.key}_${entry.value.length}'),
                        emoji: entry.key,
                        count: entry.value.length,
                        onTap: () => widget.onReactionTap(entry.key),
                      ),
                  ],
                ),
              ),
      ),
    ],
  ),
    );
  }
}

class _SwipeToReplyWrapper extends StatefulWidget {
  const _SwipeToReplyWrapper({required this.child, required this.onReply});
  final Widget child;
  final VoidCallback onReply;

  @override
  State<_SwipeToReplyWrapper> createState() => _SwipeToReplyWrapperState();
}

class _SwipeToReplyWrapperState extends State<_SwipeToReplyWrapper>
    with SingleTickerProviderStateMixin {
  static const double _maxDrag = 56;
  static const double _trigger = 40;

  double _dx = 0;
  bool _hapticFired = false;
  late final AnimationController _snap = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  Animation<double>? _anim;

  @override
  void dispose() {
    _snap.dispose();
    super.dispose();
  }

  void _reset() {
    _anim = Tween<double>(begin: _dx, end: 0).animate(
      CurvedAnimation(parent: _snap, curve: Curves.easeOutBack),
    )..addListener(() {
        if (mounted) setState(() => _dx = _anim!.value);
      });
    _snap.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final progress = (_dx / _trigger).clamp(0.0, 1.0);
    return GestureDetector(
      onHorizontalDragUpdate: (d) {
        if (d.delta.dx < 0 && _dx <= 0) return;
        _snap.stop();
        final next = (_dx + d.delta.dx).clamp(0.0, _maxDrag);
        if (!_hapticFired && next >= _trigger) {
          _hapticFired = true;
          HapticFeedback.selectionClick();
        }
        setState(() => _dx = next);
      },
      onHorizontalDragEnd: (_) {
        final fire = _dx >= _trigger;
        _hapticFired = false;
        _reset();
        if (fire) widget.onReply();
      },
      onHorizontalDragCancel: () {
        _hapticFired = false;
        _reset();
      },
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_dx > 2)
            Positioned(
              left: 4,
              child: Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: 0.75 + 0.25 * progress,
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: colors.surface,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      PhosphorIconsRegular.arrowBendUpLeft,
                      size: 15,
                      color: colors.accent,
                    ),
                  ),
                ),
              ),
            ),
          Transform.translate(
            offset: Offset(_dx, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

class _ReplyPreviewBar extends StatelessWidget {
  const _ReplyPreviewBar({
    required this.sender,
    required this.text,
    required this.onClose,
  });

  final String sender;
  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 32,
            decoration: BoxDecoration(
              color: colors.accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sender,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.muted,
                  ),
                ),
              ],
            ),
          ),
          VeilIconButton(
            icon: PhosphorIconsRegular.x,
            tooltip: 'Cancel reply',
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

class _PinnedBanner extends StatelessWidget {
  const _PinnedBanner({
    required this.message,
    required this.peerName,
    required this.onUnpin,
  });

  final ChatMessage message;
  final String peerName;
  final VoidCallback onUnpin;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      color: colors.surface,
      child: Row(
        children: [
          Icon(
            PhosphorIconsRegular.pushPin,
            size: 15,
            color: colors.accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Pinned · ${message.isMine ? 'You' : peerName}',
                  style: TextStyle(
                    color: colors.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  message.previewText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.muted,
                  ),
                ),
              ],
            ),
          ),
          VeilIconButton(
            icon: PhosphorIconsRegular.x,
            tooltip: 'Unpin',
            onPressed: onUnpin,
          ),
        ],
      ),
    );
  }
}

class _PopupActionRow extends StatelessWidget {
  const _PopupActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.iconColor,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? iconColor;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final fg = danger ? colors.danger : colors.foreground;
    return VeilTap(
      label: label,
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 19, color: iconColor ?? fg),
            const SizedBox(width: 12),
            Text(
              label,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BouncyReactionChip extends StatefulWidget {
  const _BouncyReactionChip({
    super.key,
    required this.emoji,
    required this.count,
    required this.onTap,
  });

  final String emoji;
  final int count;
  final VoidCallback onTap;

  @override
  State<_BouncyReactionChip> createState() => _BouncyReactionChipState();
}

class _BouncyReactionChipState extends State<_BouncyReactionChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  )..forward();

  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween<double>(begin: 0.4, end: 1.24)
          .chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 45,
    ),
    TweenSequenceItem(
      tween: Tween<double>(begin: 1.24, end: 0.94)
          .chain(CurveTween(curve: Curves.easeInOut)),
      weight: 28,
    ),
    TweenSequenceItem(
      tween: Tween<double>(begin: 0.94, end: 1.0)
          .chain(CurveTween(curve: Curves.easeOut)),
      weight: 27,
    ),
  ]).animate(_controller);

  late final Animation<double> _jumpY = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween<double>(begin: 6.0, end: -6.0)
          .chain(CurveTween(curve: Curves.easeOut)),
      weight: 45,
    ),
    TweenSequenceItem(
      tween: Tween<double>(begin: -6.0, end: 0.0)
          .chain(CurveTween(curve: Curves.bounceOut)),
      weight: 55,
    ),
  ]).animate(_controller);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, _jumpY.value),
        child: Transform.scale(scale: _scale.value, child: child),
      ),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.08),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.emoji, style: const TextStyle(fontSize: 13.5)),
              if (widget.count > 1) ...[
                const SizedBox(width: 3),
                Text(
                  '${widget.count}',
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.muted,
                    fontWeight: FontWeight.w600,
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
