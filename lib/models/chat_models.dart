class BootstrapSession {
  const BootstrapSession({
    this.nickname,
    this.username,
    this.requiresAccount = false,
    this.requiresUsername = false,
  });
  final String? nickname;
  final String? username;
  final bool requiresAccount;
  final bool requiresUsername;
}

class UserProfile {
  const UserProfile({
    required this.userId,
    required this.username,
    this.displayName = '',
    required this.publicKey,
    this.usernameUpdatedAt,
    this.freeUsernameChangeAvailable = false,
  });
  final String userId;
  final String username;
  final String displayName;
  final String publicKey;
  final DateTime? usernameUpdatedAt;
  final bool freeUsernameChangeAvailable;

  String get effectiveName =>
      displayName.trim().isNotEmpty ? displayName.trim() : username;

  String get handle => '@$username';

  DateTime? get nextUsernameChangeAt => freeUsernameChangeAvailable
      ? null
      : usernameUpdatedAt?.add(const Duration(days: 30));

  bool get canChangeUsername {
    if (freeUsernameChangeAvailable) return true;
    final next = nextUsernameChangeAt;
    if (next == null) return true;
    return !next.isAfter(DateTime.now().toUtc());
  }

  UserProfile copyWith({
    String? username,
    String? displayName,
    String? publicKey,
    DateTime? usernameUpdatedAt,
    bool? freeUsernameChangeAvailable,
  }) => UserProfile(
    userId: userId,
    username: username ?? this.username,
    displayName: displayName ?? this.displayName,
    publicKey: publicKey ?? this.publicKey,
    usernameUpdatedAt: usernameUpdatedAt ?? this.usernameUpdatedAt,
    freeUsernameChangeAvailable:
        freeUsernameChangeAvailable ?? this.freeUsernameChangeAvailable,
  );

  factory UserProfile.fromJson(Map<String, dynamic> j) => UserProfile(
    userId: j['user_id'] as String,
    username: j['username'] as String,
    displayName: (j['display_name'] as String?) ?? '',
    publicKey: j['public_key'] as String,
    usernameUpdatedAt: j['username_updated_at'] == null
        ? null
        : DateTime.tryParse(j['username_updated_at'] as String)?.toUtc(),
    freeUsernameChangeAvailable:
        (j['free_username_change_available'] as bool?) ?? false,
  );
}

class DmConversation {
  const DmConversation({
    required this.id,
    required this.peer,
    required this.createdAt,
    this.lastMessage,
    this.unreadCount = 0,
    this.pinned = false,
    this.mutedUntil,
  });
  final String id;
  final UserProfile peer;
  final DateTime createdAt;
  final ChatMessage? lastMessage;
  final int unreadCount;
  final bool pinned;
  final DateTime? mutedUntil;

  bool get isMuted =>
      mutedUntil != null && mutedUntil!.isAfter(DateTime.now().toUtc());

  String get peerUserId => peer.userId;
  String get peerUsername => peer.username;
  String get peerDisplayName => peer.effectiveName;
  String get peerPublicKey => peer.publicKey;
  DateTime get sortTime => lastMessage?.sentAt ?? createdAt;
  String get previewText {
    final p = lastMessage?.previewText ?? '';
    return p.isEmpty ? 'Encrypted chat' : p;
  }

  DmConversation copyWith({
    UserProfile? peer,
    DateTime? createdAt,
    ChatMessage? lastMessage,
    int? unreadCount,
    bool? pinned,
    DateTime? mutedUntil,
    bool clearMute = false,
  }) => DmConversation(
    id: id,
    peer: peer ?? this.peer,
    createdAt: createdAt ?? this.createdAt,
    lastMessage: lastMessage ?? this.lastMessage,
    unreadCount: unreadCount ?? this.unreadCount,
    pinned: pinned ?? this.pinned,
    mutedUntil: clearMute ? null : (mutedUntil ?? this.mutedUntil),
  );
}

