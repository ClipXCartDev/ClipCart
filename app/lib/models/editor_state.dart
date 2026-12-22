import 'package:flutter/material.dart';

import 'video_geometry.dart';

enum TextAlignH { left, center, right }

/// One-tap "caption look" motion presets applied to a text/sticker overlay.
/// Drives the in/out animation in both the live preview and the FFmpeg export.
enum OverlayAnim {
  none,
  fade, // simple opacity fade in/out
  popIn, // scale from 0 → 1 with a slight overshoot (bouncy)
  slideUp, // rise up + fade in
  slideDown,
  zoomIn, // scale from big → normal
  bounce, // pop with a spring settle
  typewriter, // reveal left→right (approximated by a wipe)
  shake, // quick jitter on entry (attention grab)
  pulse, // gentle continuous scale breathing
}

extension OverlayAnimMeta on OverlayAnim {
  String get label => switch (this) {
        OverlayAnim.none => 'None',
        OverlayAnim.fade => 'Fade',
        OverlayAnim.popIn => 'Pop',
        OverlayAnim.slideUp => 'Slide up',
        OverlayAnim.slideDown => 'Slide down',
        OverlayAnim.zoomIn => 'Zoom',
        OverlayAnim.bounce => 'Bounce',
        OverlayAnim.typewriter => 'Type',
        OverlayAnim.shake => 'Shake',
        OverlayAnim.pulse => 'Pulse',
      };
  IconData get icon => switch (this) {
        OverlayAnim.none => Icons.block,
        OverlayAnim.fade => Icons.gradient,
        OverlayAnim.popIn => Icons.bubble_chart,
        OverlayAnim.slideUp => Icons.arrow_upward,
        OverlayAnim.slideDown => Icons.arrow_downward,
        OverlayAnim.zoomIn => Icons.zoom_in,
        OverlayAnim.bounce => Icons.sports_basketball,
        OverlayAnim.typewriter => Icons.keyboard,
        OverlayAnim.shake => Icons.vibration,
        OverlayAnim.pulse => Icons.favorite,
      };
}

/// Part of a layer's words in a colour of their own: [start, end) in the
/// layer's text, as UTF-16 offsets — the same units a text field's selection
/// is in, so a selection becomes a run without translation.
class ColorRun {
  const ColorRun(this.start, this.end, this.color);
  final int start, end;
  final int color; // ARGB

  List<int> toJson() => [start, end, color];

  static ColorRun? fromJson(Object? j) {
    if (j is! List || j.length < 3) return null;
    final a = j[0], b = j[1], c = j[2];
    if (a is! num || b is! num || c is! num) return null;
    return ColorRun(a.toInt(), b.toInt(), c.toInt());
  }

  @override
  bool operator ==(Object other) =>
      other is ColorRun && other.start == start && other.end == end && other.color == color;
  @override
  int get hashCode => Object.hash(start, end, color);
  @override
  String toString() => 'ColorRun($start, $end, ${color.toRadixString(16)})';
}

/// Where a layer's centre lands once the layer is kept inside the frame.
///
/// The layer is centred on [center] unless that would push part of it past
/// an edge, in which case it sits against that edge; one wider than the
/// frame is centred. The editor, the player and the export all place text
/// by this rule, so a caption dragged to the edge is exactly where it shows
/// and exactly where it renders.
double keepInside(double center, double extent, double frame) {
  if (extent >= frame) return frame / 2;
  final half = extent / 2;
  return center.clamp(half, frame - half).toDouble();
}

/// The frame height text sizes are given against.
///
/// A size is the pixel height it would have on a frame this tall, so on any
/// frame: pixels = size x scale, scale = frame height / [kRefFrameHeight] -
/// the client's own formula. Sizes used to be pixels of whatever file was
/// being edited, which made the same number a different size on every clip
/// and between the editor, the player and the export.
const double kRefFrameHeight = 1920;

/// Sizes written before [kRefFrameHeight], read as pixels of a vertical 720p
/// preview (1280 tall): what the built-in and admin caption presets were set
/// against.
const double kLegacyPresetToRef = kRefFrameHeight / 1280;

/// How wide a caption may run before it wraps, as a share of the frame.
/// The editor wraps at this width and the export lays the text out to it.
const double kTextMaxWidthFrac = 0.92;

/// One timed, positioned subtitle layer. dx/dy are 0..1 fractions of the canvas
/// (center of the text). scale multiplies fontSize; stroke + bg are burned on export.
class SubtitleSegment {
  SubtitleSegment({
    required this.text,
    required this.start,
    required this.end,
    this.fontFamily,
    this.fontFilePath,
    this.color = 0xFFFFFFFF,
    this.fontSize = 64,
    this.dx = 0.5,
    this.dy = 0.82,
    this.scale = 1.0,
    this.rotation = 0.0,
    this.strokeWidth = 0,
    this.strokeColor = 0xFF000000,
    // A caption arrives plain. The presets are there for a look; applying
    // one unasked means the first thing a user does is take it off.
    this.bgEnabled = false,
    this.bgColor = 0x80000000,
    this.align = TextAlignH.center,
    this.z = 0,
    this.hidden = false,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.anim = OverlayAnim.none,
    this.letterSpacing = 0,
    this.lineHeight = 1.15,
    this.bold = true,
    this.italic = false,
    this.shadow = false,
    this.shadowColor = 0xFF000000,
    this.shadowOpacity = 1.0,
    this.shadowBlur = 0.5,
    this.shadowDistance = 0.0,
    this.shadowAngle = 45.0,
    this.opacity = 1.0,
    this.locked = false,
    this.kind = 'text',
    this.line = 0,
    List<ColorRun>? runs,
  }) : runs = runs ?? [];

