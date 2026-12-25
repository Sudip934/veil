import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../widgets/common_widgets.dart';

/// Registration & profile editor supporting:
/// - Display name (unlimited updates)
/// - Unique @username (once every 30 days, with 1 free instant change if random)
class UsernameScreen extends ConsumerStatefulWidget {
  const UsernameScreen({
    super.key,
    required this.onSaved,
    this.initialUsername,
    this.initialDisplayName,
    this.nextAllowedChangeAt,
    this.freeChangeAvailable = false,
    this.allowBack = false,
  });

  final Future<void> Function(UserProfile profile) onSaved;
  final String? initialUsername;
  final String? initialDisplayName;
  final DateTime? nextAllowedChangeAt;
  final bool freeChangeAvailable;
  final bool allowBack;

  @override
  ConsumerState<UsernameScreen> createState() => _UsernameScreenState();
}

class _UsernameScreenState extends ConsumerState<UsernameScreen> {
  static const _adjectives = [
    'amber',
    'arctic',
    'aspen',
    'cedar',
    'cinder',
    'cobalt',
    'coral',
    'crimson',
    'dawn',
    'drift',
    'dusk',
    'ember',
    'fern',
    'flint',
    'frost',
    'glade',
    'harbor',
    'hazel',
    'indigo',
    'ivory',
    'jade',
    'linden',
    'lunar',
    'maple',
    'meadow',
    'misty',
    'moss',
    'north',
    'onyx',
    'opal',
    'pine',
    'quartz',
    'river',
    'rowan',
    'sable',
    'sage',
    'silver',
    'slate',
    'solar',
    'spruce',
    'stone',
    'summit',
    'timber',
    'velvet',
    'willow',
    'zephyr',
  ];

  static const _nouns = [
    'badger',
    'brook',
    'canyon',
    'cliff',
    'cloud',
    'comet',
    'crane',
    'creek',
    'crest',
    'falcon',
    'field',
    'finch',
    'fjord',
    'forest',
    'fox',
    'grove',
    'hawk',
    'heron',
    'hill',
    'island',
    'jay',
    'lake',
    'lantern',
    'lark',
    'leaf',
    'lynx',
    'marsh',
    'meadow',
    'oak',
    'orbit',
    'otter',
    'owl',
    'peak',
    'pebble',
    'plume',
    'pond',
    'raven',
    'reef',
    'ridge',
    'robin',
    'shore',
    'spark',
    'spire',
    'trail',
    'vale',
    'wren',
  ];

  final _nameController = TextEditingController();
  final _controller = TextEditingController();
  final _rng = Random.secure();
  Timer? _debounce;
  bool _checking = false;
  bool? _available;
  String? _localError;
  String? _submitError;
  bool _saving = false;
  String _lastChecked = '';
  String? _lastSuggested;

  bool get _isEditing =>
      widget.initialUsername != null && widget.initialUsername!.isNotEmpty;

  bool get _onCooldown =>
      !widget.freeChangeAvailable &&
      widget.nextAllowedChangeAt != null &&
      widget.nextAllowedChangeAt!.isAfter(DateTime.now().toUtc());

  @override
  void initState() {
    super.initState();
    _nameController.text = widget.initialDisplayName ?? '';
    if (_isEditing) {
      _controller.text = widget.initialUsername!;
      _available = true;
    } else {
      _generateSuggestion();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _nameController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _generateSuggestion() {
    final adj = _adjectives[_rng.nextInt(_adjectives.length)];
    final noun = _nouns[_rng.nextInt(_nouns.length)];
    final digits = 10 + _rng.nextInt(90);
    final candidate = '${adj}_${noun}_$digits';
    _lastSuggested = candidate;
    _controller.text = candidate;
    _controller.selection = TextSelection.collapsed(offset: candidate.length);
    _onChanged(candidate);
  }

  void _onChanged(String raw) {
    final clean = AppService.normalizeUsername(raw);
    _debounce?.cancel();
    setState(() {
      _submitError = null;
      _localError = AppService.validateUsernameLocal(clean);
      _available = null;
    });
    if (_localError != null || clean.isEmpty) return;
    if (_isEditing && clean == widget.initialUsername) {
      setState(() => _available = true);
      return;
    }
    setState(() => _checking = true);
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      _lastChecked = clean;
      try {
        final ok = await ref
            .read(appServiceProvider)
            .checkUsernameAvailable(clean);
        if (mounted && _lastChecked == clean) {
          setState(() {
            _available = ok;
            _checking = false;
          });
        }
      } catch (_) {
        if (mounted && _lastChecked == clean) {
          setState(() => _checking = false);
        }
      }
    });
  }

  Future<void> _submit() async {
    if (_saving) return;
    final displayName = _nameController.text.trim();
    if (displayName.length > 40) {
      setState(() => _submitError = 'Display name must be 40 characters or fewer.');
      return;
    }
    final clean = AppService.normalizeUsername(_controller.text);
    final usernameChanged = !_isEditing || clean != widget.initialUsername;

    if (usernameChanged && _onCooldown) {
      // Allow unlimited display name update even while username is on cooldown!
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() {
        _saving = true;
        _submitError = null;
      });
      try {
        final profile = await ref
            .read(appServiceProvider)
            .updateDisplayName(displayName);
        await widget.onSaved(profile);
      } catch (error) {
        if (mounted) setState(() => _submitError = userFacingError(error));
      } finally {
        if (mounted) setState(() => _saving = false);
      }
      return;
    }

