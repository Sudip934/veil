import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/chat_models.dart';
import 'crypto_service.dart';

/// Encrypts files/images in Rust (ChaCha20-Poly1305 AEAD + SHA-256) before
/// uploading opaque `.enc` blobs to Supabase Storage. Zero plaintext metadata
/// or bytes ever leave the device.
class EncryptedMediaService {
  EncryptedMediaService({required this.client, required this.crypto});

  static const bucket = 'encrypted-media';
  static const maxFileBytes = 8 * 1024 * 1024;

  final SupabaseClient client;
  final CryptoService crypto;

  static String _aad(String conversationId, String fileId) =>
      'veil-file-v1:$conversationId:$fileId';

  static String _sanitizeFilename(String name) {
    final base = name.split(RegExp(r'[/\\]')).last.trim();
    final cleaned = base.replaceAll(RegExp(r'[^a-zA-Z0-9._ -]'), '_');
    if (cleaned.isEmpty) return 'file';
    return cleaned.length > 120 ? cleaned.substring(0, 120) : cleaned;
  }

  Future<Directory> _cacheDir() async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}${Platform.pathSeparator}veil_media');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<MessageAttachment> encryptAndUpload({
    required String conversationId,
    required Uint8List bytes,
    required String filename,
    required String mimeType,
  }) async {
    if (bytes.isEmpty) {
      throw ArgumentError('Cannot send an empty file.');
    }
    if (bytes.length > maxFileBytes) {
      throw ArgumentError('Files must be 8 MB or smaller.');
    }
    final fileId = const Uuid().v4();
    final safeName = _sanitizeFilename(filename);
    final storagePath = '$conversationId/$fileId.enc';
    final encrypted = await crypto.call('encrypt_file', {
      'plaintext': base64Encode(bytes),
      'aad': _aad(conversationId, fileId),
    });
    final cipherBytes = base64Decode(encrypted['ciphertext'] as String);
    await client.storage
        .from(bucket)
        .uploadBinary(
          storagePath,
          cipherBytes,
          fileOptions: const FileOptions(
            contentType: 'application/octet-stream',
            upsert: false,
          ),
        );

    // Cache locally in app-private temp directory for instant preview.
    try {
      final dir = await _cacheDir();
      final localFile = File(
        '${dir.path}${Platform.pathSeparator}${fileId}_$safeName',
      );
      await localFile.writeAsBytes(bytes, flush: true);
    } catch (_) {
      // Cache failure is non-fatal; can always decrypt from storage.
    }

    return MessageAttachment(
      id: fileId,
      storagePath: storagePath,
      key: encrypted['key'] as String,
      sha256: encrypted['sha256'] as String,
      filename: safeName,
      mimeType: mimeType.trim().isEmpty
          ? 'application/octet-stream'
          : mimeType.trim(),
      sizeBytes: bytes.length,
    );
  }

  Future<File> downloadAndDecrypt({
    required String conversationId,
    required MessageAttachment attachment,
  }) async {
    final dir = await _cacheDir();
    final safeName = _sanitizeFilename(attachment.filename);
    final target = File(
      '${dir.path}${Platform.pathSeparator}${attachment.id}_$safeName',
    );
    if (await target.exists()) {
      final length = await target.length();
      if (length == attachment.sizeBytes) {
        return target;
      }
    }

    final cipherBytes = await client.storage
        .from(bucket)
        .download(attachment.storagePath);
    final decrypted = await crypto.call('decrypt_file', {
      'key': attachment.key,
      'ciphertext': base64Encode(cipherBytes),
      'aad': _aad(conversationId, attachment.id),
      'sha256': attachment.sha256,
    });
    final plainBytes = base64Decode(decrypted['plaintext'] as String);
    await target.writeAsBytes(plainBytes, flush: true);
    return target;
  }
}