  /// Which add-menu button produced this layer: title, text, handle (the
  /// page's logo, as text), cta or outro. They are all the same object, so
  /// without the tag they all read as plain text and collapse into one group
  /// in the timeline and layers sheet.
  String kind;

  /// Words coloured apart from the rest. Highlighting one word of a title and
  /// picking a colour used to recolour the whole title, which is not what a
  /// highlight means anywhere else.
  List<ColorRun> runs;

  /// Which timeline line this caption was put on.
  ///
  /// Captions that never coincide share a line automatically, which is right
  /// for one person talking. It is wrong for two: a reply that happens to fall
  /// in a gap would land in the first speaker's line and read as theirs. So the
  /// line is the author's to choose, and the automatic packing happens inside
  /// whichever line they chose.
  int line;

  String text;
  double start; // seconds
  double end; // seconds
  String? fontFamily;
  String? fontFilePath;
  int color; // ARGB
  double fontSize; // base size against a kRefFrameHeight-tall frame (before scale)
  double dx; // 0..1 center X on canvas
  double dy; // 0..1 center Y on canvas
  double scale; // user pinch scale multiplier
  double rotation; // radians
  double strokeWidth; // outline width in video px (0 = none)
  int strokeColor; // ARGB outline
  bool bgEnabled; // background box behind text
  int bgColor; // ARGB box color (alpha honoured)
  TextAlignH align;
  double z; // stacking order (higher = on top)
  bool hidden; // layer visibility
  double fadeIn; // seconds, 0 = none
  double fadeOut; // seconds, 0 = none
  OverlayAnim anim; // one-tap motion preset
  double letterSpacing; // extra px between letters
  double lineHeight; // line-height multiplier
  bool bold;
  bool italic;
  bool shadow; // soft drop shadow (enabled flag)
  // Drop-shadow parameters (client §5 shadow presets). Distance is a 0..20 value
  // rendered as (distance/100 * size)px offset; blur is a 0..1 fraction of size.
  int shadowColor; // ARGB shadow colour
  double shadowOpacity; // 0..1
  double shadowBlur; // 0..1 (fraction of font size → blur radius)
  double shadowDistance; // 0..20 (→ offset px = distance/100 * size)
  double shadowAngle; // degrees (offset direction)
  double opacity; // 0..1 layer opacity (multiplies fade/anim opacity)
  bool locked; // when true the layer can't be moved/scaled/resized/deleted

  double get effectiveSize => fontSize * scale;
  Color get uiColor => Color(color);

  /// Preview opacity multiplier at time [t] given this segment's fade in/out.
  double opacityAt(double t) {
    var a = 1.0;
    if (fadeIn > 0 && t < start + fadeIn) a = ((t - start) / fadeIn).clamp(0.0, 1.0);
    if (fadeOut > 0 && t > end - fadeOut) a = math_min(a, ((end - t) / fadeOut).clamp(0.0, 1.0));
    return a.clamp(0.0, 1.0);
  }

  /// Live-preview transform (opacity, scale, dx/dy offset) for the animation preset.
  AnimFrame animAt(double t) => computeAnim(anim, t, start, end);

  SubtitleSegment copy() => SubtitleSegment(
        text: text, start: start, end: end, fontFamily: fontFamily,
        fontFilePath: fontFilePath, color: color, fontSize: fontSize, dx: dx, dy: dy,
        scale: scale, rotation: rotation, strokeWidth: strokeWidth, strokeColor: strokeColor,
        bgEnabled: bgEnabled, bgColor: bgColor, align: align, z: z, hidden: hidden,
        fadeIn: fadeIn, fadeOut: fadeOut, anim: anim,
        letterSpacing: letterSpacing, lineHeight: lineHeight, bold: bold, italic: italic, shadow: shadow,
        shadowColor: shadowColor, shadowOpacity: shadowOpacity, shadowBlur: shadowBlur,
        shadowDistance: shadowDistance, shadowAngle: shadowAngle,
        opacity: opacity, locked: locked, kind: kind, line: line,
        runs: [...runs],
      );

  /// The keys of [toJson] that make up how a caption looks and where it sits:
  /// everything but its words, its timing, its kind and its place in the stack.
  static const styleKeys = [
    'ff', 'fp', 'c', 'fs', 'dx', 'dy', 'sc', 'rot', 'sw', 'scol', 'bg', 'bgc', 'al',
    'fi', 'fo', 'an', 'ls', 'lh', 'bo', 'it', 'sh', 'shc', 'sho', 'shb', 'shd', 'sha', 'op', 'ln',
  ];