    final localErr = AppService.validateUsernameLocal(clean);
    if (localErr != null) {
      setState(() => _localError = localErr);
      return;
    }
    if (usernameChanged && _available == false) {
      setState(() => _submitError = 'That username is already taken.');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _saving = true;
      _submitError = null;
    });
    try {
      final isRandom = !_isEditing && clean == _lastSuggested;
      final profile = await ref
          .read(appServiceProvider)
          .claimOrUpdateUsername(
            clean,
            isRandom: isRandom,
            displayName: displayName,
          );
      await widget.onSaved(profile);
    } catch (error) {
      if (mounted) {
        setState(() => _submitError = userFacingError(error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _formatDate(DateTime utc) {
    final local = utc.toLocal();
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
    return '${months[local.month - 1]} ${local.day}, ${local.year}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final clean = AppService.normalizeUsername(_controller.text);
    final canSave =
        !_saving &&
        !_checking &&
        clean.isNotEmpty &&
        _localError == null &&
        (_onCooldown || _available != false);

    final usernameHint = !_isEditing
        ? 'Random usernames include one immediate change.'
        : widget.freeChangeAvailable
        ? 'One immediate change available, then once every 30 days.'
        : _onCooldown
        ? 'Username available to change on ${_formatDate(widget.nextAllowedChangeAt!)}.'
        : 'Usernames can be changed once every 30 days.';

    Widget? statusLine;
    if (_localError != null) {
      statusLine = _StatusText(
        icon: PhosphorIconsRegular.warningCircle,
        color: colors.danger,
        text: _localError!,
      );
    } else if (_checking) {
      statusLine = Row(
        children: [
          const VeilSpinner(size: 13),
          const SizedBox(width: 8),
          Text(
            'Checking availability…',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: colors.muted),
          ),
        ],
      );
    } else if (_available == true) {
      statusLine = _StatusText(
        icon: PhosphorIconsRegular.checkCircle,
        color: colors.accent,
        text: _isEditing && clean == widget.initialUsername
            ? 'Current username'
            : 'Username available',
      );
    } else if (_available == false) {
      statusLine = _StatusText(
        icon: PhosphorIconsRegular.xCircle,
        color: colors.danger,
        text: 'Username already taken',
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            if (widget.allowBack)
              SizedBox(
                height: 52,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: VeilIconButton(
                    icon: PhosphorIconsRegular.arrowLeft,
                    tooltip: 'Back',
                    onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  ),
                ),
              ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          _isEditing ? 'Edit profile' : 'Set up your profile',
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Choose a display name and a unique username.',
                          style: Theme.of(
                            context,
                          ).textTheme.bodySmall?.copyWith(color: colors.muted),
                        ),
                        const SizedBox(height: 24),
                        const Padding(
                          padding: EdgeInsets.only(left: 4, bottom: 8),
                          child: VeilSectionLabel('DISPLAY NAME'),
                        ),
                        TextField(
                          controller: _nameController,
                          enabled: !_saving,
                          textCapitalization: TextCapitalization.words,
                          textInputAction: TextInputAction.next,
                          onTapOutside: (_) =>
                              FocusManager.instance.primaryFocus?.unfocus(),
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(40),
                          ],
                          decoration: const InputDecoration(
                            hintText: 'Your display name (changeable anytime)',
                          ),
                        ),
                        const SizedBox(height: 20),
                        const Padding(
                          padding: EdgeInsets.only(left: 4, bottom: 8),
                          child: VeilSectionLabel('USERNAME'),
                        ),
                        TextField(
                          controller: _controller,
                          enabled: !_saving && !_onCooldown,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.done,
                          onChanged: _onChanged,
                          onSubmitted: (_) => _submit(),
                          onTapOutside: (_) =>
                              FocusManager.instance.primaryFocus?.unfocus(),
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(24),
                          ],
                          decoration: InputDecoration(
                            hintText: 'username',
                            prefixIcon: Padding(
                              padding: const EdgeInsets.only(left: 16, right: 2),
                              child: Text(
                                '@',
                                style: TextStyle(
                                  color: colors.accent,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            prefixIconConstraints: const BoxConstraints(
                              minWidth: 0,
                              minHeight: 0,
                            ),
                            suffixIcon: !_onCooldown
                                ? VeilIconButton(
                                    icon: PhosphorIconsRegular.shuffle,
                                    tooltip: 'Generate username',
                                    onPressed: _saving
                                        ? null
                                        : _generateSuggestion,
                                  )
                                : null,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            usernameHint,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: colors.muted, fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 22,
                          child: statusLine ?? const SizedBox.shrink(),
                        ),
                        const SizedBox(height: 18),
                        VeilButton(
                          label: _isEditing ? 'Save changes' : 'Continue',
                          busy: _saving,
                          onPressed: canSave ? _submit : null,
                        ),
                        if (_submitError != null) ...[
                          const SizedBox(height: 14),
                          StatusNotice(message: _submitError!, isError: true),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusText extends StatelessWidget {
  const _StatusText({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 15, color: color),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
        ),
      ),
    ],
  );
}