class MessageAttachment {
  const MessageAttachment({
    required this.id,
    required this.storagePath,
    required this.key,
    required this.sha256,
    required this.filename,
    required this.mimeType,
    required this.sizeBytes,
    this.durationMs,
  });
  final String id;
  final String storagePath;
  final String key;
  final String sha256;
  final String filename;
  final String mimeType;
  final int sizeBytes;
  final int? durationMs;

  bool get isImage => mimeType.toLowerCase().startsWith('image/');
  bool get isAudio => mimeType.toLowerCase().startsWith('audio/');

  String get formattedDuration {
    final ms = durationMs ?? 0;
    final totalSecs = (ms / 1000).round().clamp(0, 600);
    final m = totalSecs ~/ 60;
    final s = (totalSecs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'storage_path': storagePath,
    'key': key,
    'sha256': sha256,
    'filename': filename,
    'mime_type': mimeType,
    'size_bytes': sizeBytes,
    if (durationMs != null) 'duration_ms': durationMs,
  };

  factory MessageAttachment.fromJson(Map<String, dynamic> j) =>
      MessageAttachment(
        id: j['id'] as String,
        storagePath: (j['storage_path'] ?? j['object_path']) as String,
        key: j['key'] as String,
        sha256: j['sha256'] as String,
        filename: j['filename'] as String,
        mimeType: (j['mime_type'] as String?) ?? 'application/octet-stream',
        sizeBytes: ((j['size_bytes'] ?? j['size']) as num?)?.toInt() ?? 0,
        durationMs: (j['duration_ms'] as num?)?.toInt(),
      );
}

class Room {
  const Room({
    required this.id,
    required this.isPrivate,
    this.name,
    this.description,
    this.record = const {},
  });
  final String id;
  final bool isPrivate;
  final String? name;
  final String? description;
  final Map<String, dynamic> record;
  bool get isUnlocked => name != null;
}

/// WhatsApp-style delivery lifecycle:
/// - [pending]: encrypting / sending
/// - [sent]: 1 tick (uploaded to server; peer offline or not yet delivered)
/// - [delivered]: 2 muted ticks (peer received/decrypted)
/// - [read]: 2 green ticks (peer opened & saw the message)
/// - [failed]: failed to send
enum MessageDelivery { pending, sent, delivered, read, failed }

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.roomId,
    required this.senderKey,
    required this.nickname,
    required this.text,
    required this.sentAt,
    required this.isMine,
    this.delivery = MessageDelivery.sent,
    this.attachment,
    this.isSystem = false,
    this.replyToId,
    this.replyToSender,
    this.replyToText,
    this.reactions = const {},
    this.pinned = false,
    this.expiresAt,
  });
  final String id, roomId, senderKey, nickname, text;
  final DateTime sentAt;
  final bool isMine;
  final MessageDelivery delivery;
  final MessageAttachment? attachment;
  final bool isSystem;
  final String? replyToId;
  final String? replyToSender;
  final String? replyToText;
  final Map<String, List<String>> reactions;
  final bool pinned;
  final DateTime? expiresAt;

  bool get isExpired =>
      expiresAt != null && DateTime.now().toUtc().isAfter(expiresAt!.toUtc());

  bool get hasReply =>
      replyToId != null &&
      replyToId!.isNotEmpty &&
      (replyToText ?? '').isNotEmpty;

  String get previewText {
    if (text.trim().isNotEmpty) return text.trim();
    if (attachment != null) {
      if (attachment!.isAudio) {
        return 'Voice note · ${attachment!.formattedDuration}';
      }
      return attachment!.isImage
          ? 'Photo · ${attachment!.filename}'
          : 'File · ${attachment!.filename}';
    }
    return '';
  }

  ChatMessage copyWith({
    MessageDelivery? delivery,
    Map<String, List<String>>? reactions,
    bool? pinned,
    DateTime? expiresAt,
  }) => ChatMessage(
    id: id,
    roomId: roomId,
    senderKey: senderKey,
    nickname: nickname,
    text: text,
    sentAt: sentAt,
    isMine: isMine,
    delivery: delivery ?? this.delivery,
    attachment: attachment,
    isSystem: isSystem,
    replyToId: replyToId,
    replyToSender: replyToSender,
    replyToText: replyToText,
    reactions: reactions ?? this.reactions,
    pinned: pinned ?? this.pinned,
    expiresAt: expiresAt ?? this.expiresAt,
  );

  ChatMessage withDelivery(MessageDelivery value) => copyWith(delivery: value);

  Map<String, dynamic> toJson() => {
    'id': id,
    'room_id': roomId,
    'sender_key': senderKey,
    'nickname': nickname,
    'text': text,
    'sent_at': sentAt.toUtc().toIso8601String(),
    'is_mine': isMine,
    'delivery': delivery.name,
    if (attachment != null) 'attachment': attachment!.toJson(),
    if (isSystem) 'is_system': true,
    if (replyToId != null) 'reply_to_id': replyToId,
    if (replyToSender != null) 'reply_to_sender': replyToSender,
    if (replyToText != null) 'reply_to_text': replyToText,
    if (reactions.isNotEmpty) 'reactions': reactions,
    if (pinned) 'pinned': true,
    if (expiresAt != null) 'expires_at': expiresAt!.toUtc().toIso8601String(),
  };

  factory ChatMessage.fromJson(Map<String, dynamic> j) {
    final rawDelivery = j['delivery'] as String?;
    final delivery = rawDelivery == 'unconfirmed'
        ? MessageDelivery.sent
        : MessageDelivery.values.firstWhere(
            (value) => value.name == rawDelivery,
            orElse: () => MessageDelivery.sent,
          );
    final rawReactions = j['reactions'];
    final parsedReactions = <String, List<String>>{};
    if (rawReactions is Map) {
      for (final entry in rawReactions.entries) {
        if (entry.value is List) {
          final users = (entry.value as List)
              .map((e) => e.toString())
              .where((s) => s.isNotEmpty)
              .toList();
          if (users.isNotEmpty) {
            parsedReactions[entry.key.toString()] = users;
          }
        }
      }
    }
    return ChatMessage(
      id: j['id'] as String,
      roomId: j['room_id'] as String,
      senderKey: j['sender_key'] as String,
      nickname: j['nickname'] as String,
      text: j['text'] as String,
      sentAt: DateTime.parse(j['sent_at'] as String),
      isMine: j['is_mine'] as bool,
      delivery: delivery,
      attachment: j['attachment'] is Map
          ? MessageAttachment.fromJson(
              Map<String, dynamic>.from(j['attachment'] as Map),
            )
          : null,
      isSystem: (j['is_system'] as bool?) ?? false,
      replyToId: j['reply_to_id'] as String?,
      replyToSender: j['reply_to_sender'] as String?,
      replyToText: j['reply_to_text'] as String?,
      reactions: parsedReactions,
      pinned: (j['pinned'] as bool?) ?? false,
      expiresAt: j['expires_at'] is String
          ? DateTime.tryParse(j['expires_at'] as String)
          : null,
    );
  }
}

class ChatRoomState {
  const ChatRoomState({
    this.messages = const [],
    this.connectionKeys = const [],
    this.memberKeys = const [],
    this.onlineCount = 0,
    this.peerOnline = false,
    this.peerTyping = false,
    this.ready = false,
    this.accessRevoked = false,
    this.status,
    this.error,
  });
  final List<ChatMessage> messages;
  final List<String> connectionKeys;

  /// Credentials from authenticated MLS group state, never relay Presence.
  final List<String> memberKeys;
  final int onlineCount;
  final bool peerOnline;
  final bool peerTyping;
  final bool ready;
  final bool accessRevoked;
  final String? status, error;
}