  /// Take on [changed] (keys from [styleKeys]) and keep everything else.
  void adoptStyle(Map<String, dynamic> changed) {
    if (changed.isEmpty) return;
    final t = SubtitleSegment.fromJson({...toJson(), ...changed});
    fontFamily = t.fontFamily;
    fontFilePath = t.fontFilePath;
    color = t.color;
    fontSize = t.fontSize;
    dx = t.dx;
    dy = t.dy;
    scale = t.scale;
    rotation = t.rotation;
    strokeWidth = t.strokeWidth;
    strokeColor = t.strokeColor;
    bgEnabled = t.bgEnabled;
    bgColor = t.bgColor;
    align = t.align;
    fadeIn = t.fadeIn;
    fadeOut = t.fadeOut;
    anim = t.anim;
    letterSpacing = t.letterSpacing;
    lineHeight = t.lineHeight;
    bold = t.bold;
    italic = t.italic;
    shadow = t.shadow;
    shadowColor = t.shadowColor;
    shadowOpacity = t.shadowOpacity;
    shadowBlur = t.shadowBlur;
    shadowDistance = t.shadowDistance;
    shadowAngle = t.shadowAngle;
    opacity = t.opacity;
    line = t.line;
  }

  /// Change the words, carrying any coloured words along with them.
  ///
  /// Typing goes through here so a coloured word stays coloured when text is
  /// added before it, grows when typed into, and goes when it is deleted.
  void setText(String v) {
    if (runs.isNotEmpty) runs = remapRuns(runs, text, v);
    text = v;
  }

  /// Colour [start, end) of the text, over whatever colour it had.
  ///
  /// Picking the layer's own colour for a range clears the range back to it,
  /// so a highlight can always be undone by choosing the base colour again.
  void colorRange(int start, int end, int color) {
    final a = start.clamp(0, text.length), b = end.clamp(0, text.length);
    if (b <= a) return;
    final kept = <ColorRun>[];
    for (final r in runs) {
      if (r.end <= a || r.start >= b) {
        kept.add(r);
        continue;
      }
      if (r.start < a) kept.add(ColorRun(r.start, a, r.color));
      if (r.end > b) kept.add(ColorRun(b, r.end, r.color));
    }
    if (color != this.color) kept.add(ColorRun(a, b, color));
    kept.sort((x, y) => x.start.compareTo(y.start));
    // neighbours in one colour are one run
    final merged = <ColorRun>[];
    for (final r in kept) {
      if (merged.isNotEmpty && merged.last.end == r.start && merged.last.color == r.color) {
        merged[merged.length - 1] = ColorRun(merged.last.start, r.end, r.color);
      } else {
        merged.add(r);
      }
    }
    runs = merged;
  }

  /// The colour [offset] is drawn in.
  int colorAt(int offset) {
    for (final r in runs) {
      if (offset >= r.start && offset < r.end) return r.color;
    }
    return color;
  }

  /// The words as one span: [base] for the whole, with each coloured run
  /// overriding only its colour. Preview and export both draw from this, so
  /// a highlighted word cannot show in one and not the other.
  TextSpan richSpan(TextStyle base) {
    final t = text.isEmpty ? 'Text' : text;
    final valid = text.isEmpty ? const <ColorRun>[] : _validRuns();
    if (valid.isEmpty) return TextSpan(text: t, style: base);
    final kids = <TextSpan>[];
    var at = 0;
    for (final r in valid) {
      if (r.start > at) kids.add(TextSpan(text: t.substring(at, r.start)));
      kids.add(TextSpan(text: t.substring(r.start, r.end), style: TextStyle(color: Color(r.color))));
      at = r.end;
    }
    if (at < t.length) kids.add(TextSpan(text: t.substring(at)));
    return TextSpan(style: base, children: kids);
  }

  /// Runs clipped to the text, in order, never overlapping. Saved data is
  /// not trusted to be tidy: a run past the end would throw on substring.
  List<ColorRun> _validRuns() {
    final n = text.length;
    final sorted = [...runs]..sort((a, b) => a.start.compareTo(b.start));
    final out = <ColorRun>[];
    var floor = 0;
    for (final r in sorted) {
      final a = r.start.clamp(floor, n), b = r.end.clamp(0, n);
      if (b <= a) continue;
      out.add(ColorRun(a, b, r.color));
      floor = b;
    }
    return out;
  }

  /// Carry [runs] from [oldText] over to [newText].
  ///
  /// The edit is found as the stretch between the longest common start and
  /// the longest common end of the two texts. A run before it stays, a run
  /// after it moves by the change in length, and a run that overlaps it
  /// stretches over whatever replaced it. A run left empty is dropped.
  static List<ColorRun> remapRuns(List<ColorRun> runs, String oldText, String newText) {
    if (runs.isEmpty || oldText == newText) return [...runs];
    final ol = oldText.length, nl = newText.length;
    final shorter = ol < nl ? ol : nl;
    var p = 0;
    while (p < shorter && oldText.codeUnitAt(p) == newText.codeUnitAt(p)) {
      p++;
    }
    var q = 0;
    while (q < ol - p && q < nl - p && oldText.codeUnitAt(ol - 1 - q) == newText.codeUnitAt(nl - 1 - q)) {
      q++;
    }
    final oldEnd = ol - q, newEnd = nl - q, delta = nl - ol;
    int mapStart(int x) => x <= p ? x : (x >= oldEnd ? x + delta : p);
    int mapEnd(int x) => x <= p ? x : (x >= oldEnd ? x + delta : newEnd);
    final out = <ColorRun>[];
    for (final r in runs) {
      final a = mapStart(r.start).clamp(0, nl), b = mapEnd(r.end).clamp(0, nl);
      if (b > a) out.add(ColorRun(a, b, r.color));
    }
    return out;
  }

