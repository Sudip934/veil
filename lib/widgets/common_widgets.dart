import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../design/veil_theme.dart';

export '../design/veil_theme.dart';

bool _reduceMotion(BuildContext context) {
  final media = MediaQuery.maybeOf(context);
  return (media?.disableAnimations ?? false) ||
      (media?.accessibleNavigation ?? false);
}

/// Every interface icon uses the same Phosphor Regular weight and canvas.
/// The centered child stays tight even when a parent supplies larger constraints.
class VeilIcon extends StatelessWidget {
  const VeilIcon({super.key, required this.icon, this.color});

  static const double size = 22;
  static const String fontFamily = 'PhosphorRegular';
  static const String fontPackage = 'phosphor_icons';

  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Center(
      child: SizedBox.square(
        dimension: size,
        child: MediaQuery.withNoTextScaling(
          child: PhosphorIcon(icon, color: color, size: size),
        ),
      ),
    ),
  );
}

class VeilMark extends StatelessWidget {
  const VeilMark({super.key, this.size = 54, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Veil',
    image: true,
    child: ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _VeilMarkPainter(color ?? context.veil.foreground),
        ),
      ),
    ),
  );
}

class _VeilMarkPainter extends CustomPainter {
  const _VeilMarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = size.width * .063;
    final path = Path()
      ..moveTo(size.width * .16, size.height * .22)
      ..lineTo(size.width * .47, size.height * .80)
      ..lineTo(size.width * .79, size.height * .22)
      ..moveTo(size.width * .41, size.height * .22)
      ..lineTo(size.width * .66, size.height * .67);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _VeilMarkPainter oldDelegate) =>
      color != oldDelegate.color;
}

class PrivacyBadge extends StatelessWidget {
  const PrivacyBadge({super.key, this.label = 'END-TO-END ENCRYPTED'});
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      VeilIcon(icon: PhosphorIconsRegular.lockKey, color: context.veil.accent),
      const SizedBox(width: 8),
      Flexible(
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: context.veil.muted,
            fontSize: 10,
            letterSpacing: 1.3,
            height: 1.5,
          ),
        ),
      ),
    ],
  );
}

