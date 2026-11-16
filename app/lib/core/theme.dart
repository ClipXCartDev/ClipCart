import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// ClipCart design system: graphite.
///
/// A dark app, because what people come here for is footage and footage looks
/// best on black. Surfaces are near-black layers rather than white cards; the
/// one strong fill is white, kept for the action that matters on a screen.
/// Colour is rare on purpose: subtitle yellow lives in the logo ([signal]) and
/// nowhere else; Pro is platinum. No gradients except the Pro badge.
class AppColors {
  // ── the strong fill: white, with near-black on it ───────────────────────
  static const brand = Color(0xFFF5F5F7);
  static const onBrand = Color(0xFF0B0B0D);
  static const brandPressed = Color(0xFFDADADF);
  static const brandTint = Color(0xFF1E1E22);     // a quiet selected fill
  static const brandTintDeep = Color(0xFF2A2A30);
  static const brandInk = Color(0xFFE4E4E7);      // text on the tint
  static const brandBorder = Color(0xFF3A3A41);
  static const brandLight = Color(0xFFF5F5F7);

  /// The logo's yellow. Only the mark and its tile use it.
  static const signal = Color(0xFFFFD23F);
  static const onSignal = Color(0xFF111113);

  // ── neutrals ────────────────────────────────────────────────────────────
  static const bg = Color(0xFF0B0B0D);            // the ground screens sit on
  static const bgAlt = Color(0xFF1A1A1E);         // tracks, placeholders
  static const surface = Color(0xFF141417);       // cards, sheets, fields
  static const surfaceHover = Color(0xFF1B1B1F);
  static const surfaceHover2 = Color(0xFF1B1B1F); // round buttons, search field
  static const line = Color(0xFF25252A);
  static const lineStrong = Color(0xFF34343A);
  static const ink = Color(0xFFF5F5F7);
  static const inkMuted = Color(0xFFA1A1AA);
  static const inkFaint = Color(0xFF77777F);
  static const inkGhost = Color(0xFF52525A);
  static const chevron = Color(0xFF52525A);

  // ── status: dark fills, light text, same hues ───────────────────────────
  static const okBg = Color(0xFF12291B), okText = Color(0xFF6EDC97), okIcon = Color(0xFF4CC983);
  static const warnBg = Color(0xFF2E230E), warnText = Color(0xFFF0BA64), warnIcon = Color(0xFFE0A040);
  // "gold" kept as a name, but it is platinum now: cool silver, not yellow
  static const goldBg = Color(0xFF1C2029), goldText = Color(0xFFC8D1E0);
  static const errBg = Color(0xFF2E1517), errText = Color(0xFFF17B82), errTextDark = Color(0xFFF5A2A7);
  static const goldAccent = Color(0xFFB4BED0);
  static const greenDot = Color(0xFF4CC983);

  // ── media ───────────────────────────────────────────────────────────────
  static const mediaPlaceholder = Color(0xFF1A1A1E);
  static const scrimModal = Color(0xAA000000);

  // ── aliases kept so existing widgets compile ────────────────────────────
  static const brandHover = brandPressed;
  static const brandSurface = brandTint;
  static const mut = inkMuted;
  static const ok = okIcon, warn = warnIcon, err = errText;
  static const gold = goldAccent, goldIcon = goldText;
  static const paper = surface;
  static const accent = brand, accent2 = brand, accentInk = brandPressed;
  static const dark = Color(0xFF141417), dark2 = Color(0xFF1B1B1F), dark3 = Color(0xFF25252A);
  static const bgDark = dark, surfaceDark = dark2;
  static const inkDark = Color(0xFFF5F5F7), mutDark = Color(0xFFA1A1AA), lineDark = dark3;
}

/// The stage: editor, player, export. The same graphite as the rest of the
/// app now, under its own name so those screens can drift if they need to.
class EdColors {
  static const brand = AppColors.brand;
  static const onBrand = AppColors.onBrand;
  static const brandPressed = AppColors.brandPressed;
  static const brandTint = AppColors.brandTint;
  static const brandTintDeep = AppColors.brandTintDeep;
  static const brandInk = AppColors.brandInk;
  static const brandBorder = AppColors.brandBorder;
  static const brandLight = AppColors.brandLight;