  /// Work out what a layer saved before kinds existed actually is.
  ///
  /// Projects written by earlier builds carry no tag, and defaulting them all
  /// to plain text would show every logo, handle, CTA and outro ever made as a
  /// Text layer. The presets each left a recognisable fingerprint — the logo its
  /// corner position, the others their distinctive background — so the tag can
  /// be recovered once, on load, instead of being lost.
  /// Drafts and published clips written while Logo was its own tool carry
  /// `logo`. Nothing makes that layer any more, so it is read as a handle.
  static String _migrateKind(String k) => k == 'logo' ? 'handle' : k;

  static String _inferKind(Map<String, dynamic> j) {
    double num_(String k, [double d = -1]) => (j[k] as num?)?.toDouble() ?? d;
    bool near(double a, double b) => (a - b).abs() < 0.02;
    final dx = num_('dx'), dy = num_('dy');
    final bgc = (j['bgc'] as int?) ?? 0;
    final text = (j['t'] as String?) ?? '';
    // The Logo tool was a second way to stamp the page's name, which is what
    // the handle already is. One tool now, so an old logo mark comes back as
    // the handle it always was - in the place its author left it.
    if (near(dx, 0.20) && near(dy, 0.07)) return 'handle';
    if (bgc == 0xFF0E9E6E) return 'cta';
    if (bgc == 0xE60B0A0C) return 'outro';
    if (text.startsWith('@') && near(dy, 0.93)) return 'handle';
    return 'text';
  }

  Map<String, dynamic> toJson() => {
        't': text, 's': start, 'e': end, 'ff': fontFamily, 'fp': fontFilePath,
        'c': color, 'fs': fontSize, 'dx': dx, 'dy': dy, 'sc': scale, 'rot': rotation,
        'sw': strokeWidth, 'scol': strokeColor, 'bg': bgEnabled, 'bgc': bgColor, 'al': align.index, 'z': z, 'hid': hidden,
        'fi': fadeIn, 'fo': fadeOut, 'an': anim.index,
        'ls': letterSpacing, 'lh': lineHeight, 'bo': bold, 'it': italic, 'sh': shadow,
        'shc': shadowColor, 'sho': shadowOpacity, 'shb': shadowBlur, 'shd': shadowDistance, 'sha': shadowAngle,
        'op': opacity, 'lk': locked, 'k': kind, 'ln': line,
        if (runs.isNotEmpty) 'rs': [for (final r in runs) r.toJson()],
      };

  factory SubtitleSegment.fromJson(Map<String, dynamic> j) => SubtitleSegment(
        text: j['t'] as String, start: (j['s'] as num).toDouble(), end: (j['e'] as num).toDouble(),
        fontFamily: j['ff'] as String?, fontFilePath: j['fp'] as String?, color: j['c'] as int,
        fontSize: (j['fs'] as num).toDouble(), dx: (j['dx'] as num).toDouble(), dy: (j['dy'] as num).toDouble(),
        scale: (j['sc'] as num?)?.toDouble() ?? 1.0, rotation: (j['rot'] as num?)?.toDouble() ?? 0.0,
        strokeWidth: (j['sw'] as num?)?.toDouble() ?? 0,
        strokeColor: (j['scol'] as int?) ?? 0xFF000000, bgEnabled: (j['bg'] as bool?) ?? true,
        bgColor: (j['bgc'] as int?) ?? 0x80000000, align: TextAlignH.values[(j['al'] as int?) ?? 1],
        z: (j['z'] as num?)?.toDouble() ?? 0, hidden: (j['hid'] as bool?) ?? false,
        fadeIn: (j['fi'] as num?)?.toDouble() ?? 0, fadeOut: (j['fo'] as num?)?.toDouble() ?? 0,
        anim: OverlayAnim.values[(j['an'] as int?) ?? 0],
        letterSpacing: (j['ls'] as num?)?.toDouble() ?? 0, lineHeight: (j['lh'] as num?)?.toDouble() ?? 1.15,
        bold: (j['bo'] as bool?) ?? true, italic: (j['it'] as bool?) ?? false, shadow: (j['sh'] as bool?) ?? false,
        shadowColor: (j['shc'] as int?) ?? 0xFF000000,
        shadowOpacity: (j['sho'] as num?)?.toDouble() ?? 1.0,
        shadowBlur: (j['shb'] as num?)?.toDouble() ?? 0.5,
        shadowDistance: (j['shd'] as num?)?.toDouble() ?? 0.0,
        shadowAngle: (j['sha'] as num?)?.toDouble() ?? 45.0,
        kind: _migrateKind((j['k'] as String?) ?? _inferKind(j)),
        opacity: (j['op'] as num?)?.toDouble() ?? 1.0,
        locked: (j['lk'] as bool?) ?? false,
        line: (j['ln'] as int?) ?? 0,
        runs: [
          for (final r in (j['rs'] as List?) ?? const [])
            if (ColorRun.fromJson(r) case final run?) run,
        ],
      );
}