class StatusNotice extends StatelessWidget {
  const StatusNotice({
    super.key,
    required this.message,
    this.isError = false,
    this.onRetry,
  });
  final String message;
  final bool isError;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.veil.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: VeilIcon(
              icon: isError
                  ? PhosphorIconsRegular.warningCircle
                  : PhosphorIconsRegular.info,
              color: isError ? context.veil.danger : context.veil.accent,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isError) ...[
                  Text(
                    'Something needs your attention',
                    style: Theme.of(
                      context,
                    ).textTheme.labelLarge?.copyWith(fontSize: 12),
                  ),
                  const SizedBox(height: 4),
                ],
                Text(
                  message,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: context.veil.muted),
                ),
                if (onRetry != null) ...[
                  const SizedBox(height: 8),
                  VeilButton(
                    label: 'Retry',
                    onPressed: onRetry,
                    secondary: true,
                    expand: false,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

String userFacingError(Object error) {
  final message = error.toString();
  for (final prefix in ['Exception: ', 'StateError: ', 'Bad state: ']) {
    if (message.startsWith(prefix)) return message.substring(prefix.length);
  }
  return message;
}

class BusyButtonLabel extends StatelessWidget {
  const BusyButtonLabel({super.key, required this.busy, required this.label});
  final bool busy;
  final String label;

  @override
  Widget build(BuildContext context) =>
      busy ? const VeilSpinner(size: 21) : Text(label);
}

/// Borderless brand control with tactile spring press-scale.
class VeilButton extends StatelessWidget {
  const VeilButton({
    super.key,
    required this.label,
    this.onPressed,
    this.busy = false,
    this.secondary = false,
    this.destructive = false,
    this.leading,
    this.trailing,
    this.expand = true,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final bool secondary;
  final bool destructive;
  final Widget? leading;
  final Widget? trailing;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final bgColor = destructive
        ? colors.danger
        : (secondary ? colors.surface : colors.inverse);
    final foreground = destructive
        ? Colors.white
        : (secondary ? colors.foreground : colors.onInverse);
    return _VeilControl(
      onPressed: busy ? null : onPressed,
      semanticLabel: busy ? '$label, in progress' : label,
      builder: (context, focused, hovered) => AnimatedContainer(
        duration: _reduceMotion(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        constraints: const BoxConstraints(minHeight: 50),
        width: expand ? double.infinity : null,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(16),
        ),
        child: DefaultTextStyle(
          style: Theme.of(
            context,
          ).textTheme.labelLarge!.copyWith(color: foreground),
          child: IconTheme(
            data: IconThemeData(color: foreground, size: VeilIcon.size),
            child: busy
                ? Center(child: VeilSpinner(size: 19, color: foreground))
                : Row(
                    mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (leading != null) ...[
                        leading!,
                        const SizedBox(width: 8),
                      ],
                      Flexible(child: Text(label, textAlign: TextAlign.center)),
                      if (trailing != null) ...[
                        const SizedBox(width: 8),
                        trailing!,
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class VeilIconButton extends StatelessWidget {
  const VeilIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.filled = false,
    this.accentFilled = false,
    this.iconColor,
    this.size = 44,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool filled;
  final bool accentFilled;
  final Color? iconColor;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    final bg = accentFilled
        ? colors.accent
        : filled
        ? colors.inverse
        : Colors.transparent;
    final fg =
        iconColor ??
        (accentFilled
            ? colors.onAccent
            : filled
            ? colors.onInverse
            : colors.foreground);
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: _VeilControl(
        onPressed: onPressed,
        semanticLabel: tooltip,
        builder: (context, focused, hovered) => AnimatedContainer(
          duration: _reduceMotion(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          width: math.max(44, size),
          height: math.max(44, size),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(14),
          ),
          alignment: Alignment.center,
          child: VeilIcon(icon: icon, color: fg),
        ),
      ),
    );
  }
}

/// A custom row or tile can share the same native input and spring motion behavior.
class VeilPressable extends StatelessWidget {
  const VeilPressable({
    super.key,
    required this.child,
    this.onPressed,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.semanticLabel,
  });
  final Widget child;
  final VoidCallback? onPressed;
  final BorderRadius borderRadius;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => _VeilControl(
    onPressed: onPressed,
    semanticLabel: semanticLabel,
    builder: (context, focused, hovered) => Container(
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      decoration: BoxDecoration(borderRadius: borderRadius),
      child: child,
    ),
  );
}

class VeilTap extends StatelessWidget {
  const VeilTap({
    super.key,
    required this.child,
    this.onTap,
    this.label,
    this.selected = false,
    this.borderRadius,
  });
  final Widget child;
  final VoidCallback? onTap;
  final String? label;
  final bool selected;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    child: VeilPressable(
      onPressed: onTap,
      semanticLabel: label,
      borderRadius: borderRadius ?? BorderRadius.circular(16),
      child: child,
    ),
  );
}

class _VeilControl extends StatefulWidget {
  const _VeilControl({
    required this.onPressed,
    required this.semanticLabel,
    required this.builder,
  });
  final VoidCallback? onPressed;
  final String? semanticLabel;
  final Widget Function(BuildContext context, bool focused, bool hovered)
  builder;

  @override
  State<_VeilControl> createState() => _VeilControlState();
}

class _VeilControlState extends State<_VeilControl> {
  bool _pressed = false;
  bool _focused = false;
  bool _hovered = false;
  bool get _enabled => widget.onPressed != null;

  void _press(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = _reduceMotion(context);
    final duration = reduceMotion
        ? Duration.zero
        : Duration(milliseconds: _pressed ? 100 : 240);
    final content = widget.builder(context, _focused, _hovered);
    return Semantics(
      button: true,
      enabled: _enabled,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
        enabled: _enabled,
        mouseCursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        onShowHoverHighlight: (value) => setState(() => _hovered = value),
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          onTapDown: _enabled ? (_) => _press(true) : null,
          onTapUp: _enabled ? (_) => _press(false) : null,
          onTapCancel: () => _press(false),
          child: AnimatedScale(
            scale: _pressed && _enabled && !reduceMotion ? .955 : 1,
            duration: duration,
            curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
            child: AnimatedOpacity(
              opacity: _enabled ? (_pressed ? .88 : 1) : .4,
              duration: duration,
              child: widget.semanticLabel == null
                  ? content
                  : ExcludeSemantics(child: content),
            ),
          ),
        ),
      ),
    );
  }
}

class VeilEntrance extends StatefulWidget {
  const VeilEntrance({
    super.key,
    required this.child,
    this.delay = Duration.zero,
  });
  final Widget child;
  final Duration delay;

  @override
  State<VeilEntrance> createState() => _VeilEntranceState();
}

class _VeilEntranceState extends State<VeilEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );
  late final Animation<Offset> _offset = Tween(
    begin: const Offset(0, .035),
    end: Offset.zero,
  ).animate(
    CurvedAnimation(parent: _controller, curve: Curves.easeOutBack),
  );
  Timer? _timer;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reduceMotion(context)) {
      _timer?.cancel();
      _controller.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      if (widget.delay == Duration.zero) {
        _controller.forward();
      } else {
        _timer = Timer(widget.delay, () {
          if (mounted) _controller.forward();
        });
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _opacity,
    child: SlideTransition(position: _offset, child: widget.child),
  );
}

class VeilSpinner extends StatefulWidget {
  const VeilSpinner({super.key, this.size = 20, this.color});
  final double size;
  final Color? color;

  @override
  State<VeilSpinner> createState() => _VeilSpinnerState();
}

class _VeilSpinnerState extends State<VeilSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reduceMotion(context)) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Loading',
    child: ExcludeSemantics(
      child: SizedBox.square(
        dimension: widget.size,
        child: RotationTransition(
          turns: _controller,
          child: CustomPaint(
            painter: _VeilSpinnerPainter(
              widget.color ?? context.veil.foreground,
            ),
          ),
        ),
      ),
    ),
  );
}

class _VeilSpinnerPainter extends CustomPainter {
  const _VeilSpinnerPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(
      center,
      radius,
      paint..color = color.withValues(alpha: .18),
    );
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi * 1.25,
      false,
      paint..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _VeilSpinnerPainter oldDelegate) =>
      color != oldDelegate.color;
}

