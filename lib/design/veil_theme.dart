import 'package:flutter/material.dart';

/// Veil monochrome-first palette:
/// - Light mode: WhatsApp/iOS-style soft gray background (#F2F3F5) with crisp
///   deep white borderless cards, inputs, and buttons (#FFFFFF), and sleek black
///   primary controls (#111315).
/// - Dark mode: Deep charcoal canvas (#0B0E11) with elevated clean surfaces (#161B20).
/// - Semantic green (`accent`) is reserved strictly for trust/status accents:
///   encryption lock, new contact action, online dot, and seen double-ticks.
@immutable
class VeilColors extends ThemeExtension<VeilColors> {
  const VeilColors({
    required this.background,
    required this.surface,
    required this.chatBackground,
    required this.foreground,
    required this.muted,
    required this.border,
    required this.accent,
    required this.onAccent,
    required this.outgoingBubble,
    required this.incomingBubble,
    required this.onOutgoing,
    required this.danger,
  });

  static const dark = VeilColors(
    background: Color(0xFF0D1117),
    surface: Color(0xFF161D26),
    chatBackground: Color(0xFF0A0F14),
    foreground: Color(0xFFF0F4F8),
    muted: Color(0xFF8B9BB0),
    border: Color(0xFF232F3E),
    accent: Color(0xFF22C55E),
    onAccent: Color(0xFF052E16),
    outgoingBubble: Color(0xFF115E49),
    incomingBubble: Color(0xFF1B2430),
    onOutgoing: Color(0xFFF3FBF7),
    danger: Color(0xFFF87171),
  );

  static const light = VeilColors(
    background: Color(0xFFF3F5F7),
    surface: Color(0xFFFFFFFF),
    chatBackground: Color(0xFFECEFE9),
    foreground: Color(0xFF18222F),
    muted: Color(0xFF64748B),
    border: Color(0xFFE2E8F0),
    accent: Color(0xFF0E9F6E),
    onAccent: Color(0xFFFFFFFF),
    outgoingBubble: Color(0xFF0F7A5A),
    incomingBubble: Color(0xFFFFFFFF),
    onOutgoing: Color(0xFFFFFFFF),
    danger: Color(0xFFDC2626),
  );

  final Color background;
  final Color surface;
  final Color chatBackground;
  final Color foreground;
  final Color muted;
  final Color border;
  final Color accent;
  final Color onAccent;
  final Color outgoingBubble;
  final Color incomingBubble;
  final Color onOutgoing;
  final Color danger;

  /// Primary interactive color (rich slate-emerald on light, emerald on dark).
  Color get inverse => foreground.computeLuminance() > 0.5
      ? const Color(0xFF22C55E)
      : const Color(0xFF0F7A5A);
  Color get onInverse => foreground.computeLuminance() > 0.5
      ? const Color(0xFF052E16)
      : const Color(0xFFFFFFFF);

  static VeilColors of(BuildContext context) =>
      Theme.of(context).extension<VeilColors>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  VeilColors copyWith({
    Color? background,
    Color? surface,
    Color? chatBackground,
    Color? foreground,
    Color? muted,
    Color? border,
    Color? accent,
    Color? onAccent,
    Color? outgoingBubble,
    Color? incomingBubble,
    Color? onOutgoing,
    Color? danger,
  }) => VeilColors(
    background: background ?? this.background,
    surface: surface ?? this.surface,
    chatBackground: chatBackground ?? this.chatBackground,
    foreground: foreground ?? this.foreground,
    muted: muted ?? this.muted,
    border: border ?? this.border,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
    outgoingBubble: outgoingBubble ?? this.outgoingBubble,
    incomingBubble: incomingBubble ?? this.incomingBubble,
    onOutgoing: onOutgoing ?? this.onOutgoing,
    danger: danger ?? this.danger,
  );