double math_min(double a, double b) => a < b ? a : b;

/// Per-frame animation transform: opacity 0..1, scale multiplier, and dx/dy pixel
/// offset (as a fraction of canvas). Shared by text + sticker preview + export.
class AnimFrame {
  const AnimFrame({this.opacity = 1, this.scale = 1, this.ox = 0, this.oy = 0});
  final double opacity, scale, ox, oy;
}

/// Computes the animation transform for [a] at time [t] within window [start,end].
/// In-animation runs over the first ~0.5s, out over the last ~0.35s.
AnimFrame computeAnim(OverlayAnim a, double t, double start, double end) {
  if (a == OverlayAnim.none) return const AnimFrame();
  final dur = (end - start).clamp(0.1, double.infinity);
  final inD = math_min(0.5, dur * 0.5);
  final outD = math_min(0.35, dur * 0.4);
  final tin = ((t - start) / inD).clamp(0.0, 1.0); // 0→1 during entry
  final tout = ((end - t) / outD).clamp(0.0, 1.0); // 1→0 near exit
  double _ease(double x) => 1 - (1 - x) * (1 - x); // easeOutQuad
  double _overshoot(double x) {
    // easeOutBack — overshoots past 1 then settles
    const c1 = 1.70158, c3 = 2.70158;
    final p = x - 1;
    return 1 + c3 * p * p * p + c1 * p * p;
  }
  switch (a) {
    case OverlayAnim.fade:
      return AnimFrame(opacity: math_min(_ease(tin), tout));
    case OverlayAnim.popIn:
      return AnimFrame(opacity: math_min(tin < 1 ? tin : 1.0, tout), scale: tin < 1 ? _overshoot(tin) : 1.0);
    case OverlayAnim.bounce:
      final double s = tin < 1 ? _overshoot(tin) : 1.0;
      return AnimFrame(opacity: math_min(tin < 1 ? _ease(tin) : 1.0, tout), scale: s);
    case OverlayAnim.zoomIn:
      final double s = tin < 1 ? (1.6 - 0.6 * _ease(tin)) : 1.0;
      return AnimFrame(opacity: math_min(_ease(tin), tout), scale: s);
    case OverlayAnim.slideUp:
      return AnimFrame(opacity: math_min(_ease(tin), tout), oy: (1 - _ease(tin)) * 0.12);
    case OverlayAnim.slideDown:
      return AnimFrame(opacity: math_min(_ease(tin), tout), oy: -(1 - _ease(tin)) * 0.12);
    case OverlayAnim.typewriter:
      // approximate: quick horizontal reveal (slide in from left + fade)
      return AnimFrame(opacity: math_min(tin, tout), ox: -(1 - tin) * 0.08);
    case OverlayAnim.shake:
      if (tin >= 1) return AnimFrame(opacity: tout);
      final ph = (t - start) * 40; // fast jitter
      return AnimFrame(opacity: _ease(tin), ox: 0.012 * (1 - tin) * math_sin(ph));
    case OverlayAnim.pulse:
      // continuous gentle breathing
      final ph = (t - start) * 3.2;
      return AnimFrame(opacity: math_min(_ease(tin), tout), scale: 1 + 0.06 * math_sin(ph));
    case OverlayAnim.none:
      return const AnimFrame();
  }
}

double math_sin(double x) {
  // lightweight sine (avoid importing dart:math in the model)
  const tau = 6.283185307179586;
  x = x % tau;
  if (x < 0) x += tau;
  // Bhaskara approximation
  final neg = x > 3.141592653589793;
  if (neg) x -= 3.141592653589793;
  final s = (16 * x * (3.141592653589793 - x)) / (49.348022 - 4 * x * (3.141592653589793 - x));
  return neg ? -s : s;
}

/// An image/emoji sticker layer — positioned/scaled/rotated/time-gated, composited
/// on export exactly like the logo (transparent PNG overlay). [emoji] is set when
/// created from the emoji picker (rendered to a PNG at export/preview time via [path]).
/// Paint order for the layers over the video: blur boxes and pictures first,
/// then text, logo and emoji, each group by z; ties keep their list order.
/// The preview and the export both use it, so they cannot disagree.
void sortLayers<T>(List<T> items, bool Function(T) underText, double Function(T) z) {
  final order = List<int>.generate(items.length, (i) => i);
  order.sort((a, b) {
    final ua = underText(items[a]), ub = underText(items[b]);
    if (ua != ub) return ua ? -1 : 1;
    final c = z(items[a]).compareTo(z(items[b]));
    return c != 0 ? c : a.compareTo(b);
  });
  final sorted = [for (final i in order) items[i]];
  items..clear()..addAll(sorted);
}