class VeilDialog extends StatelessWidget {
  const VeilDialog({super.key, required this.child, this.maxWidth = 440});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Dialog(
    elevation: 0,
    backgroundColor: context.veil.surface,
    surfaceTintColor: Colors.transparent,
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
    constraints: BoxConstraints(maxWidth: maxWidth),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    clipBehavior: Clip.antiAlias,
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: child,
    ),
  );
}

class VeilSectionLabel extends StatelessWidget {
  const VeilSectionLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: Theme.of(context).textTheme.labelSmall?.copyWith(
      color: context.veil.muted,
      letterSpacing: 1.4,
      height: 1.5,
    ),
  );
}

class VeilPageRoute<T> extends PageRouteBuilder<T> {
  VeilPageRoute({required WidgetBuilder builder})
    : super(
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, animation, secondaryAnimation) =>
            builder(context),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          if (_reduceMotion(context)) return child;
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutQuart,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0.055, 0),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          );
        },
      );
}

class VeilGroupedCard extends StatelessWidget {
  const VeilGroupedCard({
    super.key,
    required this.children,
    this.padding = EdgeInsets.zero,
  });

  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.veil;
    return Container(
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1)
              Divider(
                height: 1,
                indent: 52,
                endIndent: 16,
                color: colors.border.withValues(alpha: .55),
              ),
          ],
        ],
      ),
    );
  }
}

class VeilAvatar extends StatelessWidget {
  const VeilAvatar({
    super.key,
    required this.name,
    this.radius = 24,
    this.heroTag,
  });

  final String name;
  final double radius;
  final Object? heroTag;

  static const _palette = [
    Color(0xFF1F2937), // slate
    Color(0xFF0A8754), // emerald
    Color(0xFF0284C7), // sky
    Color(0xFF4F46E5), // indigo
    Color(0xFF7C3AED), // violet
    Color(0xFFD97706), // amber
    Color(0xFFE11D48), // rose
  ];