  @override
  VeilColors lerp(covariant VeilColors? other, double t) {
    if (other == null) return this;
    return VeilColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      chatBackground: Color.lerp(chatBackground, other.chatBackground, t)!,
      foreground: Color.lerp(foreground, other.foreground, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      border: Color.lerp(border, other.border, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      outgoingBubble: Color.lerp(outgoingBubble, other.outgoingBubble, t)!,
      incomingBubble: Color.lerp(incomingBubble, other.incomingBubble, t)!,
      onOutgoing: Color.lerp(onOutgoing, other.onOutgoing, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
    );
  }
}

extension VeilContext on BuildContext {
  VeilColors get veil => VeilColors.of(this);
}

abstract final class VeilTheme {
  static ThemeData get dark => _build(Brightness.dark, VeilColors.dark);
  static ThemeData get light => _build(Brightness.light, VeilColors.light);

  static ThemeData _build(Brightness brightness, VeilColors colors) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: colors.inverse,
      onPrimary: colors.onInverse,
      secondary: colors.accent,
      onSecondary: colors.onAccent,
      tertiary: colors.accent,
      onTertiary: colors.onAccent,
      error: colors.danger,
      onError: Colors.white,
      errorContainer: colors.surface,
      onErrorContainer: colors.danger,
      surface: colors.background,
      onSurface: colors.foreground,
      onSurfaceVariant: colors.muted,
      surfaceContainerLowest: colors.background,
      surfaceContainerLow: colors.surface,
      surfaceContainer: colors.surface,
      surfaceContainerHigh: colors.surface,
      surfaceContainerHighest: colors.surface,
      surfaceTint: Colors.transparent,
      outline: Colors.transparent,
      outlineVariant: colors.border,
      inverseSurface: colors.foreground,
      onInverseSurface: colors.background,
      inversePrimary: colors.accent,
      shadow: Colors.transparent,
      scrim: Colors.black,
    );
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: 'Manrope',
      scaffoldBackgroundColor: colors.background,
      canvasColor: colors.background,
      cardColor: colors.surface,
      dividerColor: colors.border,
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      focusColor: Colors.transparent,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeUpwardsPageTransitionsBuilder(),
        },
      ),
      extensions: [colors],
    );
    final text = base.textTheme.apply(
      bodyColor: colors.foreground,
      displayColor: colors.foreground,
    );
    final borderless = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide.none,
    );
    return base.copyWith(
      textTheme: text.copyWith(
        displayLarge: text.displayLarge?.copyWith(
          fontSize: 40,
          height: 1.12,
          fontWeight: FontWeight.w600,
          letterSpacing: -1.8,
        ),
        displayMedium: text.displayMedium?.copyWith(
          fontSize: 36,
          height: 1.14,
          fontWeight: FontWeight.w600,
          letterSpacing: -1.5,
        ),
        displaySmall: text.displaySmall?.copyWith(
          fontSize: 32,
          height: 1.16,
          fontWeight: FontWeight.w600,
          letterSpacing: -1.2,
        ),
        headlineLarge: text.headlineLarge?.copyWith(
          fontSize: 28,
          height: 1.2,
          fontWeight: FontWeight.w600,
          letterSpacing: -.8,
        ),
        headlineMedium: text.headlineMedium?.copyWith(
          fontSize: 24,
          height: 1.25,
          fontWeight: FontWeight.w600,
          letterSpacing: -.6,
        ),
        headlineSmall: text.headlineSmall?.copyWith(
          fontSize: 22,
          height: 1.25,
          fontWeight: FontWeight.w700,
          letterSpacing: -.45,
        ),
        titleLarge: text.titleLarge?.copyWith(
          fontSize: 18,
          height: 1.35,
          fontWeight: FontWeight.w600,
          letterSpacing: -.35,
        ),
        titleMedium: text.titleMedium?.copyWith(
          fontSize: 15.5,
          height: 1.35,
          fontWeight: FontWeight.w600,
          letterSpacing: -.2,
        ),
        bodyLarge: text.bodyLarge?.copyWith(
          fontSize: 15,
          height: 1.5,
          letterSpacing: -.1,
        ),
        bodyMedium: text.bodyMedium?.copyWith(
          fontSize: 14.5,
          height: 1.45,
          letterSpacing: -.1,
        ),
        bodySmall: text.bodySmall?.copyWith(fontSize: 12.5, height: 1.45),
        labelLarge: text.labelLarge?.copyWith(
          fontSize: 14,
          height: 1.35,
          fontWeight: FontWeight.w600,
          letterSpacing: .1,
        ),
        labelMedium: text.labelMedium?.copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.1,
        ),
        labelSmall: text.labelSmall?.copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.2,
        ),
      ),
      iconTheme: IconThemeData(color: colors.foreground, size: 22),
      primaryIconTheme: IconThemeData(color: colors.onInverse, size: 22),
      appBarTheme: AppBarThemeData(
        backgroundColor: colors.background,
        foregroundColor: colors.foreground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 64,
        backgroundColor: colors.surface,
        indicatorColor: colors.accent.withValues(alpha: .14),
        elevation: 0,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: 'Manrope',
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? colors.accent : colors.muted,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? colors.accent : colors.muted,
            size: 22,
          );
        }),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colors.inverse,
        foregroundColor: colors.onInverse,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: colors.surface,
        floatingLabelBehavior: FloatingLabelBehavior.never,
        isDense: true,
        hintStyle: TextStyle(color: colors.muted, fontSize: 14.5),
        labelStyle: TextStyle(color: colors.muted, fontSize: 14.5),
        errorStyle: TextStyle(
          color: colors.danger,
          fontSize: 12,
          height: 1.5,
        ),
        counterStyle: TextStyle(color: colors.muted, fontSize: 11),
        errorMaxLines: 3,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: borderless,
        enabledBorder: borderless,
        disabledBorder: borderless,
        focusedBorder: borderless,
        errorBorder: borderless,
        focusedErrorBorder: borderless,
        prefixIconColor: colors.muted,
        suffixIconColor: colors.muted,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colors.foreground,
        selectionColor: colors.foreground.withValues(alpha: .16),
        selectionHandleColor: colors.foreground,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        modalBackgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: colors.foreground,
        contentTextStyle: TextStyle(
          color: colors.surface,
          fontFamily: 'Manrope',
          height: 1.45,
        ),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: colors.foreground,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: TextStyle(color: colors.surface, fontSize: 12),
      ),
      dividerTheme: DividerThemeData(color: colors.border, thickness: 1),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colors.foreground,
        linearTrackColor: colors.border,
        circularTrackColor: colors.border,
      ),
    );
  }
}