  static const bg = Color(0xFF0E0E10);
  static const bgAlt = Color(0xFF1A1A1E);
  static const surface = Color(0xFF17171A);
  static const surfaceHover = Color(0xFF1E1E22);
  static const surfaceHover2 = Color(0xFF232328);
  static const line = Color(0xFF2A2A30);
  static const lineStrong = Color(0xFF3A3A41);
  static const ink = AppColors.ink;
  static const inkMuted = AppColors.inkMuted;
  static const inkFaint = AppColors.inkFaint;
  static const inkGhost = AppColors.inkGhost;
  static const chevron = AppColors.chevron;

  static const okBg = AppColors.okBg, okText = AppColors.okText, okIcon = AppColors.okIcon;
  static const warnBg = AppColors.warnBg, warnText = AppColors.warnText, warnIcon = AppColors.warnIcon;
  static const goldBg = AppColors.goldBg, goldText = AppColors.goldText;
  static const errBg = AppColors.errBg, errText = AppColors.errText, errTextDark = AppColors.errTextDark;
  static const goldAccent = AppColors.goldAccent;
  static const greenDot = AppColors.greenDot;

  static const mediaPlaceholder = AppColors.mediaPlaceholder;
  static const scrimModal = AppColors.scrimModal;

  static const brandHover = brandPressed;
  static const brandSurface = brandTint;
  static const mut = inkMuted;
  static const ok = okIcon, warn = warnIcon, err = errText;
  static const gold = goldAccent, goldIcon = goldText;
  static const paper = bg;
  static const accent = brand, accent2 = brandLight, accentInk = brandPressed;
  static const dark = Color(0xFF0E0E10), dark2 = Color(0xFF17171A), dark3 = Color(0xFF2A2A30);
  static const bgDark = dark, surfaceDark = dark2;
  static const inkDark = AppColors.inkDark, mutDark = AppColors.mutDark, lineDark = dark3;
}

/// Corner radius.
class R {
  static const phone = 44.0;
  static const sheet = 24.0;
  static const editor = 22.0;
  static const large = 18.0;      // cards
  static const media = 14.0;      // clip cards, list items
  static const thumb = 12.0;
  static const button = 16.0;     // primary buttons
  static const inner = 12.0;      // fields, small buttons
  static const tile = 10.0;
  static const pill = 999.0;
  static const sm = inner, card = thumb;
  static double get surface => media;
}

/// Fixed heights.
class H {
  static const statusBar = 52.0;
  static const nav = 54.0;
  static const header = 52.0;
  static const editorBar = 48.0;
  static const primaryBtn = 50.0;
  static const ghostBtn = 42.0;
  static const compactBtn = 44.0;
  static const editorPill = 36.0;
  static const field = 48.0;
  static const smallField = 44.0;
  static const searchField = 46.0;
  static const iconBtn = 40.0;
  static const mediaIconBtn = 36.0;
  static const tabBar = 64.0;
}

/// UI face: friendly, plain, readable at small sizes.
const kSans = 'Figtree';
/// Display face: condensed and heavy, for the few numbers that are the point
/// of a screen.
const kDisplay = 'AntonDisplay';
// There is no mono face: numbers are set in the UI face.
const kMono = kSans;

