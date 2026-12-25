import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/chat_models.dart';
import '../security/payload_codec.dart';
import 'crypto_service.dart';
import 'local_store.dart';

/// Serialized 1-on-1 OpenMLS DM service backed by:
/// - SQLCipher [LocalStore] for ratchets and decrypted message history
/// - `dm_envelopes` table for durable offline delivery (deleted once decrypted)
/// - Private Supabase Realtime channel `dm:<conversation_id>` for instant push,
///   Presence (online status), typing broadcasts, and delivery/read receipts.
class DmChatService {
  DmChatService({
    required this.client,
    required this.crypto,
    required this.store,
    required this.conversation,
    required this.myUserId,
    required this.myUsername,
    required this.identity,
    required this.publicKey,
    required this.emit,
    this.onIncomingMessage,
  });

  final SupabaseClient client;
  final CryptoService crypto;
  final LocalStore store;
  final DmConversation conversation;
  final String myUserId;
  final String myUsername;
  final String identity;
  final String publicKey;
  final void Function(ChatRoomState) emit;
  final void Function(ChatMessage)? onIncomingMessage;

  RealtimeChannel? _channel;
  Future<void> _queue = Future.value();
  Map<String, dynamic> _state = {};
  List<ChatMessage> _messages = [];
  final Set<String> _seen = {};
  bool _disposed = false;
  bool _storageFailed = false;
  bool _realtimeConnected = false;
  bool _peerOnline = false;
  bool _peerTyping = false;
  String? _status = 'End-to-end encrypted';
  Timer? _pollTimer;
  Timer? _retryTimer;
  Timer? _peerTypingTimer;
  DateTime? _lastTypingSentAt;
  bool _lastTypingState = false;
  bool _appActive = true;
  int _retryAttempt = 0;

  Future<T> _serial<T>(Future<T> Function() action) {
    final future = _queue.then((_) {
      if (_disposed) throw StateError('Chat closed');
      if (_storageFailed) {
        throw StateError('Secure state persistence failed. Reopen the chat.');
      }
      return action();
    });
    _queue = future.then<void>((_) {}, onError: (Object e, StackTrace s) {});
    return future;
  }

  void _publish({String? error}) {
    if (_disposed) return;
    emit(
      ChatRoomState(
        messages: List.unmodifiable(_messages),
        memberKeys: [
          publicKey,
          if (conversation.peer.publicKey.isNotEmpty)
            conversation.peer.publicKey,
        ],
        onlineCount: _peerOnline ? 2 : (_realtimeConnected ? 1 : 0),
        peerOnline: _peerOnline,
        peerTyping: _peerTyping,
        ready: !_storageFailed,
        status: _status,
        error: error,
      ),
    );
  }

  Future<void> _save({ChatMessage? message}) async {
    try {
      await store.save(conversation.id, _state, message: message);
    } catch (_) {
      _storageFailed = true;
      _status = 'Secure storage failed. Reopen this chat before continuing.';
      _publish(error: _status);
      rethrow;
    }
  }

