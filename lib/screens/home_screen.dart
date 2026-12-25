import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../widgets/common_widgets.dart';
import 'account_screen.dart';
import 'appearance_screen.dart';
import 'dm_chat_screen.dart';
import 'notification_settings_screen.dart';
import 'qr_contact_screen.dart';
import 'settings_screen.dart';
import 'user_profile_screen.dart';
import 'username_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key, required this.username});

  final String username;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  int _tab = 0;
  bool _unreadOnly = false;

  // Chats search focus overlay
  final _chatFilter = TextEditingController();
  final _chatSearchFocus = FocusNode();
  bool _chatSearchActive = false;

  // Multi-select state (Chats & Contacts)
  final Set<String> _selectedChatIds = {};
  final Set<String> _selectedContactIds = {};

  // Live Contacts search
  final _contactSearch = TextEditingController();
  Timer? _searchDebounce;
  List<UserProfile> _searchResults = const [];
  bool _searchingUser = false;
  bool _searchedOnce = false;
  String? _searchError;
  bool _openingChat = false;
  int _searchRequestId = 0;

  bool get _selectingChats => _selectedChatIds.isNotEmpty;
  bool get _selectingContacts => _selectedContactIds.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _chatSearchFocus.addListener(() {
      if (mounted && _chatSearchFocus.hasFocus && !_chatSearchActive) {
        setState(() => _chatSearchActive = true);
      }
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _chatFilter.dispose();
    _chatSearchFocus.dispose();
    _contactSearch.dispose();
    super.dispose();
  }

  void _exitChatSearch() {
    _chatFilter.clear();
    _chatSearchFocus.unfocus();
    setState(() => _chatSearchActive = false);
  }

  void _clearSelections() {
    if (_selectedChatIds.isNotEmpty || _selectedContactIds.isNotEmpty) {
      setState(() {
        _selectedChatIds.clear();
        _selectedContactIds.clear();
      });
    }
  }

  Future<void> _openChat(UserProfile peer) async {
    if (_openingChat) return;
    setState(() => _openingChat = true);
    try {
      final conv = await ref.read(appServiceProvider).openOrCreateDm(peer);
      if (!mounted) return;
      await Navigator.of(context).push(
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

  Future<void> _openProfile(UserProfile user, {Object? heroTag}) async {
    await Navigator.of(context).push(
      VeilPageRoute<void>(
        builder: (_) => UserProfileScreen(user: user, heroTag: heroTag),
      ),
    );
  }

  void _onContactSearchChanged(String raw) {
    _searchDebounce?.cancel();
    final query = raw.trim();
    if (query.isEmpty) {
      _searchRequestId++;
      setState(() {
        _searchResults = const [];
        _searchingUser = false;
        _searchedOnce = false;
        _searchError = null;
      });
      return;
    }
    setState(() {
      _searchingUser = true;
      _searchError = null;
    });
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      unawaited(_runLiveSearch(query));
    });
  }

  Future<void> _runLiveSearch(String query) async {
    final reqId = ++_searchRequestId;
    try {
      final results = await ref.read(appServiceProvider).searchUsers(query);
      if (!mounted || reqId != _searchRequestId) return;
      setState(() {
        _searchResults = results;
        _searchedOnce = true;
        _searchingUser = false;
        _searchError = null;
      });
    } catch (error) {
      if (!mounted || reqId != _searchRequestId) return;
      setState(() {
        _searchError = userFacingError(error);
        _searchingUser = false;
      });
    }
  }

  Future<void> _addContact(UserProfile user) async {
    try {
      await ref.read(contactsProvider.notifier).addOptimistic(user);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Added ${user.effectiveName}')),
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

  Future<void> _togglePin(DmConversation conv) async {
    final pinned = await ref
        .read(dmConversationsProvider.notifier)
        .togglePin(conv.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            pinned
                ? 'Pinned ${conv.peerDisplayName}'
                : 'Unpinned ${conv.peerDisplayName}',
          ),
        ),
      );
    }
  }

  Future<void> _confirmDeleteChat(DmConversation conv) async {
    final confirmed = await showVeilConfirmSheet(
      context,
      title: 'Delete conversation?',
      message:
          'Local encrypted messages with ${conv.peerDisplayName} will be removed from this device.',
      confirmLabel: 'Delete',
      icon: PhosphorIconsRegular.trash,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await ref.read(dmConversationsProvider.notifier).deleteLocal(conv.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted chat with ${conv.peerDisplayName}')),
      );
    }
  }

  Future<void> _multiPinChats() async {
    final ids = _selectedChatIds.toList();
    setState(() => _selectedChatIds.clear());
    await ref.read(dmConversationsProvider.notifier).togglePinBatch(ids);
  }

  Future<void> _multiMuteChats() async {
    final ids = _selectedChatIds.toList();
    final convs =
        ref.read(dmConversationsProvider).asData?.value ??
        const <DmConversation>[];
    final anyMuted = convs
        .where((c) => ids.contains(c.id))
        .any((c) => c.isMuted);
    final choice = await showVeilMuteSheet(
      context,
      currentlyMuted: anyMuted,
      title: ids.length == 1
          ? 'Mute conversation'
          : 'Mute ${ids.length} conversations',
    );
    if (choice == null || !mounted) return;
    setState(() => _selectedChatIds.clear());
    await ref
        .read(dmConversationsProvider.notifier)
        .setMuteBatch(ids, choice.until);
    if (mounted) {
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

  Future<void> _multiDeleteChats() async {
    final ids = _selectedChatIds.toList();
    final confirmed = await showVeilConfirmSheet(
      context,
      title: ids.length == 1
          ? 'Delete conversation?'
          : 'Delete ${ids.length} conversations?',
      message:
          'Selected local encrypted messages will be removed from this device.',
      confirmLabel: 'Delete',
      icon: PhosphorIconsRegular.trash,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _selectedChatIds.clear());
    await ref.read(dmConversationsProvider.notifier).deleteLocalBatch(ids);
  }

  Future<void> _multiDeleteContacts() async {
    final ids = _selectedContactIds.toList();
    final confirmed = await showVeilConfirmSheet(
      context,
      title: ids.length == 1
          ? 'Remove contact?'
          : 'Remove ${ids.length} contacts?',
      message: 'Selected contacts will be removed from your directory.',
      confirmLabel: 'Remove',
      icon: PhosphorIconsRegular.userMinus,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _selectedContactIds.clear());
    await ref.read(contactsProvider.notifier).removeBatch(ids);
  }

  String _formatListTime(DateTime dt) {
    final local = dt.toLocal();
    final now = DateTime.now();
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      final h12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
      final m = local.minute.toString().padLeft(2, '0');
      final period = local.hour >= 12 ? 'PM' : 'AM';
      return '$h12:$m $period';
    }
    final yesterday = now.subtract(const Duration(days: 1));
    if (local.year == yesterday.year &&
        local.month == yesterday.month &&
        local.day == yesterday.day) {
      return 'Yesterday';
    }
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
    return '${months[local.month - 1]} ${local.day}';
  }

  InputDecoration _pillSearch(
    VeilColors colors,
    String hint, {
    Widget? suffix,
  }) => InputDecoration(
    hintText: hint,
    filled: true,
    fillColor: colors.surface,
    prefixIcon: Icon(
      PhosphorIconsRegular.magnifyingGlass,
      size: 18,
      color: colors.muted,
    ),
    suffixIcon: suffix,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(22),
      borderSide: BorderSide.none,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(22),
      borderSide: BorderSide.none,
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(22),
      borderSide: BorderSide.none,
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
  );

  /// Compact universal iOS + Android filter chip (32px height, crisp corners).
  Widget _filterChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final colors = context.veil;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? colors.inverse : colors.surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: selected ? colors.onInverse : colors.muted,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            fontSize: 12.5,
          ),
        ),
      ),
    );
  }

  Widget _buildLastMessageTick(ChatMessage message, VeilColors colors) {
    if (!message.isMine || message.isSystem) return const SizedBox.shrink();
    final (IconData icon, Color color) = switch (message.delivery) {
      MessageDelivery.pending => (PhosphorIconsRegular.clock, colors.muted),
      MessageDelivery.sent => (PhosphorIconsRegular.check, colors.muted),
      MessageDelivery.delivered => (PhosphorIconsRegular.checks, colors.muted),
      MessageDelivery.read => (PhosphorIconsRegular.checks, colors.accent),
      MessageDelivery.failed => (
        PhosphorIconsRegular.warningCircle,
        colors.danger,
      ),
    };
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Icon(icon, size: 14, color: color),
    );
  }

  Widget _buildChatRowContent(
    DmConversation conv,
    VeilColors colors, {
    required bool selected,
  }) {
    final unread = conv.unreadCount > 0;
    final heroTag = 'avatar_chat_${conv.peer.userId}';
    return Container(
      color: selected
          ? colors.foreground.withValues(alpha: 0.06)
          : colors.surface,
      child: InkWell(
        onTap: () {
          if (_selectingChats) {
            setState(() {
              if (!_selectedChatIds.remove(conv.id)) {
                _selectedChatIds.add(conv.id);
              }
            });
            return;
          }
          if (_chatSearchActive) _exitChatSearch();
          _openChat(conv.peer);
        },
        onLongPress: _chatSearchActive
            ? null
            : () {
                HapticFeedback.mediumImpact();
                setState(() {
                  if (!_selectedChatIds.remove(conv.id)) {
                    _selectedChatIds.add(conv.id);
                  }
                });
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              GestureDetector(
                onTap: _selectingChats
                    ? null
                    : () => _openProfile(conv.peer, heroTag: heroTag),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    VeilAvatar(
                      name: conv.peerDisplayName,
                      radius: 23,
                      heroTag: _chatSearchActive ? null : heroTag,
                    ),
                    if (selected)
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: colors.accent,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: colors.surface,
                              width: 2,
                            ),
                          ),
                          child: const Icon(
                            PhosphorIconsRegular.check,
                            size: 11,
                            color: Colors.white,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  conv.peerDisplayName,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(
                                        fontWeight: unread
                                            ? FontWeight.w700
                                            : FontWeight.w600,
                                      ),
                                ),
                              ),
                              if (conv.pinned) ...[
                                const SizedBox(width: 5),
                                Icon(
                                  PhosphorIconsFill.pushPin,
                                  size: 13,
                                  color: colors.accent,
                                ),
                              ],
                              if (conv.isMuted) ...[
                                const SizedBox(width: 5),
                                Icon(
                                  PhosphorIconsRegular.bellSlash,
                                  size: 13,
                                  color: colors.muted,
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _formatListTime(conv.sortTime),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: unread
                                    ? colors.foreground
                                    : colors.muted,
                                fontWeight: unread
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                fontSize: 12,
                              ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        if (conv.lastMessage != null)
                          _buildLastMessageTick(conv.lastMessage!, colors),
                        Expanded(
                          child: Text(
                            conv.previewText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: unread
                                      ? colors.foreground
                                      : colors.muted,
                                  fontWeight: unread
                                      ? FontWeight.w500
                                      : FontWeight.w400,
                                ),
                          ),
                        ),
                        if (unread) ...[
                          const SizedBox(width: 8),
                          Container(
                            constraints: const BoxConstraints(minWidth: 20),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.accent,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${conv.unreadCount}',
                              style: TextStyle(
                                color: colors.onAccent,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChatsTab() {
    final colors = context.veil;
    final convsAsync = ref.watch(dmConversationsProvider);
    final query = _chatFilter.text.trim().toLowerCase();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _chatFilter,
                  focusNode: _chatSearchFocus,
                  onTap: () {
                    if (!_chatSearchActive) {
                      setState(() => _chatSearchActive = true);
                    }
                  },
                  onChanged: (_) => setState(() {}),
                  decoration: _pillSearch(
                    colors,
                    'Search chats',
                    suffix: query.isEmpty
                        ? null
                        : IconButton(
                            icon: Icon(
                              PhosphorIconsRegular.x,
                              size: 16,
                              color: colors.muted,
                            ),
                            onPressed: () {
                              _chatFilter.clear();
                              setState(() {});
                            },
                          ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: _chatSearchActive
                    ? Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: GestureDetector(
                          onTap: _exitChatSearch,
                          child: Text(
                            'Cancel',
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
        if (!_chatSearchActive)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                _filterChip(
                  label: 'All',
                  selected: !_unreadOnly,
                  onTap: () => setState(() => _unreadOnly = false),
                ),
                const SizedBox(width: 8),
                _filterChip(
                  label: 'Unread',
                  selected: _unreadOnly,
                  onTap: () => setState(() => _unreadOnly = true),
                ),
              ],
            ),
          ),
        Expanded(
          child: Stack(
            children: [
              convsAsync.when(
                loading: () => const Center(child: VeilSpinner()),
                error: (err, _) => Padding(
                  padding: const EdgeInsets.all(20),
                  child: StatusNotice(
                    message: userFacingError(err),
                    isError: true,
                    onRetry: () =>
                        ref.read(dmConversationsProvider.notifier).load(),
                  ),
                ),
                data: (convs) {
                  final filtered = convs.where((c) {
                    if (!_chatSearchActive && _unreadOnly && c.unreadCount == 0) {
                      return false;
                    }
                    if (query.isEmpty) return true;
                    return c.peerDisplayName.toLowerCase().contains(query) ||
                        c.peerUsername.toLowerCase().contains(query) ||
                        c.previewText.toLowerCase().contains(query);
                  }).toList();

                  if (_chatSearchActive) {
                    return GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        if (query.isEmpty) _exitChatSearch();
                      },
                      child: Container(
                        width: double.infinity,
                        color: colors.foreground.withValues(alpha: 0.04),
                        child: filtered.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 32,
                                  vertical: 56,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      query.isEmpty
                                          ? 'Search your conversations'
                                          : 'No matching chats',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium,
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'To start a chat with someone new, search in Contacts.',
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(color: colors.muted),
                                    ),
                                  ],
                                ),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  8,
                                  16,
                                  32,
                                ),
                                itemCount: filtered.length,
                                itemBuilder: (context, index) {
                                  final conv = filtered[index];
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(18),
                                      child: _buildChatRowContent(
                                        conv,
                                        colors,
                                        selected: false,
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    );
                  }

                  if (filtered.isEmpty) {
                    return RefreshIndicator(
                      color: colors.foreground,
                      onRefresh: () =>
                          ref.read(dmConversationsProvider.notifier).load(),
                      child: ListView(
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 32,
                          vertical: 84,
                        ),
                        children: [
                          Center(
                            child: Container(
                              width: 58,
                              height: 58,
                              decoration: BoxDecoration(
                                color: colors.surface,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                PhosphorIconsRegular.chatCircleDots,
                                size: 25,
                                color: colors.muted,
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            _unreadOnly
                                ? 'All caught up'
                                : 'No conversations yet',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _unreadOnly
                                ? 'You have no unread messages.'
                                : 'Start a private conversation from Contacts.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: colors.muted),
                          ),
                        ],
                      ),
                    );
                  }

                  return RefreshIndicator(
                    color: colors.foreground,
                    onRefresh: () =>
                        ref.read(dmConversationsProvider.notifier).load(),
                    child: ListView.builder(
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final conv = filtered[index];
                        final selected = _selectedChatIds.contains(conv.id);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _SwipeableChatTile(
                            key: ValueKey('dm_${conv.id}'),
                            enabled: !_selectingChats,
                            pinned: conv.pinned,
                            onPin: () => _togglePin(conv),
                            onDelete: () => _confirmDeleteChat(conv),
                            child: _buildChatRowContent(
                              conv,
                              colors,
                              selected: selected,
                            ),
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildContactsTab() {
    final colors = context.veil;
    final contactsAsync = ref.watch(contactsProvider);
    final savedIds = {
      for (final c in contactsAsync.asData?.value ?? const <UserProfile>[])
        c.userId,
    };
    final hasQuery = _contactSearch.text.trim().isNotEmpty;

    return RefreshIndicator(
      color: colors.foreground,
      onRefresh: () => ref.read(contactsProvider.notifier).load(),
      child: ListView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 36),
        children: [
          TextField(
            controller: _contactSearch,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.search,
            onChanged: _onContactSearchChanged,
            onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            decoration: _pillSearch(
              colors,
              'Search by name or @username',
              suffix: _searchingUser
                  ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: VeilSpinner(size: 16),
                    )
                  : hasQuery
                  ? IconButton(
                      icon: Icon(
                        PhosphorIconsRegular.x,
                        size: 16,
                        color: colors.muted,
                      ),
                      onPressed: () {
                        _contactSearch.clear();
                        _onContactSearchChanged('');
                      },
                    )
                  : null,
            ),
          ),
          if (_searchError != null) ...[
            const SizedBox(height: 12),
            StatusNotice(message: _searchError!, isError: true),
          ],
          if (hasQuery && _searchResults.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: VeilSectionLabel('RESULTS'),
            ),
            const SizedBox(height: 8),
            VeilGroupedCard(
              children: [
                for (final found in _searchResults)
                  Builder(
                    builder: (context) {
                      final alreadySaved = savedIds.contains(found.userId);
                      final heroTag = 'avatar_found_${found.userId}';
                      return InkWell(
                        onTap: () => _openProfile(found, heroTag: heroTag),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              VeilAvatar(
                                name: found.effectiveName,
                                radius: 21,
                                heroTag: heroTag,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      found.effectiveName,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium,
                                    ),
                                    Text(
                                      found.handle,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: colors.accent,
                                            fontWeight: FontWeight.w500,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              if (!alreadySaved)
                                VeilIconButton(
                                  icon: PhosphorIconsRegular.userPlus,
                                  tooltip: 'Add contact',
                                  iconColor: colors.accent,
                                  onPressed: () => _addContact(found),
                                ),
                              VeilIconButton(
                                icon: PhosphorIconsRegular.chatCircleText,
                                tooltip: 'Message',
                                filled: true,
                                onPressed: () => _openChat(found),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ] else if (hasQuery &&
              !_searchingUser &&
              _searchedOnce &&
              _searchError == null) ...[
            const SizedBox(height: 18),
            Text(
              'No people matching "${_contactSearch.text.trim()}".',
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.muted),
            ),
          ],
          const SizedBox(height: 22),
          const Padding(
            padding: EdgeInsets.only(left: 4),
            child: VeilSectionLabel('CONTACTS'),
          ),
          const SizedBox(height: 8),
          contactsAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: VeilSpinner()),
            ),
            error: (err, _) => StatusNotice(
              message: userFacingError(err),
              isError: true,
              onRetry: () => ref.read(contactsProvider.notifier).load(),
            ),
            data: (contacts) {
              if (contacts.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Text(
                    'Search by name or @username above to add contacts.',
                    textAlign: TextAlign.center,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: colors.muted),
                  ),
                );
              }
              final sorted = [...contacts]
                ..sort(
                  (a, b) => a.effectiveName.toLowerCase().compareTo(
                    b.effectiveName.toLowerCase(),
                  ),
                );
              return VeilGroupedCard(
                children: [
                  for (final contact in sorted)
                    Builder(
                      builder: (context) {
                        final selected = _selectedContactIds.contains(
                          contact.userId,
                        );
                        return Container(
                          color: selected
                              ? colors.foreground.withValues(alpha: 0.06)
                              : Colors.transparent,
                          child: InkWell(
                            onTap: () {
                              if (_selectingContacts) {
                                setState(() {
                                  if (!_selectedContactIds.remove(
                                    contact.userId,
                                  )) {
                                    _selectedContactIds.add(contact.userId);
                                  }
                                });
                                return;
                              }
                              _openProfile(
                                contact,
                                heroTag: 'avatar_contact_${contact.userId}',
                              );
                            },
                            onLongPress: () {
                              HapticFeedback.mediumImpact();
                              setState(() {
                                if (!_selectedContactIds.remove(
                                  contact.userId,
                                )) {
                                  _selectedContactIds.add(contact.userId);
                                }
                              });
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      VeilAvatar(
                                        name: contact.effectiveName,
                                        radius: 21,
                                        heroTag:
                                            'avatar_contact_${contact.userId}',
                                      ),
                                      if (selected)
                                        Positioned(
                                          right: -2,
                                          bottom: -2,
                                          child: Container(
                                            width: 19,
                                            height: 19,
                                            decoration: BoxDecoration(
                                              color: colors.accent,
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                color: colors.surface,
                                                width: 2,
                                              ),
                                            ),
                                            child: const Icon(
                                              PhosphorIconsRegular.check,
                                              size: 10,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          contact.effectiveName,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(
                                            context,
                                          ).textTheme.titleMedium,
                                        ),
                                        Text(
                                          contact.handle,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                color: colors.accent,
                                                fontWeight: FontWeight.w500,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (!_selectingContacts)
                                    VeilIconButton(
                                      icon: PhosphorIconsRegular.chatCircleText,
                                      tooltip: 'Message',
                                      onPressed: () => _openChat(contact),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsTab() {
    final colors = context.veil;
    final service = ref.watch(appServiceProvider);
    final profile = service.myProfile;
    final activeUsername = profile?.username ?? widget.username;
    final activeName = profile?.effectiveName ?? activeUsername;
    final freeChange = profile?.freeUsernameChangeAvailable ?? false;

    void open(Widget screen) => Navigator.of(
      context,
    ).push(VeilPageRoute<void>(builder: (_) => screen));

    Future<void> editProfile() async {
      await Navigator.of(context).push(
        VeilPageRoute<void>(
          builder: (_) => UsernameScreen(
            initialUsername: activeUsername,
            initialDisplayName: profile?.displayName ?? '',
            nextAllowedChangeAt: profile?.nextUsernameChangeAt,
            freeChangeAvailable: freeChange,
            allowBack: true,
            onSaved: (_) async {
              ref.invalidate(bootstrapProvider);
              if (mounted) Navigator.of(context).pop();
            },
          ),
        ),
      );
      if (mounted) setState(() {});
    }

    return ListView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      children: [
        VeilTap(
          label: 'Edit profile',
          onTap: editProfile,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              children: [
                VeilAvatar(name: activeName, radius: 26),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        activeName,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '@$activeUsername',
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colors.accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                VeilIcon(
                  icon: PhosphorIconsRegular.pencilSimple,
                  color: colors.muted,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        VeilGroupedCard(
          children: [
            SettingsRow(
              icon: PhosphorIconsRegular.key,
              title: 'Account',
              subtitle: '24-word passphrase & profile',
              onTap: () => open(const AccountScreen()),
            ),
            SettingsRow(
              icon: PhosphorIconsRegular.palette,
              title: 'Appearance',
              subtitle: 'Light, dark, or system theme',
              onTap: () => open(const AppearanceScreen()),
            ),
            SettingsRow(
              icon: PhosphorIconsRegular.bell,
              title: 'Notifications',
              subtitle: 'Encrypted wakeup & local alerts',
              onTap: () => open(const NotificationsSettingsScreen()),
            ),
          ],
        ),
        const SizedBox(height: 36),
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                PhosphorIconsRegular.lockKey,
                size: 13,
                color: colors.accent,
              ),
              const SizedBox(width: 6),
              Text(
                'OpenMLS · ChaCha20 · Zero trackers',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colors.muted.withValues(alpha: .75),
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  PreferredSizeWidget _buildAppBar() {
    final colors = context.veil;
    if (_tab == 0 && _selectingChats) {
      return AppBar(
        leadingWidth: 56,
        leading: Padding(
          padding: const EdgeInsets.only(left: 8),
          child: VeilIconButton(
            icon: PhosphorIconsRegular.x,
            tooltip: 'Cancel selection',
            onPressed: _clearSelections,
          ),
        ),
        title: Text(
          '${_selectedChatIds.length} selected',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        actions: [
          VeilIconButton(
            icon: PhosphorIconsRegular.pushPin,
            tooltip: 'Pin or unpin',
            onPressed: _multiPinChats,
          ),
          VeilIconButton(
            icon: PhosphorIconsRegular.bellSlash,
            tooltip: 'Mute notifications',
            onPressed: _multiMuteChats,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: VeilIconButton(
              icon: PhosphorIconsRegular.trash,
              tooltip: 'Delete',
              iconColor: colors.danger,
              onPressed: _multiDeleteChats,
            ),
          ),
        ],
      );
    }
    if (_tab == 1 && _selectingContacts) {
      return AppBar(
        leadingWidth: 56,
        leading: Padding(
          padding: const EdgeInsets.only(left: 8),
          child: VeilIconButton(
            icon: PhosphorIconsRegular.x,
            tooltip: 'Cancel selection',
            onPressed: _clearSelections,
          ),
        ),
        title: Text(
          '${_selectedContactIds.length} selected',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: VeilIconButton(
              icon: PhosphorIconsRegular.trash,
              tooltip: 'Remove contacts',
              iconColor: colors.danger,
              onPressed: _multiDeleteContacts,
            ),
          ),
        ],
      );
    }

    final titles = ['Veil', 'Contacts', 'Settings'];
    return AppBar(
      titleSpacing: 16,
      title: Row(
        children: [
          if (_tab == 0) ...[
            const VeilMark(size: 23),
            const SizedBox(width: 8),
          ],
          Text(
            titles[_tab],
            style: Theme.of(context).textTheme.headlineSmall,
          ),
        ],
      ),
      actions: [
        if (_tab == 2)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: VeilIconButton(
              icon: PhosphorIconsRegular.qrCode,
              tooltip: 'QR Code',
              onPressed: () => Navigator.of(context).push(
                VeilPageRoute<void>(builder: (_) => const QrContactScreen()),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _buildAppBar(),
      body: SafeArea(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: KeyedSubtree(
            key: ValueKey(_tab),
            child: switch (_tab) {
              0 => _buildChatsTab(),
              1 => _buildContactsTab(),
              _ => _buildSettingsTab(),
            },
          ),
        ),
      ),
      floatingActionButton: (_tab == 0 && !_selectingChats && !_chatSearchActive)
          ? FloatingActionButton(
              tooltip: 'New chat',
              onPressed: () => setState(() => _tab = 1),
              child: const Icon(PhosphorIconsRegular.plus, size: 22),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) {
          _clearSelections();
          if (_chatSearchActive) _exitChatSearch();
          setState(() => _tab = index);
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(PhosphorIconsRegular.chatCircleDots),
            label: 'Chats',
          ),
          NavigationDestination(
            icon: Icon(PhosphorIconsRegular.users),
            label: 'Contacts',
          ),
          NavigationDestination(
            icon: Icon(PhosphorIconsRegular.gear),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}

/// WhatsApp-style clamped horizontal swipe tile:
/// - Right-to-left (max 84px): reveals Pin / Unpin
/// - Left-to-right (max 84px): reveals Delete
/// Uses soft rubber-band resistance and springs cleanly back on release.
class _SwipeableChatTile extends StatefulWidget {
  const _SwipeableChatTile({
    super.key,
    required this.child,
    required this.pinned,
    required this.onPin,
    required this.onDelete,
    this.enabled = true,
  });

  final Widget child;
  final bool pinned;
  final VoidCallback onPin;
  final VoidCallback onDelete;
  final bool enabled;

  @override
  State<_SwipeableChatTile> createState() => _SwipeableChatTileState();
}

class _SwipeableChatTileState extends State<_SwipeableChatTile>
    with SingleTickerProviderStateMixin {
  static const double _actionWidth = 74;
  static const double _actionGap = 8;
  static const double _maxExtent = _actionWidth + _actionGap;
  static const double _triggerThreshold = 54;

  double _offset = 0;
  bool _hapticFired = false;
  late final AnimationController _snapController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  Animation<double>? _snapAnimation;

  @override
  void dispose() {
    _snapController.dispose();
    super.dispose();
  }

  void _animateTo(double target) {
    _snapAnimation = Tween<double>(begin: _offset, end: target).animate(
      CurvedAnimation(parent: _snapController, curve: Curves.easeOutBack),
    )..addListener(() {
        if (mounted) setState(() => _offset = _snapAnimation!.value);
      });
    _snapController.forward(from: 0);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    _snapController.stop();
    final next = _offset + details.delta.dx;
    double clamped;
    if (next.abs() <= _maxExtent) {
      clamped = next;
    } else {
      final excess = next.abs() - _maxExtent;
      clamped =
          next.sign * (_maxExtent + excess * 0.12).clamp(0, _maxExtent + 8);
    }
    if (!_hapticFired && clamped.abs() >= _triggerThreshold) {
      _hapticFired = true;
      HapticFeedback.selectionClick();
    } else if (_hapticFired && clamped.abs() < _triggerThreshold * 0.8) {
      _hapticFired = false;
    }
    setState(() => _offset = clamped);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!widget.enabled) return;
    final current = _offset;
    _hapticFired = false;
    _animateTo(0);
    if (current <= -_triggerThreshold) {
      widget.onPin();
    } else if (current >= _triggerThreshold) {
      widget.onDelete();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final swipingRight = _offset > 1;
    final swipingLeft = _offset < -1;
    final rightProgress = (_offset / _triggerThreshold).clamp(0.0, 1.0);
    final leftProgress = (-_offset / _triggerThreshold).clamp(0.0, 1.0);

    return GestureDetector(
      onHorizontalDragUpdate: widget.enabled ? _onDragUpdate : null,
      onHorizontalDragEnd: widget.enabled ? _onDragEnd : null,
      onHorizontalDragCancel: () => _animateTo(0),
      child: Stack(
        children: [
          if (swipingRight)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: _actionWidth,
              child: Opacity(
                opacity: rightProgress,
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.danger,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        PhosphorIconsRegular.trash,
                        color: Colors.white,
                        size: 20,
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Delete',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (swipingLeft)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: _actionWidth,
              child: Opacity(
                opacity: leftProgress,
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.accent,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        PhosphorIconsRegular.pushPin,
                        color: Colors.white,
                        size: 20,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        widget.pinned ? 'Unpin' : 'Pin',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Transform.translate(
            offset: Offset(_offset, 0),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: widget.child,
            ),
          ),
        ],
      ),
    );
  }
}