/// Type scale.
class T {
  static const _s = kSans;
  static const display = TextStyle(fontFamily: _s, fontSize: 32, height: 1.08, fontWeight: FontWeight.w700, letterSpacing: -1.1, color: AppColors.ink);
  static const screenTitle = TextStyle(fontFamily: _s, fontSize: 24, height: 1.1, fontWeight: FontWeight.w700, letterSpacing: -0.6, color: AppColors.ink);
  static const pageTitle = TextStyle(fontFamily: _s, fontSize: 19, height: 1.15, fontWeight: FontWeight.w700, letterSpacing: -0.4, color: AppColors.ink);
  static const section = TextStyle(fontFamily: _s, fontSize: 17, height: 1.15, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: AppColors.ink);
  static const cardTitle = TextStyle(fontFamily: _s, fontSize: 15, height: 1.25, fontWeight: FontWeight.w700, color: AppColors.ink);
  static const rowLabel = TextStyle(fontFamily: _s, fontSize: 15, height: 1.2, fontWeight: FontWeight.w600, color: AppColors.ink);
  static const body = TextStyle(fontFamily: _s, fontSize: 15, height: 1.5, fontWeight: FontWeight.w400, color: AppColors.inkMuted);
  static const bodySmall = TextStyle(fontFamily: _s, fontSize: 13, height: 1.4, fontWeight: FontWeight.w400, color: AppColors.inkMuted);
  static const fieldLabel = TextStyle(fontFamily: _s, fontSize: 13, height: 1.2, fontWeight: FontWeight.w600, color: AppColors.inkMuted);
  static const caption = TextStyle(fontFamily: _s, fontSize: 12, height: 1.25, fontWeight: FontWeight.w500, color: AppColors.inkFaint);
  static const badge = TextStyle(fontFamily: _s, fontSize: 11, height: 1.0, fontWeight: FontWeight.w700);
  static const tab = TextStyle(fontFamily: _s, fontSize: 12, height: 1.0, fontWeight: FontWeight.w600);
  static const eyebrow = TextStyle(fontFamily: _s, fontSize: 13, height: 1.2, fontWeight: FontWeight.w600, color: AppColors.inkMuted);
  static const data = TextStyle(fontFamily: _s, fontSize: 13, height: 1.0, fontWeight: FontWeight.w600, color: AppColors.ink);
  static const dataMuted = TextStyle(fontFamily: _s, fontSize: 12, height: 1.0, fontWeight: FontWeight.w500, color: AppColors.inkFaint);
  static const price = TextStyle(fontFamily: _s, fontSize: 20, height: 1.0, fontWeight: FontWeight.w700, color: AppColors.ink);
  /// A number that is the point of the screen (a balance).
  static const bigNumber = TextStyle(fontFamily: kDisplay, fontSize: 52, height: 1.0, color: AppColors.ink);
}

TextStyle eyebrow([Color color = AppColors.inkMuted]) => T.eyebrow.copyWith(color: color);

/// Kept for old call sites; the design has no gradients.
const brandGradient = LinearGradient(colors: [AppColors.brand, AppColors.brand]);
const coralGradient = brandGradient;

ThemeData buildTheme([Brightness brightness = Brightness.light]) =>
    brightness == Brightness.dark ? buildStageTheme() : _lightTheme();

ThemeData _lightTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.brand,
    brightness: Brightness.dark,
    primary: AppColors.ink,
    onPrimary: AppColors.bg,
    secondary: AppColors.brand,
    onSecondary: AppColors.onBrand,
    surface: AppColors.surface,
    onSurface: AppColors.ink,
    error: AppColors.errText,
    onError: AppColors.bg,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.bg,
    fontFamily: kSans,
    cardColor: AppColors.surface,
    dividerColor: AppColors.line,
    textTheme: _textTheme(),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.bg,
      foregroundColor: AppColors.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: T.pageTitle,
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.brand,
        foregroundColor: AppColors.onBrand,
        disabledBackgroundColor: AppColors.bgAlt,
        disabledForegroundColor: AppColors.inkFaint,
        minimumSize: const Size.fromHeight(H.primaryBtn),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.button)),
        textStyle: const TextStyle(fontFamily: kSans, fontWeight: FontWeight.w700, fontSize: 16),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.ink,
        backgroundColor: AppColors.surface,
        minimumSize: const Size.fromHeight(H.field),
        side: const BorderSide(color: AppColors.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.button)),
        textStyle: const TextStyle(fontFamily: kSans, fontWeight: FontWeight.w700, fontSize: 16),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.ink,
        textStyle: const TextStyle(fontFamily: kSans, fontWeight: FontWeight.w700),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      hintStyle: const TextStyle(color: AppColors.inkFaint, fontSize: 15, fontWeight: FontWeight.w400),
      labelStyle: T.fieldLabel,
      floatingLabelStyle: const TextStyle(color: AppColors.ink, fontWeight: FontWeight.w600),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: AppColors.line)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: AppColors.line)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: AppColors.ink, width: 1.5)),
      errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: AppColors.errText)),
      focusedErrorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: AppColors.errText, width: 1.5)),
    ),
    textSelectionTheme: const TextSelectionThemeData(cursorColor: AppColors.ink, selectionHandleColor: AppColors.ink, selectionColor: AppColors.lineStrong),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: AppColors.ink),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.ink,
      contentTextStyle: TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.bg),
      behavior: SnackBarBehavior.floating,
    ),
    dividerTheme: const DividerThemeData(color: AppColors.line, thickness: 1, space: 1),
    splashColor: AppColors.bgAlt,
    highlightColor: Colors.transparent,
  );
}