  static Color _colorFor(String input) {
    if (input.isEmpty) return _palette.first;
    var hash = 0;
    for (final code in input.codeUnits) {
      hash = (hash * 31 + code) & 0x7FFFFFFF;
    }
    return _palette[hash % _palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final clean = name.trim();
    final initial = clean.isEmpty ? '?' : clean[0].toUpperCase();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tint = _colorFor(clean.toLowerCase());
    final avatar = Container(
      width: radius * 2,
      height: radius * 2,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: tint.withValues(alpha: isDark ? .24 : .12),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          fontFamily: 'Manrope',
          fontWeight: FontWeight.w700,
          fontSize: radius * 0.80,
          color: isDark ? Color.lerp(tint, Colors.white, .38) : tint,
        ),
      ),
    );
    if (heroTag == null) return avatar;
    return Hero(
      tag: heroTag!,
      child: Material(type: MaterialType.transparency, child: avatar),
    );
  }
}

/// Universal iOS + Android premium confirmation sheet (replaces generic AlertDialog).
Future<bool> showVeilConfirmSheet(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = 'Cancel',
  IconData? icon,
  bool destructive = false,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final colors = ctx.veil;
      final accent = destructive ? colors.danger : colors.inverse;
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 22),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(28),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: colors.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 18),
            if (icon != null) ...[
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 22, color: accent),
              ),
              const SizedBox(height: 14),
            ],
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                color: colors.muted,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                Expanded(
                  child: VeilTap(
                    label: cancelLabel,
                    onTap: () => Navigator.of(ctx).pop(false),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      height: 48,
                      decoration: BoxDecoration(
                        color: colors.background,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        cancelLabel,
                        style: Theme.of(ctx).textTheme.labelLarge?.copyWith(
                          color: colors.foreground,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: VeilTap(
                    label: confirmLabel,
                    onTap: () => Navigator.of(ctx).pop(true),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      height: 48,
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        confirmLabel,
                        style: Theme.of(ctx).textTheme.labelLarge?.copyWith(
                          color: destructive ? Colors.white : colors.onInverse,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
  return result == true;
}

/// Sentinel result returned by [showVeilMuteSheet] to distinguish cancel vs unmute.
class VeilMuteChoice {
  const VeilMuteChoice(this.until);
  final DateTime? until;
}

/// Universal mute duration picker (1h, 3h, 6h, 12h, 1 day, Until I unmute).
Future<VeilMuteChoice?> showVeilMuteSheet(
  BuildContext context, {
  required bool currentlyMuted,
  String? title,
}) async {
  return showModalBottomSheet<VeilMuteChoice>(
    context: context,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final colors = ctx.veil;
      final now = DateTime.now().toUtc();
      final options = <(String, DateTime)>[
        ('1 hour', now.add(const Duration(hours: 1))),
        ('3 hours', now.add(const Duration(hours: 3))),
        ('6 hours', now.add(const Duration(hours: 6))),
        ('12 hours', now.add(const Duration(hours: 12))),
        ('1 day', now.add(const Duration(days: 1))),
        ('Until I unmute', DateTime.utc(2099, 1, 1)),
      ];

      return Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(28),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: colors.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              title ?? 'Mute notifications',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 14),
            if (currentlyMuted) ...[
              VeilTap(
                label: 'Unmute notifications',
                onTap: () => Navigator.of(ctx).pop(const VeilMuteChoice(null)),
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: colors.accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        PhosphorIconsRegular.bell,
                        size: 19,
                        color: colors.accent,
                      ),
                      const SizedBox(width: 12),
                      Text(
                        'Unmute notifications',
                        style: Theme.of(ctx).textTheme.titleSmall?.copyWith(
                          color: colors.accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            for (final (label, until) in options)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.of(ctx).pop(VeilMuteChoice(until)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        PhosphorIconsRegular.bellSlash,
                        size: 18,
                        color: colors.muted,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          label,
                          style: Theme.of(ctx).textTheme.bodyLarge,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}
