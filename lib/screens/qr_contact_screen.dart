import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:screen_brightness/screen_brightness.dart';

import '../providers.dart';
import '../widgets/common_widgets.dart';
import 'dm_chat_screen.dart';

/// Full-brightness QR contact sharing & instant camera scanner screen.
/// Scanning another user's Veil QR code immediately adds them, verifies their
/// Safety Key if it matches, and opens their encrypted chat.
class QrContactScreen extends ConsumerStatefulWidget {
  const QrContactScreen({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  ConsumerState<QrContactScreen> createState() => _QrContactScreenState();
}

class _QrContactScreenState extends ConsumerState<QrContactScreen> {
  late int _tab = widget.initialTab;
  final MobileScannerController _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
  );
  bool _handlingScan = false;
  String? _scanError;

  @override
  void initState() {
    super.initState();
    unawaited(_boostBrightness());
  }

  Future<void> _boostBrightness() async {
    try {
      await ScreenBrightness.instance.setApplicationScreenBrightness(1.0);
    } catch (_) {}
  }

  Future<void> _restoreBrightness() async {
    try {
      await ScreenBrightness.instance.resetApplicationScreenBrightness();
    } catch (_) {}
  }

  @override
  void dispose() {
    _scanner.dispose();
    unawaited(_restoreBrightness());
    super.dispose();
  }

  String _buildQrPayload(UserProfile? profile) {
    final username = profile?.username ?? '';
    final key = profile?.publicKey ?? '';
    return Uri(
      scheme: 'veil',
      host: 'user',
      pathSegments: [username],
      queryParameters: {if (key.isNotEmpty) 'key': key},
    ).toString();
  }

  ({String username, String? key})? _parseQrPayload(String raw) {
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'veil' || uri.host != 'user') {
      return null;
    }
    final username = uri.pathSegments.isNotEmpty
        ? AppService.normalizeUsername(uri.pathSegments.first)
        : '';
    if (username.isEmpty) return null;
    final key = uri.queryParameters['key']?.trim();
    return (username: username, key: (key != null && key.isNotEmpty) ? key : null);
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_handlingScan || !mounted) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.isEmpty) continue;
      final parsed = _parseQrPayload(raw);
      if (parsed == null) continue;

      setState(() {
        _handlingScan = true;
        _scanError = null;
      });
      HapticFeedback.mediumImpact();

      try {
        final service = ref.read(appServiceProvider);
        final myUsername = service.myProfile?.username;
        if (parsed.username == myUsername) {
          if (mounted) {
            setState(() {
              _scanError = 'That is your own QR code.';
              _handlingScan = false;
            });
          }
          return;
        }

        final peer = await service.findUser(parsed.username);
        if (peer == null) {
          if (mounted) {
            setState(() {
              _scanError = 'User @${parsed.username} was not found.';
              _handlingScan = false;
            });
          }
          return;
        }

        // Verify Safety Key in person if QR key matches peer's public key.
        var verified = false;
        if (parsed.key != null &&
            peer.publicKey.isNotEmpty &&
            parsed.key == peer.publicKey) {
          await service.markSafetyKeyVerified(peer.userId, peer.publicKey);
          verified = true;
        }

        // Add contact automatically and open encrypted DM immediately.
        try {
          await ref.read(contactsProvider.notifier).addOptimistic(peer);
        } catch (_) {}

        final conv = await service.openOrCreateDm(peer);
        if (!mounted) return;
        unawaited(ref.read(dmConversationsProvider.notifier).load());

        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pushReplacement(
          VeilPageRoute<void>(
            builder: (_) => DmChatScreen(conversation: conv),
          ),
        );
        if (verified) {
          messenger.showSnackBar(
            SnackBar(
              content: Text('${peer.effectiveName} added · Safety key verified'),
            ),
          );
        }
        return;
      } catch (error) {
        if (mounted) {
          setState(() {
            _scanError = userFacingError(error);
            _handlingScan = false;
          });
        }
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final profile = ref.watch(appServiceProvider).myProfile;
    final name = profile?.effectiveName ?? 'Veil';
    final handle = profile?.handle ?? '';
    final payload = _buildQrPayload(profile);

    return Scaffold(
      appBar: AppBar(
        leadingWidth: 56,
        leading: Padding(
          padding: const EdgeInsets.only(left: 8),
          child: VeilIconButton(
            icon: PhosphorIconsRegular.arrowLeft,
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
        title: Text(
          'QR Code',
          style: Theme.of(context).textTheme.titleLarge,
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Sliding 2-tab segmented control at top
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
              child: Container(
                height: 44,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final half = constraints.maxWidth / 2;
                    return Stack(
                      children: [
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          left: _tab == 0 ? 0 : half,
                          top: 0,
                          bottom: 0,
                          width: half,
                          child: Container(
                            decoration: BoxDecoration(
                              color: colors.inverse,
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => setState(() => _tab = 0),
                                child: Center(
                                  child: Text(
                                    'Share profile',
                                    style: TextStyle(
                                      color: _tab == 0
                                          ? colors.onInverse
                                          : colors.muted,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => setState(() => _tab = 1),
                                child: Center(
                                  child: Text(
                                    'Scan QR',
                                    style: TextStyle(
                                      color: _tab == 1
                                          ? colors.onInverse
                                          : colors.muted,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: _tab == 0
                    ? _buildShareView(context, colors, name, handle, payload)
                    : _buildScanView(context, colors),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShareView(
    BuildContext context,
    VeilColors colors,
    String name,
    String handle,
    String payload,
  ) {
    return Center(
      key: const ValueKey('share'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxWidth: 320),
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(26),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VeilAvatar(name: name, radius: 30),
                  const SizedBox(height: 12),
                  Text(
                    name,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  if (handle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      handle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: QrImageView(
                      data: payload,
                      version: QrVersions.auto,
                      size: 210,
                      eyeStyle: const QrEyeStyle(
                        eyeShape: QrEyeShape.square,
                        color: Color(0xFF111315),
                      ),
                      dataModuleStyle: const QrDataModuleStyle(
                        dataModuleShape: QrDataModuleShape.square,
                        color: Color(0xFF111315),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        PhosphorIconsRegular.shieldCheck,
                        size: 14,
                        color: colors.accent,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Includes Safety Key for instant verification',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.muted, fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScanView(BuildContext context, VeilColors colors) {
    return Padding(
      key: const ValueKey('scan'),
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
      child: Column(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MobileScanner(
                    controller: _scanner,
                    onDetect: _onDetect,
                  ),
                  Center(
                    child: Container(
                      width: 220,
                      height: 220,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: colors.accent,
                          width: 2.5,
                        ),
                      ),
                    ),
                  ),
                  if (_handlingScan)
                    Container(
                      color: Colors.black.withValues(alpha: 0.45),
                      child: const Center(
                        child: VeilSpinner(size: 28, color: Colors.white),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Point camera at a Veil QR code to open chat instantly',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: colors.muted,
            ),
          ),
          if (_scanError != null) ...[
            const SizedBox(height: 10),
            StatusNotice(message: _scanError!, isError: true),
          ],
        ],
      ),
    );
  }
}
