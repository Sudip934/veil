import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../providers.dart';
import '../security/seed_phrase.dart';
import '../services/account_lifecycle.dart';
import '../widgets/common_widgets.dart';

enum _AuthPage { welcome, createPhrase, confirmPhrase, signIn }

/// Ultra-minimal 24-word BIP-39 passphrase onboarding.
class AccountEntryScreen extends ConsumerStatefulWidget {
  const AccountEntryScreen({
    super.key,
    required this.onAuthenticated,
    this.allowBack = false,
  });

  final Future<void> Function() onAuthenticated;
  final bool allowBack;

  @override
  ConsumerState<AccountEntryScreen> createState() => _AccountEntryScreenState();
}

class _AccountEntryScreenState extends ConsumerState<AccountEntryScreen> {
  _AuthPage _page = _AuthPage.welcome;
  final _signInPhrase = TextEditingController();
  final _confirmControllers = [
    TextEditingController(),
    TextEditingController(),
    TextEditingController(),
  ];

  List<String> _generatedWords = const [];
  List<int> _checkIndices = const [0, 11, 23];
  bool _backedUpAck = false;
  bool _copied = false;
  bool _hideSignInPhrase = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _signInPhrase.clear();
    _signInPhrase.dispose();
    for (final c in _confirmControllers) {
      c.clear();
      c.dispose();
    }
    super.dispose();
  }

  void _startCreateFlow() {
    if (_busy) return;
    final words = SeedPhrase.generate().split(' ');
    final rng = Random.secure();
    final picked = <int>{};
    while (picked.length < 3) {
      picked.add(rng.nextInt(words.length));
    }
    final sorted = picked.toList()..sort();
    for (final c in _confirmControllers) {
      c.clear();
    }
    setState(() {
      _generatedWords = words;
      _checkIndices = sorted;
      _backedUpAck = false;
      _copied = false;
      _error = null;
      _page = _AuthPage.createPhrase;
    });
  }

  void _go(_AuthPage page) {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _page = page;
      _error = null;
    });
  }

  Future<void> _copyPhrase() async {
    if (_generatedWords.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _generatedWords.join(' ')));
    if (!mounted) return;
    setState(() => _copied = true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Copied — store offline.')),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      try {
        await ref.read(appServiceProvider).reloadAccount();
      } catch (_) {}
      if (mounted) setState(() => _error = userFacingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndSignUp() async {
    for (var i = 0; i < _checkIndices.length; i++) {
      final expected = _generatedWords[_checkIndices[i]];
      final actual = _confirmControllers[i].text.trim().toLowerCase();
      if (actual != expected) {
        setState(() {
          _error = 'Word #${_checkIndices[i] + 1} does not match.';
        });
        return;
      }
    }
    final phrase = _generatedWords.join(' ');
    await _run(() async {
      final auth = ref.read(appServiceProvider).accounts;
      await prepareAccountAuthentication(ref);
      await auth.signUpPhrase(phrase: phrase);
      for (final c in _confirmControllers) {
        c.clear();
      }
      _generatedWords = const [];
      await widget.onAuthenticated();
    });
  }

  Future<void> _signInWithPhrase() => _run(() async {
    final phrase = _signInPhrase.text;
    SeedPhrase.normalizeAndValidate(phrase);
    final auth = ref.read(appServiceProvider).accounts;
    await prepareAccountAuthentication(ref);
    await auth.signInPhrase(phrase: phrase);
    _signInPhrase.clear();
    await widget.onAuthenticated();
  });

  void _back() {
    if (_busy) return;
    switch (_page) {
      case _AuthPage.welcome:
        if (widget.allowBack) Navigator.of(context).pop();
      case _AuthPage.createPhrase:
        _generatedWords = const [];
        _go(_AuthPage.welcome);
      case _AuthPage.confirmPhrase:
        _go(_AuthPage.createPhrase);
      case _AuthPage.signIn:
        _signInPhrase.clear();
        _go(_AuthPage.welcome);
    }
  }

  Widget _buildWelcome(BuildContext context) {
    final colors = context.veil;
    return Column(
      key: const ValueKey('welcome'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 56),
        const Center(child: VeilMark(size: 56)),
        const SizedBox(height: 24),
        Text(
          'veil',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.displayLarge?.copyWith(
            fontSize: 40,
            letterSpacing: -1.8,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Anonymous. Encrypted.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: colors.muted,
          ),
        ),
        const SizedBox(height: 64),
        VeilButton(
          label: 'Create account',
          onPressed: _busy ? null : _startCreateFlow,
        ),
        const SizedBox(height: 12),
        VeilButton(
          label: 'Sign in with 24-word phrase',
          secondary: true,
          onPressed: _busy ? null : () => _go(_AuthPage.signIn),
        ),
      ],
    );
  }

  Widget _stepDots(BuildContext context, int step) {
    final colors = context.veil;
    return Row(
      children: [
        for (var i = 0; i < 2; i++) ...[
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: i == step ? 22 : 6,
            height: 6,
            decoration: BoxDecoration(
              color: i == step ? colors.foreground : colors.border,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          if (i == 0) const SizedBox(width: 6),
        ],
      ],
    );
  }

  Widget _buildCreatePhrase(BuildContext context) {
    final colors = context.veil;
    return Column(
      key: const ValueKey('create'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepDots(context, 0),
        const SizedBox(height: 14),
        Text(
          'Your 24 words',
          style: Theme.of(context).textTheme.headlineMedium,
        ),
        const SizedBox(height: 4),
        Text(
          'Save these offline. Lost phrases cannot be recovered.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colors.muted,
          ),
        ),
        const SizedBox(height: 18),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _generatedWords.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 2.65,
          ),
          itemBuilder: (context, index) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Text(
                  '${index + 1}',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colors.muted,
                    letterSpacing: 0,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _generatedWords[index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: VeilButton(
                label: _copied ? 'Copied' : 'Copy',
                secondary: true,
                leading: VeilIcon(
                  icon: _copied
                      ? PhosphorIconsRegular.check
                      : PhosphorIconsRegular.copy,
                ),
                onPressed: _copyPhrase,
              ),
            ),
            const SizedBox(width: 8),
            VeilIconButton(
              icon: PhosphorIconsRegular.arrowsClockwise,
              tooltip: 'New phrase',
              onPressed: _startCreateFlow,
            ),
          ],
        ),
        const SizedBox(height: 14),
        VeilTap(
          label: 'Saved offline',
          onTap: () => setState(() => _backedUpAck = !_backedUpAck),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Row(
              children: [
                Icon(
                  _backedUpAck
                      ? PhosphorIconsRegular.checkSquare
                      : PhosphorIconsRegular.square,
                  color: _backedUpAck ? colors.accent : colors.muted,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'I saved all 24 words offline',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        VeilButton(
          label: 'Continue',
          onPressed: _backedUpAck ? () => _go(_AuthPage.confirmPhrase) : null,
        ),
      ],
    );
  }

  Widget _buildConfirmPhrase(BuildContext context) {
    final colors = context.veil;
    return Column(
      key: const ValueKey('confirm'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepDots(context, 1),
        const SizedBox(height: 14),
        Text(
          'Verify 3 words',
          style: Theme.of(context).textTheme.headlineMedium,
        ),
        const SizedBox(height: 4),
        Text(
          'Confirm from your saved phrase.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colors.muted,
          ),
        ),
        const SizedBox(height: 22),
        for (var i = 0; i < _checkIndices.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextField(
              controller: _confirmControllers[i],
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textInputAction: i == _checkIndices.length - 1
                  ? TextInputAction.done
                  : TextInputAction.next,
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              onSubmitted: i == _checkIndices.length - 1
                  ? (_) => _confirmAndSignUp()
                  : null,
              decoration: InputDecoration(
                labelText: 'Word #${_checkIndices[i] + 1}',
                hintText: 'Word #${_checkIndices[i] + 1}',
              ),
            ),
          ),
        const SizedBox(height: 8),
        VeilButton(
          label: 'Create account',
          busy: _busy,
          onPressed: _confirmAndSignUp,
        ),
      ],
    );
  }

  Widget _buildSignIn(BuildContext context) {
    final colors = context.veil;
    return Column(
      key: const ValueKey('signin'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Enter 24 words',
          style: Theme.of(context).textTheme.headlineMedium,
        ),
        const SizedBox(height: 4),
        Text(
          'Derived locally — never leaves your device.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colors.muted,
          ),
        ),
        const SizedBox(height: 22),
        TextField(
          controller: _signInPhrase,
          enabled: !_busy,
          obscureText: _hideSignInPhrase,
          maxLines: _hideSignInPhrase ? 1 : 4,
          minLines: _hideSignInPhrase ? 1 : 3,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textInputAction: TextInputAction.done,
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          onSubmitted: (_) => _signInWithPhrase(),
          decoration: InputDecoration(
            hintText: 'word1 word2 … word24',
            suffixIcon: VeilIconButton(
              icon: _hideSignInPhrase
                  ? PhosphorIconsRegular.eye
                  : PhosphorIconsRegular.eyeSlash,
              tooltip: _hideSignInPhrase ? 'Show phrase' : 'Hide phrase',
              onPressed: _busy
                  ? null
                  : () => setState(
                      () => _hideSignInPhrase = !_hideSignInPhrase,
                    ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        VeilButton(
          label: 'Sign in',
          busy: _busy,
          onPressed: _signInWithPhrase,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final pageWidget = switch (_page) {
      _AuthPage.welcome => _buildWelcome(context),
      _AuthPage.createPhrase => _buildCreatePhrase(context),
      _AuthPage.confirmPhrase => _buildConfirmPhrase(context),
      _AuthPage.signIn => _buildSignIn(context),
    };

    return PopScope(
      canPop: !_busy && _page == _AuthPage.welcome && widget.allowBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) _back();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              SizedBox(
                height: 52,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _page != _AuthPage.welcome || widget.allowBack
                      ? VeilIconButton(
                          icon: PhosphorIconsRegular.arrowLeft,
                          tooltip: 'Back',
                          onPressed: _busy ? null : _back,
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            child: pageWidget,
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 16),
                            StatusNotice(message: _error!, isError: true),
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
      ),
    );
  }
}