class StickerOverlay {
  StickerOverlay({
    required this.path,
    this.emoji,
    this.start = 0.0,
    this.end = 9999.0,
    this.dx = 0.5,
    this.dy = 0.5,
    this.scale = 1.0,
    this.rotation = 0.0,
    this.z = 500,
    this.hidden = false,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.baseWidthFrac = 0.22,
    this.anim = OverlayAnim.none,
    this.locked = false,
    this.blur = 0,
    this.boxH = 0.2,
  });

  /// A blur box rather than a picture: how strong, 0 for a picture.
  /// Its width is [boxW] of the frame's width and its height [boxH] of the
  /// frame's height; it blurs whatever is under it and nothing above.
  double blur;
  double boxH;
  bool get isBlur => blur > 0;
  /// A blur box or a picture always sits under the text: a sticker that hid
  /// the subtitles was the client's complaint (2026-12-22). Emoji ride on top.
  bool get underText => isBlur || emoji == null;
  double get boxW => baseWidthFrac * scale;

  /// Strength as a Gaussian sigma, in parts of the box's own width. One
  /// number shared by the preview and the export, so both blur alike.
  static double blurSigmaFrac(double strength) => 0.03 + 0.09 * strength;

  String path; // transparent PNG on disk ('' for a blur box)
  String? emoji; // source emoji, if any
  double start, end; // seconds visible window
  double dx, dy; // 0..1 center
  double scale;
  double rotation; // radians
  double z;
  bool hidden;
  double fadeIn, fadeOut; // seconds
  double baseWidthFrac; // base width as fraction of canvas before scale
  OverlayAnim anim;
  bool locked; // when true the layer can't be moved/scaled/resized/deleted

  double opacityAt(double t) {
    var a = 1.0;
    if (fadeIn > 0 && t < start + fadeIn) a = ((t - start) / fadeIn).clamp(0.0, 1.0);
    if (fadeOut > 0 && t > end - fadeOut) a = math_min(a, ((end - t) / fadeOut).clamp(0.0, 1.0));
    return a.clamp(0.0, 1.0);
  }

  // Use the real end (a full-clip sentinel stays 9999) so a looping/full-clip
  // sticker's out-animation doesn't fire ~3s in during preview while the export
  // keeps it visible the whole clip.
  AnimFrame animAt(double t) => computeAnim(anim, t, start >= 9998 ? 0 : start, end);

  StickerOverlay copy() => StickerOverlay(
        path: path, emoji: emoji, start: start, end: end, dx: dx, dy: dy,
        scale: scale, rotation: rotation, z: z, hidden: hidden, fadeIn: fadeIn, fadeOut: fadeOut, baseWidthFrac: baseWidthFrac, anim: anim, locked: locked, blur: blur, boxH: boxH,
      );

  Map<String, dynamic> toJson() => {
        'p': path, 'em': emoji, 's': start, 'e': end, 'dx': dx, 'dy': dy,
        'sc': scale, 'rot': rotation, 'z': z, 'hid': hidden, 'fi': fadeIn, 'fo': fadeOut, 'bw': baseWidthFrac, 'an': anim.index, 'lk': locked,
        if (blur > 0) 'bl': blur,
        if (blur > 0) 'bh': boxH,
      };

  factory StickerOverlay.fromJson(Map<String, dynamic> j) => StickerOverlay(
        path: j['p'] as String, emoji: j['em'] as String?,
        start: (j['s'] as num?)?.toDouble() ?? 0, end: (j['e'] as num?)?.toDouble() ?? 9999,
        dx: (j['dx'] as num).toDouble(), dy: (j['dy'] as num).toDouble(),
        scale: (j['sc'] as num?)?.toDouble() ?? 1.0, rotation: (j['rot'] as num?)?.toDouble() ?? 0.0,
        z: (j['z'] as num?)?.toDouble() ?? 500, hidden: (j['hid'] as bool?) ?? false,
        fadeIn: (j['fi'] as num?)?.toDouble() ?? 0, fadeOut: (j['fo'] as num?)?.toDouble() ?? 0,
        baseWidthFrac: (j['bw'] as num?)?.toDouble() ?? 0.22,
        anim: OverlayAnim.values[(j['an'] as int?) ?? 0],
        locked: (j['lk'] as bool?) ?? false,
        blur: (j['bl'] as num?)?.toDouble() ?? 0,
        boxH: (j['bh'] as num?)?.toDouble() ?? 0.2,
      );
}

/// Aspect-ratio target for export (crop/pad). null width = keep source.
class AspectOption {
  const AspectOption(this.label, this.w, this.h, [this.social]);
  final String label; // the ratio itself — stays short for the one-row toolbar tile
  /// The platform-facing name (e.g. "Reel / Story") — a meme-page owner thinks
  /// in post types, not aspect math. Shown alongside `label` in the picker only.
  final String? social;
  final int? w;
  final int? h;
  bool get isOriginal => w == null;
  double? get ratio => (w == null || h == null) ? null : w! / h!;
  static const original = AspectOption('Original', null, null);
  static const portrait = AspectOption('9:16', 9, 16, 'Reel / Story');
  static const square = AspectOption('1:1', 1, 1, 'Feed post');
  static const vertical45 = AspectOption('4:5', 4, 5, 'Feed portrait');
  static const landscape = AspectOption('16:9', 16, 9, 'Widescreen');
  static const all = [original, portrait, square, vertical45, landscape];
}

