export type PushTarget = {
  device_id: string; device_token: string; new_count: number;
  private_room: boolean; allow_preview: boolean; lock_enabled: boolean;
};

/** The server never decrypts a preview or receives its plaintext. Android's
 * data-only path decrypts locally; APNs displays a generic alert unless the
 * Notification Service Extension authenticates and decrypts the envelope. */
export function pushPayload(target: PushTarget, messageId: string, encryptedPreview?: string) {
  const hidden = target.private_room || !target.allow_preview || target.lock_enabled || !encryptedPreview;
  const count = target.new_count;
  const notification = { title: 'Veil', body: `You have ${count} new ${count === 1 ? 'message' : 'messages'}.` };
  const data: Record<string,string> = { kind: 'veil_message', message_id: messageId, private: String(hidden), count: String(count) };
  if (!hidden) { data.preview = encryptedPreview; data.device_id = target.device_id; }
  return { message: {
    fid: target.device_token,
    ...(hidden ? { notification } : {}),
    data,
    android: { priority: 'high', ttl: '120s', collapse_key: 'veil_messages',
      ...(hidden ? { notification: { channel_id: 'veil_messages_v1', tag: 'veil_messages', icon: 'ic_notification',
        visibility: 'SECRET', notification_count: count, default_sound: true } } : {}) },
    apns: { headers: { 'apns-push-type': 'alert', 'apns-priority': '10', 'apns-collapse-id': 'veil_messages' },
      payload: { aps: { alert: notification, badge: count, sound: 'default', 'thread-id': 'veil_messages',
        ...(!hidden ? { 'mutable-content': 1 } : {}) } } },
  } };
}