/// The editor's and player's theme: the same accent on a dark stage, so the
/// Material controls inside them (sliders, switches, dialogs) are dark too.
/// Light status bar icons: the whole app is dark now.
const kAppOverlay = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarColor: AppColors.bg,
  systemNavigationBarIconBrightness: Brightness.light,
);

/// Light status bar icons over the black stage (player, editor, export).
const kStageOverlay = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarColor: Color(0xFF000000),
  systemNavigationBarIconBrightness: Brightness.light,
);

ThemeData buildStageTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: EdColors.brand,
    brightness: Brightness.dark,
    primary: EdColors.brand,
    onPrimary: EdColors.onBrand,
    secondary: EdColors.brand,
    onSecondary: EdColors.onBrand,
    surface: EdColors.surface,
    onSurface: EdColors.ink,
    error: EdColors.errText,
    onError: Colors.white,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: EdColors.bg,
    fontFamily: kSans,
    cardColor: EdColors.surface,
    dividerColor: EdColors.line,
    appBarTheme: const AppBarTheme(
      backgroundColor: EdColors.bg,
      foregroundColor: EdColors.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontFamily: kSans, fontSize: 17, fontWeight: FontWeight.w700, color: EdColors.ink),
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: EdColors.brand,
        foregroundColor: EdColors.onBrand,
        disabledBackgroundColor: EdColors.lineStrong,
        minimumSize: const Size.fromHeight(H.primaryBtn),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.button)),
        textStyle: const TextStyle(fontFamily: kSans, fontWeight: FontWeight.w700, fontSize: 16),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: EdColors.ink, textStyle: const TextStyle(fontFamily: kSans, fontWeight: FontWeight.w700)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: EdColors.surface,
      hintStyle: const TextStyle(color: EdColors.inkFaint),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: EdColors.line)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: EdColors.line)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(R.inner), borderSide: const BorderSide(color: EdColors.brand, width: 1.5)),
    ),
    textSelectionTheme: const TextSelectionThemeData(cursorColor: EdColors.brand, selectionHandleColor: EdColors.brand),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: EdColors.ink,
      contentTextStyle: TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w600, color: EdColors.bg),
      behavior: SnackBarBehavior.floating,
    ),
    dividerTheme: const DividerThemeData(color: EdColors.line, thickness: 1, space: 1),
    highlightColor: Colors.transparent,
  );
}

// bodyLarge is what a TextField types in, so it is full ink, not the muted
// colour of running body text
TextTheme _textTheme() => TextTheme(
      displayLarge: T.display,
      headlineMedium: T.screenTitle,
      titleLarge: T.pageTitle,
      titleMedium: T.section,
      bodyLarge: T.body.copyWith(color: AppColors.ink),
      bodyMedium: T.bodySmall,
      labelLarge: T.rowLabel,
      labelSmall: T.eyebrow,
    );

/// Screen title block.
class ScreenHeader extends StatelessWidget {
  const ScreenHeader({super.key, required this.title, this.subtitle, this.trailing});
  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, style: T.screenTitle),
            if (subtitle != null)
              Padding(padding: const EdgeInsets.only(top: 3), child: Text(subtitle!, style: T.bodySmall)),
          ]),
        ),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

/// A white card on the grey ground - no border, no shadow.
class DesignCard extends StatelessWidget {
  const DesignCard({super.key, required this.child, this.padding = const EdgeInsets.all(14), this.onTap, this.radius = R.large});
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? Padding(padding: padding, child: child) : InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
  }
}

/// Status pill - the label carries the meaning, the colour backs it up.
class StatusPill extends StatelessWidget {
  const StatusPill(this.label, this.bg, this.fg, {super.key});
  final String label;
  final Color bg, fg;

  factory StatusPill.ok(String l) => StatusPill(l, AppColors.okBg, AppColors.okText);
  factory StatusPill.warn(String l) => StatusPill(l, AppColors.warnBg, AppColors.warnText);
  factory StatusPill.err(String l) => StatusPill(l, AppColors.errBg, AppColors.errText);
  factory StatusPill.gold(String l) => StatusPill(l, AppColors.goldBg, AppColors.goldText);
  factory StatusPill.neutral(String l) => StatusPill(l, AppColors.bgAlt, AppColors.inkMuted);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(R.pill)),
        child: Text(label, style: T.badge.copyWith(color: fg)),
      );
}