/// Output resolution target — the SHORT edge in pixels (portrait height for 9:16
/// is derived from this). 0 = keep source resolution.
class ExportResolution {
  const ExportResolution(this.label, this.shortEdge);
  final String label;
  final int shortEdge; // px on the shorter dimension
  static const p720 = ExportResolution('720p', 720);
  static const p1080 = ExportResolution('1080p', 1080);
  static const all = [p720, p1080];
}

/// The editable project: base clip (optionally trimmed) + positioned overlay layers.
class EditorProject {
  EditorProject({
    required this.baseClipPath,
    required this.defaultFontPath,
    List<SubtitleSegment>? subtitles,
    List<StickerOverlay>? stickers,
    this.logoPath,
    this.logoDx = 0.85,
    this.logoDy = 0.10,
    this.logoScale = 1.0,
    this.logoRotation = 0.0,
    this.logoZ = 1000,
    this.logoHidden = false,
    this.logoLocked = false,
    this.trimStart = 0.0,
    this.trimEnd,
    this.duration = 0.0,
    this.authoredShort = 0.0,
    this.aspect = AspectOption.original,
    this.originalVolume = 1.0,
    this.watermarkOn = true,
    this.videoScale = 1.0,
    this.videoDx = 0.0,
    this.videoDy = 0.0,
    this.videoFitContain = false,
    this.videoBgColor = 0xFF000000,
    this.lookId = 'none',
    this.resolution = ExportResolution.p1080,
    this.fps = 30,
    this.textUnits = 1,
  })  : subtitles = subtitles ?? [],
        stickers = stickers ?? [];

  String baseClipPath;
  String defaultFontPath;
  List<SubtitleSegment> subtitles;
  List<StickerOverlay> stickers;
  String? logoPath;
  double logoDx; // 0..1 center X
  double logoDy; // 0..1 center Y
  double logoScale; // multiplier on base logo width (base = 18% of canvas)
  double logoRotation; // radians
  double logoZ; // stacking order
  bool logoHidden; // layer visibility
  bool logoLocked; // when true the logo can't be moved/scaled/deleted
  double originalVolume; // 0..1 volume of the clip's own audio
  double trimStart; // seconds
  double? trimEnd; // seconds (null = clip end)
  double duration; // full clip duration seconds
  /// Short edge (px) of the frame the user edited on. The editor works on the
  /// 720p preview; export renders on the full-res original, so every absolute
  /// pixel value (font size, stroke, spacing) is scaled by raw/authored. 0 = unknown.
  double authoredShort;
  AspectOption aspect;
  bool watermarkOn; // burn the app watermark (Pro can turn it off)
  // Video pan/zoom INSIDE the aspect frame (like CapCut). videoScale multiplies
  // the cover-fit; videoDx/videoDy shift the source in fractions of the frame.
  double videoScale; // >= 1.0 zoom into the frame
  double videoDx; // -0.5..0.5 horizontal pan (fraction of frame)
  double videoDy; // -0.5..0.5 vertical pan (fraction of frame)
  // §4.0 feedback 4 — ratio refit: 'fill' cover-crops; 'fit' letterboxes the whole
  // video onto a background fill (black or white). Scale/reposition apply to both.
  bool videoFitContain; // false = fill/cover, true = fit/contain with bg
  String lookId; // colour grade, resolved through VideoLook.byId
  int videoBgColor; // ARGB background fill for 'fit' mode (black or white)
  ExportResolution resolution; // output resolution target
  int fps; // 30 or 60

  /// 1: text sizes are against a [kRefFrameHeight]-tall frame. 0: pixels of
  /// the file they were set on (everything saved before), which
  /// [ensureFrameUnits] converts once the video is known.
  int textUnits;

  /// Bring sizes saved as pixels over to frame units, keeping how they look.
  ///
  /// [videoW]x[videoH] is the file being edited now. The old pixels were of
  /// the file the layers were set on, [setOnShort] its short edge; the
  /// difference between the two is the same rescale the editor used to do.
  void ensureFrameUnits(double videoW, double videoH, {double? setOnShort}) {
    if (textUnits == 1) return;
    final short = videoW < videoH ? videoW : videoH;
    final from = setOnShort ?? authoredShort;
    final k = from > 0 && short > 0 ? short / from : 1.0;
    final frame = VideoGeometry.frameIn(videoW, videoH, aspect.ratio, videoFitContain);
    final m = frame.h > 0 ? k * kRefFrameHeight / frame.h : 1.0;
    for (final s in subtitles) {
      s.fontSize *= m;
      s.strokeWidth *= m;
      s.letterSpacing *= m;
    }
    textUnits = 1;
  }

  double get outStart => trimStart;
  double get outEnd => trimEnd ?? duration;
  double get outDuration => (outEnd - outStart).clamp(0.1, double.infinity);