  /// Local-first connect: publishes cached SQLCipher history immediately so the
  /// chat UI opens instantaneously even on slow networks, then drains envelopes,
  /// syncs delivery/read receipts, and subscribes to Realtime in the background.
  Future<void> connect() async {
    await _serial(() async {
      _state = await store.state(conversation.id) ?? {};
      final rawHistory = await store.history(conversation.id);
      _messages = [];
      for (final m in rawHistory) {
        if (m.isExpired) {
          unawaited(store.deleteMessage(conversation.id, m.id));
        } else {
          _messages.add(m);
        }
      }
      _seen
        ..clear()
        ..addAll(_messages.map((m) => m.id));
      await store.setUnreadCount(conversation.id, 0);
      await _checkPeerDeviceChanged(conversation.peer.publicKey);
      _status = 'End-to-end encrypted';
      _publish();
    });

    if (_disposed) return;
    unawaited(_serial(_drainEnvelopes).catchError((Object _) {}));
    unawaited(_syncReceipts('read').catchError((Object _) {}));
    unawaited(_subscribeRealtime().catchError((Object _) {}));
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!_disposed) {
        _pruneExpiredInMemory();
        unawaited(_serial(_drainEnvelopes).catchError((Object _) {}));
        unawaited(_syncReceipts('read').catchError((Object _) {}));
      }
    });
  }

  void _pruneExpiredInMemory() {
    final expired = _messages.where((m) => m.isExpired).toList();
    if (expired.isEmpty) return;
    final expiredIds = expired.map((m) => m.id).toSet();
    for (final id in expiredIds) {
      unawaited(store.deleteMessage(conversation.id, id));
    }
    _messages = _messages.where((m) => !expiredIds.contains(m.id)).toList();
    _publish();
  }

  /// Immediately updates Presence and typing when the app is backgrounded or resumed.
  void setAppActive(bool active) {
    if (_disposed || _appActive == active) return;
    _appActive = active;
    final channel = _channel;
    if (channel == null || !_realtimeConnected) return;
    if (!active) {
      sendTyping(false);
      unawaited(channel.untrack().catchError((Object _) => ChannelResponse.ok));
    } else {
      unawaited(
        channel
            .track({'user_id': myUserId})
            .catchError((Object _) => ChannelResponse.ok),
      );
      unawaited(_serial(_drainEnvelopes).catchError((Object _) {}));
      unawaited(_syncReceipts('read').catchError((Object _) {}));
    }
  }

  /// Inserts a centered system notice if the peer's device identity key changed.
  Future<void> _checkPeerDeviceChanged(String latestPeerKey) async {
    final clean = latestPeerKey.trim();
    if (clean.isEmpty) return;
    final previous = (_state['peer_public_key'] as String?)?.trim() ?? '';
    if (previous.isNotEmpty && previous != clean) {
      final noticeId = 'sys_key_${DateTime.now().microsecondsSinceEpoch}';
      final notice = ChatMessage(
        id: noticeId,
        roomId: conversation.id,
        senderKey: clean,
        nickname: 'Veil',
        text:
            '${conversation.peer.effectiveName}\'s security key changed. They may have signed in on a new device.',
        sentAt: DateTime.now(),
        isMine: false,
        isSystem: true,
      );
      _state['peer_public_key'] = clean;
      if (_seen.add(noticeId)) {
        await _save(message: notice);
        _messages = [..._messages, notice];
      } else {
        await _save();
      }
    } else if (previous.isEmpty) {
      _state['peer_public_key'] = clean;
      await _save();
    }
  }

  /// Broadcasts ephemeral typing state (throttled to once every 2.5s while typing).
  void sendTyping(bool isTyping) {
    if (_disposed || !_realtimeConnected || _channel == null) return;
    final now = DateTime.now();
    if (isTyping &&
        _lastTypingState &&
        _lastTypingSentAt != null &&
        now.difference(_lastTypingSentAt!) < const Duration(milliseconds: 2500)) {
      return;
    }
    if (!isTyping && !_lastTypingState) return;
    _lastTypingState = isTyping;
    _lastTypingSentAt = now;
    unawaited(
      _channel!
          .sendBroadcastMessage(
            event: 'typing',
            payload: {'user_id': myUserId, 'typing': isTyping},
          )
          .catchError((Object _) => ChannelResponse.ok),
    );
  }

  Future<void> _syncReceipts(String status) async {
    if (_disposed) return;
    try {
      final res = await client.rpc(
        'mark_dm_receipt',
        params: {'p_conversation_id': conversation.id, 'p_status': status},
      );
      final rows = res is List ? res : [res];
      if (rows.isNotEmpty && rows.first is Map) {
        final row = Map<String, dynamic>.from(rows.first as Map);
        final deliveredAt = DateTime.tryParse(
          row['peer_delivered_at'] as String? ?? '',
        )?.toUtc();
        final readAt = DateTime.tryParse(
          row['peer_read_at'] as String? ?? '',
        )?.toUtc();
        await _applyPeerWatermarks(
          deliveredAt: deliveredAt,
          readAt: readAt,
        );
      }
      _broadcastReceipt(status);
    } catch (_) {}
  }

  void _broadcastReceipt(String status) {
    final channel = _channel;
    if (_disposed || channel == null || !_realtimeConnected) return;
    unawaited(
      channel
          .sendBroadcastMessage(
            event: 'receipt',
            payload: {
              'user_id': myUserId,
              'status': status,
              'at': DateTime.now().toUtc().toIso8601String(),
            },
          )
          .catchError((Object _) => ChannelResponse.ok),
    );
  }

  Future<void> _applyPeerWatermarks({
    DateTime? deliveredAt,
    DateTime? readAt,
  }) async {
    if (_disposed || (deliveredAt == null && readAt == null)) return;
    await _serial(() async {
      final changed = <ChatMessage>[];
      final next = <ChatMessage>[];
      for (final m in _messages) {
        if (!m.isMine ||
            m.delivery == MessageDelivery.pending ||
            m.delivery == MessageDelivery.failed) {
          next.add(m);
          continue;
        }
        final sentUtc = m.sentAt.toUtc();
        var target = m.delivery;
        if (readAt != null && !sentUtc.isAfter(readAt.add(const Duration(seconds: 2)))) {
          target = MessageDelivery.read;
        } else if (deliveredAt != null &&
            target == MessageDelivery.sent &&
            !sentUtc.isAfter(deliveredAt.add(const Duration(seconds: 2)))) {
          target = MessageDelivery.delivered;
        }
        if (target != m.delivery) {
          final updated = m.withDelivery(target);
          changed.add(updated);
          next.add(updated);
        } else {
          next.add(m);
        }
      }
      if (changed.isNotEmpty) {
        _messages = next;
        await store.updateMessages(conversation.id, changed);
        _publish();
      }
    });
  }

  void _updatePeerPresence(RealtimeChannel channel) {
    if (_disposed) return;
    try {
      final states = channel.presenceState();
      var peerFound = false;
      for (final state in states) {
        for (final presence in state.presences) {
          if (presence.payload['user_id'] == conversation.peer.userId) {
            peerFound = true;
            break;
          }
        }
        if (peerFound) break;
      }
      if (peerFound != _peerOnline) {
        _peerOnline = peerFound;
        if (!peerFound) {
          _peerTyping = false;
          _peerTypingTimer?.cancel();
        } else {
          // Peer just came online in this chat — mark our sent messages delivered/read.
          unawaited(
            _applyPeerWatermarks(
              deliveredAt: DateTime.now().toUtc(),
              readAt: DateTime.now().toUtc(),
            ).catchError((Object _) {}),
          );
        }
        _publish();
      }
    } catch (_) {}
  }

  Future<void> _subscribeRealtime() async {
    if (_disposed) return;
    final old = _channel;
    _channel = null;
    if (old != null) {
      unawaited(client.removeChannel(old).catchError((Object _) => ''));
    }

    final channel = client.channel(
      'dm:${conversation.id}',
      opts: const RealtimeChannelConfig(private: true, ack: false, self: false),
    );
    _channel = channel;

    channel.onBroadcast(
      event: 'envelope',
      callback: (_) {
        if (!_disposed) {
          unawaited(_serial(_drainEnvelopes).catchError((Object _) {}));
        }
      },
    );

    channel.onBroadcast(
      event: 'typing',
      callback: (payload) {
        if (_disposed) return;
        if (payload['user_id'] == myUserId) return;
        final isTyping = payload['typing'] == true;
        _peerTypingTimer?.cancel();
        if (isTyping) {
          _peerTypingTimer = Timer(const Duration(milliseconds: 4500), () {
            if (!_disposed && _peerTyping) {
              _peerTyping = false;
              _publish();
            }
          });
        }
        if (_peerTyping != isTyping) {
          _peerTyping = isTyping;
          _publish();
        }
      },
    );

    channel.onBroadcast(
      event: 'receipt',
      callback: (payload) {
        if (_disposed) return;
        if (payload['user_id'] == myUserId) return;
        final status = payload['status'] as String?;
        final at =
            DateTime.tryParse(payload['at'] as String? ?? '')?.toUtc() ??
            DateTime.now().toUtc();
        if (status == 'read') {
          unawaited(
            _applyPeerWatermarks(deliveredAt: at, readAt: at)
                .catchError((Object _) {}),
          );
        } else if (status == 'delivered') {
          unawaited(
            _applyPeerWatermarks(deliveredAt: at).catchError((Object _) {}),
          );
        }
      },
    );

    channel.onPresenceSync((_) => _updatePeerPresence(channel));
    channel.onPresenceJoin((_) => _updatePeerPresence(channel));
    channel.onPresenceLeave((_) => _updatePeerPresence(channel));

    channel.subscribe((status, error) {
      if (_disposed || !identical(_channel, channel)) return;
      if (status == RealtimeSubscribeStatus.subscribed) {
        _retryAttempt = 0;
        _realtimeConnected = true;
        _status = 'End-to-end encrypted';
        _publish();
        if (_appActive) {
          unawaited(
            channel
                .track({'user_id': myUserId})
                .catchError((Object _) => ChannelResponse.ok),
          );
        }
        unawaited(_serial(_drainEnvelopes).catchError((Object _) {}));
        unawaited(_syncReceipts('read').catchError((Object _) {}));
      } else if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut) {
        _realtimeConnected = false;
        _peerOnline = false;
        _peerTyping = false;
        if (_retryAttempt < 3) {
          _retryAttempt++;
          _retryTimer?.cancel();
          _retryTimer = Timer(Duration(milliseconds: 1500 * _retryAttempt), () {
            if (!_disposed) unawaited(_subscribeRealtime());
          });
        } else {
          _status = 'End-to-end encrypted · syncing';
          _publish();
        }
      }
    });
  }

  Future<void> _ensureGroup() async {
    await _drainEnvelopes();
    if (_state['group_state'] != null) return;

    final raw = await client.rpc(
      'claim_peer_key_package',
      params: {'p_peer_id': conversation.peer.userId},
    );
    final rows = raw is List ? raw : const [];
    if (rows.isEmpty) {
      throw StateError(
        '${conversation.peer.username} has not initialized encryption keys yet. '
        'Ask them to open Veil once.',
      );
    }
    final first = Map<String, dynamic>.from(rows.first as Map);
    final peerKey = first['public_key'] as String;
    final keyPackage = first['key_package'] as String;

    final created = await crypto.call('create_mls_group', {
      'identity': identity,
      'room_id': conversation.id,
    });
    final added = await crypto.call('add_member', {
      'group_state': created['group_state'],
      'key_package': keyPackage,
      'expected_member': peerKey,
    });

    _state['group_state'] = added['group_state'];
    _state['epoch'] = added['epoch'];
    _state['peer_public_key'] = peerKey;
    await _save();

    await _sendEnvelope('welcome', added['welcome'] as String);
  }

  Future<void> _sendEnvelope(String type, String ciphertext) async {
    await client.from('dm_envelopes').insert({
      'conversation_id': conversation.id,
      'recipient_id': conversation.peer.userId,
      'envelope_type': type,
      'ciphertext': ciphertext,
    });
    final channel = _channel;
    if (channel != null && _realtimeConnected) {
      unawaited(
        channel
            .sendBroadcastMessage(
              event: 'envelope',
              payload: {'type': type},
            )
            .catchError((Object _) => ChannelResponse.ok),
      );
    }
    // Trigger zero-metadata encrypted wakeup push when peer is not active in room.
    if (type == 'message' && !_peerOnline) {
      unawaited(
        client.functions
            .invoke(
              'notify-dm',
              body: {
                'recipient_id': conversation.peer.userId,
                'conversation_id': conversation.id,
              },
            )
            .catchError((Object _) => FunctionResponse(status: 200)),
      );
    }
  }

  Future<ChatMessage> send({
    String text = '',
    MessageAttachment? attachment,
    String? messageId,
    ChatMessage? replyTo,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachment == null) {
      return Future.error(ArgumentError('Type a message to send.'));
    }
    if (trimmed.length > 4000) {
      return Future.error(
        ArgumentError('Message is too long (max 4,000 characters).'),
      );
    }

    sendTyping(false);

    final id = messageId ?? const Uuid().v4();
    final now = DateTime.now();
    final disappearSec = (_state['disappearing_seconds'] as num?)?.toInt() ?? 0;
    final expiresAt = disappearSec > 0
        ? now.toUtc().add(Duration(seconds: disappearSec))
        : null;
    final replySender = replyTo == null
        ? null
        : (replyTo.isMine ? 'You' : conversation.peer.effectiveName);
    final replySnippet = replyTo?.previewText;

    final optimistic = ChatMessage(
      id: id,
      roomId: conversation.id,
      senderKey: publicKey,
      nickname: myUsername,
      text: trimmed,
      sentAt: now,
      isMine: true,
      delivery: MessageDelivery.pending,
      attachment: attachment,
      replyToId: replyTo?.id,
      replyToSender: replySender,
      replyToText: replySnippet,
      expiresAt: expiresAt,
    );

    if (!_disposed && _seen.add(id)) {
      _messages = [..._messages, optimistic];
      _publish();
    }

    return _serial(() async {
      try {
        await _ensureGroup();

        final payload = <String, dynamic>{
          'v': 2,
          'id': id,
          'sender': myUsername,
          'text': trimmed,
          'ts': now.toUtc().toIso8601String(),
          if (attachment != null) 'attachment': attachment.toJson(),
          if (replyTo != null)
            'reply_to': {
              'id': replyTo.id,
              'sender': replyTo.isMine ? myUsername : conversation.peer.username,
              'text': replyTo.previewText,
            },
          if (expiresAt != null)
            'expires_at': expiresAt.toUtc().toIso8601String(),
        };

        final encrypted = await crypto.call('encrypt_message', {
          'group_state': _state['group_state'],
          'plaintext': PayloadCodec.encodeForEncryption(payload),
        });

        final initialDelivery = _peerOnline
            ? MessageDelivery.read
            : MessageDelivery.sent;
        final sent = optimistic.withDelivery(initialDelivery);
        _state['group_state'] = encrypted['group_state'];
        await _save(message: sent);
        await _sendEnvelope('message', encrypted['ciphertext'] as String);

        _messages = [
          for (final m in _messages) m.id == id ? sent : m,
        ];
        _publish();
        return sent;
      } catch (error) {
        _seen.remove(id);
        _messages = _messages.where((m) => m.id != id).toList();
        _publish();
        rethrow;
      }
    });
  }

  /// Toggles an emoji reaction on [messageId] and sends an encrypted reaction
  /// control payload to the peer over OpenMLS.
  Future<void> toggleReaction(String messageId, String emoji) {
    return _serial(() async {
      _applyReactionLocal(messageId, emoji, myUserId);
      try {
        await _ensureGroup();
        final payload = <String, dynamic>{
          'v': 2,
          'type': 'reaction',
          'target_id': messageId,
          'emoji': emoji,
          'user_id': myUserId,
        };
        final encrypted = await crypto.call('encrypt_message', {
          'group_state': _state['group_state'],
          'plaintext': PayloadCodec.encodeForEncryption(payload),
        });
        _state['group_state'] = encrypted['group_state'];
        await _save();
        await _sendEnvelope('message', encrypted['ciphertext'] as String);
      } catch (_) {}
    });
  }

  void _applyReactionLocal(String messageId, String emoji, String actorId) {
    final idx = _messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) return;
    final target = _messages[idx];
    final nextReactions = <String, List<String>>{
      for (final e in target.reactions.entries) e.key: List<String>.from(e.value),
    };
    final alreadyHadSame = nextReactions[emoji]?.contains(actorId) ?? false;
    // Enforce one reaction per user: remove actorId from any existing emoji first.
    for (final key in nextReactions.keys.toList()) {
      final list = nextReactions[key]!;
      list.remove(actorId);
      if (list.isEmpty) nextReactions.remove(key);
    }
    // If they tapped a different emoji, add it; if same, leave it removed.
    if (!alreadyHadSame) {
      nextReactions.putIfAbsent(emoji, () => <String>[]).add(actorId);
    }
    final updated = target.copyWith(reactions: nextReactions);
    _messages = [
      for (var i = 0; i < _messages.length; i++) i == idx ? updated : _messages[i],
    ];
    unawaited(store.updateMessage(updated));
    _publish();
  }

  Future<void> togglePinMessage(String messageId) {
    return _serial(() async {
      final idx = _messages.indexWhere((m) => m.id == messageId);
      if (idx < 0) return;
      final updated = _messages[idx].copyWith(pinned: !_messages[idx].pinned);
      _messages = [
        for (var i = 0; i < _messages.length; i++) i == idx ? updated : _messages[i],
      ];
      await store.updateMessage(updated);
      _publish();
    });
  }

  Future<void> deleteMessageLocal(String messageId) {
    return _serial(() async {
      _messages = _messages.where((m) => m.id != messageId).toList();
      _seen.remove(messageId);
      await store.deleteMessage(conversation.id, messageId);
      _publish();
    });
  }

  /// Deletes the caller's own message locally AND sends an authenticated
  /// OpenMLS control envelope instructing the peer to delete it too.
  /// Never allows deleting messages authored by the other user for everyone.
  Future<void> deleteMessageForEveryone(String messageId) {
    return _serial(() async {
      final idx = _messages.indexWhere((m) => m.id == messageId);
      if (idx < 0) return;
      final target = _messages[idx];
      if (!target.isMine) {
        throw StateError('You can only delete your own messages for everyone.');
      }
      _messages = _messages.where((m) => m.id != messageId).toList();
      _seen.remove(messageId);
      await store.deleteMessage(conversation.id, messageId);
      _publish();

      try {
        await _ensureGroup();
        final payload = <String, dynamic>{
          'v': 2,
          'type': 'delete',
          'target_id': messageId,
        };
        final encrypted = await crypto.call('encrypt_message', {
          'group_state': _state['group_state'],
          'plaintext': PayloadCodec.encodeForEncryption(payload),
        });
        _state['group_state'] = encrypted['group_state'];
        await _save();
        await _sendEnvelope('message', encrypted['ciphertext'] as String);
      } catch (_) {}
    });
  }

  Future<void> _drainEnvelopes() async {
    if (_disposed) return;
    final rows = await client
        .from('dm_envelopes')
        .select('id, envelope_type, ciphertext, created_at')
        .eq('conversation_id', conversation.id)
        .eq('recipient_id', myUserId)
        .order('created_at', ascending: true)
        .limit(100);

    var receivedAny = false;
    for (final raw in rows) {
      if (_disposed) return;
      final row = Map<String, dynamic>.from(raw as Map);
      final envelopeId = row['id'] as String;
      final type = row['envelope_type'] as String;
      final ciphertext = row['ciphertext'] as String;

      var shouldDelete = false;
      try {
        if (type == 'welcome') {
          final shouldAccept =
              _state['group_state'] == null ||
              myUserId.compareTo(conversation.peer.userId) > 0;
          if (shouldAccept) {
            final joined = await crypto.call('join_group', {
              'identity': identity,
              'welcome': ciphertext,
            });
            _state['group_state'] = joined['group_state'];
            _state['epoch'] = joined['epoch'];
            await _checkPeerDeviceChanged(conversation.peer.publicKey);
            await _save();
            _publish();
          }
          shouldDelete = true;
        } else if (type == 'commit') {
          if (_state['group_state'] != null) {
            final updated = await crypto.call('process_commit', {
              'group_state': _state['group_state'],
              'commit': ciphertext,
            });
            _state['group_state'] = updated['group_state'];
            _state['epoch'] = updated['epoch'];
            await _save();
            shouldDelete = true;
          }
        } else if (type == 'message') {
          if (_state['group_state'] == null) {
            continue;
          }
          final decrypted = await crypto.call('decrypt_message', {
            'group_state': _state['group_state'],
            'ciphertext': ciphertext,
          });
          _state['group_state'] = decrypted['group_state'];
          final senderKey = decrypted['sender_key'] as String? ?? '';
          final plaintext = decrypted['plaintext'] as String? ?? '';
          if (_tryHandleControlMessage(plaintext, senderKey: senderKey)) {
            await _save();
            shouldDelete = true;
          } else {
            final message = _parseMessage(
              plaintext: plaintext,
              senderKey: senderKey,
              fallbackId: envelopeId,
              fallbackTime:
                  DateTime.tryParse(row['created_at'] as String? ?? '') ??
                  DateTime.now(),
            );
            if (!message.isExpired && _seen.add(message.id)) {
              await _save(message: message);
              _messages = [..._messages, message];
              _peerTyping = false;
              _publish();
              onIncomingMessage?.call(message);
              receivedAny = true;
            } else {
              await _save();
            }
            shouldDelete = true;
          }
        } else {
          shouldDelete = true;
        }
      } catch (_) {
        if (_state['group_state'] != null || type == 'welcome') {
          shouldDelete = true;
        }
      }

      if (shouldDelete) {
        try {
          await client.from('dm_envelopes').delete().eq('id', envelopeId);
        } catch (_) {}
      }
    }

    if (receivedAny && !_disposed) {
      unawaited(_syncReceipts('read').catchError((Object _) {}));
    }
  }

  bool _tryHandleControlMessage(String plaintext, {required String senderKey}) {
    final data = PayloadCodec.decodeFromDecryption(plaintext);
    if (data == null) return false;
    final type = data['type'];
    if (type == 'reaction') {
      final targetId = data['target_id'] as String?;
      final emoji = data['emoji'] as String?;
      final actorId = (data['user_id'] as String?) ?? conversation.peer.userId;
      if (targetId != null && emoji != null && emoji.isNotEmpty) {
        _applyReactionLocal(targetId, emoji, actorId);
      }
      return true;
    }
    if (type == 'delete') {
      final targetId = data['target_id'] as String?;
      if (targetId != null && targetId.isNotEmpty) {
        final idx = _messages.indexWhere((m) => m.id == targetId);
        // Cryptographically verify the deleter is the original message author.
        if (idx >= 0 && _messages[idx].senderKey == senderKey) {
          _messages = _messages.where((m) => m.id != targetId).toList();
          _seen.remove(targetId);
          unawaited(store.deleteMessage(conversation.id, targetId));
          _publish();
        }
      }
      return true;
    }
    return false;
  }

  ChatMessage _parseMessage({
    required String plaintext,
    required String senderKey,
    required String fallbackId,
    required DateTime fallbackTime,
  }) {
    final map = PayloadCodec.decodeFromDecryption(plaintext);
    if (map != null) {
      final id = (map['id'] as String?)?.trim();
      final text = (map['text'] as String?) ?? '';
      final sender =
          (map['sender'] as String?)?.trim() ?? conversation.peer.username;
      final ts = DateTime.tryParse(map['ts'] as String? ?? '')?.toLocal();
      final rawAtt = map['attachment'];
      final attachment = rawAtt is Map
          ? MessageAttachment.fromJson(Map<String, dynamic>.from(rawAtt))
          : null;
      final rawReply = map['reply_to'];
      String? replyId;
      String? replySender;
      String? replyText;
      if (rawReply is Map) {
        replyId = rawReply['id'] as String?;
        final rs = rawReply['sender'] as String?;
        replySender =
            rs == myUsername ? 'You' : (rs ?? conversation.peer.effectiveName);
        replyText = rawReply['text'] as String?;
      }
      DateTime? expiresAt = map['expires_at'] is String
          ? DateTime.tryParse(map['expires_at'] as String)
          : null;
      if (expiresAt == null) {
        final localDisappear =
            (_state['disappearing_seconds'] as num?)?.toInt() ?? 0;
        if (localDisappear > 0) {
          expiresAt = (ts ?? fallbackTime).toUtc().add(
            Duration(seconds: localDisappear),
          );
        }
      }
      return ChatMessage(
        id: (id != null && id.isNotEmpty) ? id : fallbackId,
        roomId: conversation.id,
        senderKey: senderKey,
        nickname: sender.isEmpty ? conversation.peer.username : sender,
        text: text,
        sentAt: ts ?? fallbackTime.toLocal(),
        isMine: senderKey == publicKey,
        attachment: attachment,
        replyToId: replyId,
        replyToSender: replySender,
        replyToText: replyText,
        expiresAt: expiresAt,
      );
    }
    return ChatMessage(
      id: fallbackId,
      roomId: conversation.id,
      senderKey: senderKey,
      nickname: conversation.peer.username,
      text: plaintext,
      sentAt: fallbackTime.toLocal(),
      isMine: senderKey == publicKey,
    );
  }

  Future<void> dispose() async {
    _disposed = true;
    sendTyping(false);
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    _peerTypingTimer?.cancel();
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      try {
        await channel.untrack();
      } catch (_) {}
      try {
        await client.removeChannel(channel);
      } catch (_) {}
    }
  }
}