  List<SubtitleSegment> activeAt(double t) =>
      subtitles.where((s) => t >= s.start && t <= s.end).toList();

  /// Snapshot for undo/redo (deep). Excludes immutable base paths.
  Map<String, dynamic> snapshot() => {
        'subs': subtitles.map((s) => s.toJson()).toList(),
        'stk': stickers.map((s) => s.toJson()).toList(),
        'logoPath': logoPath, 'logoDx': logoDx, 'logoDy': logoDy,
        'logoScale': logoScale, 'logoRotation': logoRotation, 'logoZ': logoZ, 'logoHidden': logoHidden, 'logoLocked': logoLocked,
        'trimStart': trimStart, 'trimEnd': trimEnd, 'aspect': _aspectIndex(aspect),
        'originalVolume': originalVolume,
        'watermarkOn': watermarkOn,
        'videoScale': videoScale, 'videoDx': videoDx, 'videoDy': videoDy,
        'videoFitContain': videoFitContain, 'videoBgColor': videoBgColor,
        'lookId': lookId,
        'resolution': resolution.shortEdge, 'fps': fps,
        'tu': textUnits,
      };

  void restore(Map<String, dynamic> s) {
    originalVolume = (s['originalVolume'] as num?)?.toDouble() ?? 1.0;
    videoScale = (s['videoScale'] as num?)?.toDouble() ?? 1.0;
    videoDx = (s['videoDx'] as num?)?.toDouble() ?? 0.0;
    videoDy = (s['videoDy'] as num?)?.toDouble() ?? 0.0;
    videoFitContain = (s['videoFitContain'] as bool?) ?? false;
    videoBgColor = (s['videoBgColor'] as int?) ?? 0xFF000000;
    lookId = (s['lookId'] as String?) ?? 'none';
    resolution = (s['resolution'] as int? ?? 1080) == 720 ? ExportResolution.p720 : ExportResolution.p1080;
    fps = (s['fps'] as int?) ?? 30;
    // absent on anything saved before frame units: those are pixels
    textUnits = (s['tu'] as int?) ?? 0;
    // Defensive parsing so a partial / malformed payload (e.g. a creator overlay
    // with one bad field) loads the valid subset instead of discarding everything.
    subtitles = <SubtitleSegment>[];
    for (final e in (s['subs'] as List?) ?? const []) {
      try { subtitles.add(SubtitleSegment.fromJson(Map<String, dynamic>.from(e as Map))); } catch (_) {/* skip bad segment */}
    }
    stickers = <StickerOverlay>[];
    for (final e in (s['stk'] as List?) ?? const []) {
      try { stickers.add(StickerOverlay.fromJson(Map<String, dynamic>.from(e as Map))); } catch (_) {/* skip bad sticker */}
    }
    logoPath = s['logoPath'] as String?;
    logoDx = (s['logoDx'] as num?)?.toDouble() ?? 0.85;
    logoDy = (s['logoDy'] as num?)?.toDouble() ?? 0.10;
    logoScale = (s['logoScale'] as num?)?.toDouble() ?? 1.0;
    logoRotation = (s['logoRotation'] as num?)?.toDouble() ?? 0.0;
    logoZ = (s['logoZ'] as num?)?.toDouble() ?? 1000;
    logoHidden = (s['logoHidden'] as bool?) ?? false;
    logoLocked = (s['logoLocked'] as bool?) ?? false;
    trimStart = (s['trimStart'] as num?)?.toDouble() ?? 0.0;
    trimEnd = (s['trimEnd'] as num?)?.toDouble();
    aspect = AspectOption.all[((s['aspect'] as int?) ?? 0).clamp(0, AspectOption.all.length - 1)];
    watermarkOn = (s['watermarkOn'] as bool?) ?? true;
  }

  static int _aspectIndex(AspectOption a) => AspectOption.all.indexOf(a).clamp(0, AspectOption.all.length - 1);

  /// Full serialization for on-device SAVED PROJECTS (unlike [snapshot], this
  /// includes the immutable base paths + duration so a project can be reopened).
  Map<String, dynamic> toProjectJson() => {
        ...snapshot(),
        'baseClipPath': baseClipPath,
        'defaultFontPath': defaultFontPath,
        'duration': duration,
        'authoredShort': authoredShort,
      };

  factory EditorProject.fromProjectJson(Map<String, dynamic> j) {
    final p = EditorProject(
      baseClipPath: j['baseClipPath'] as String,
      defaultFontPath: (j['defaultFontPath'] as String?) ?? '',
      duration: (j['duration'] as num?)?.toDouble() ?? 0.0,
      authoredShort: (j['authoredShort'] as num?)?.toDouble() ?? 0.0,
    );
    // trimStart/logo* fields in restore() are non-null-asserted; provide safe
    // defaults for any missing key so an older/partial payload still loads.
    p.restore({
      'trimStart': 0.0, 'logoDx': 0.85, 'logoDy': 0.10, 'logoScale': 1.0,
      'logoRotation': 0.0, 'aspect': 0, ...j,
    });
    return p;
  }
}
