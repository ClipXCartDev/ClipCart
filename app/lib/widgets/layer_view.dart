import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme.dart' show kSans;
import '../models/editor_state.dart';

/// How much room a text layer's box leaves around its words, and how round
/// its corners are, as shares of the font size. The export rasterises the
/// box with the same numbers, so the box on screen is the box in the file.
class TextBoxMetrics {
  static double padX(SubtitleSegment s, double size) => s.bgEnabled ? size * 0.36 : size * 0.14;
  static double padY(SubtitleSegment s, double size) => s.bgEnabled ? size * 0.18 : size * 0.10;
  static double radius(double size) => size * 0.18;
}

/// The face of a layer left on the default font. It has to be named: on
/// screen an unnamed one picks up the app's own, and in the export, which has
/// no app around it, the phone's - so the file was set in a wider face than
/// the preview, and a different one on every make of phone.
String layerFont(SubtitleSegment s) => s.fontFamily ?? kSans;

/// The font a text layer is set in at [scale] screen pixels per size unit,
/// without the shadows (which do not change its size). Shared by the box
/// that draws it and the measurement that places it.
TextStyle layerTextStyle(SubtitleSegment s, double scale) => TextStyle(
      fontFamily: layerFont(s),
      color: s.uiColor,
      fontSize: math.max(0.5, s.effectiveSize * scale),
      fontWeight: s.bold ? FontWeight.w800 : FontWeight.w500,
      fontStyle: s.italic ? FontStyle.italic : FontStyle.normal,
      letterSpacing: s.letterSpacing * scale,
      height: s.lineHeight,
    );

TextAlign _align(TextAlignH a) => switch (a) {
      TextAlignH.left => TextAlign.left,
      TextAlignH.right => TextAlign.right,
      TextAlignH.center => TextAlign.center,
    };

/// How big a text layer's box is, unrotated, at [scale] on a frame
/// [frameWidth] wide: what [LayerTextBox] lays out to. Used to place a layer
/// by its corner, the way screen coordinates do.
Size layerBoxSize(SubtitleSegment s, {required double scale, required double frameWidth}) {
  final size = math.max(0.5, s.effectiveSize * scale);
  final px = TextBoxMetrics.padX(s, size), py = TextBoxMetrics.padY(s, size);
  final maxW = frameWidth * kTextMaxWidthFrac;
  final tp = TextPainter(
    text: s.richSpan(layerTextStyle(s, scale)),
    textAlign: _align(s.align),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
  )..layout(maxWidth: math.max(0, maxW - px * 2));
  final box = Size(math.min(maxW, tp.width + px * 2), tp.height + py * 2);
  tp.dispose();
  return box;
}

/// A text layer as it looks on the clip: its words, colours, outline,
/// shadow and box. The editor draws this with handles round it; the player
/// draws it as it is.
class LayerTextBox extends StatelessWidget {
  const LayerTextBox({
    super.key,
    required this.seg,
    required this.scale,
    required this.frameWidth,
    this.outline,
  });

  final SubtitleSegment seg;

  /// Screen pixels per video pixel. Text sizes are in video pixels.
  final double scale;

  /// Width of the frame the layer sits in, on screen. Words wrap at
  /// [kTextMaxWidthFrac] of it, as they do in the export.
  final double frameWidth;

  /// The selection ring in the editor. Drawn over the box, never around it,
  /// so selecting a layer does not move it.
  final Color? outline;

  Shadow _paramShadow(SubtitleSegment s) {
    final ang = s.shadowAngle * math.pi / 180.0;
    final d = (s.shadowDistance / 100.0) * s.effectiveSize * scale;
    return Shadow(
      color: Color(s.shadowColor).withValues(alpha: s.shadowOpacity.clamp(0.0, 1.0)),
      blurRadius: s.shadowBlur.clamp(0.0, 1.0) * s.effectiveSize * scale * 0.4,
      offset: Offset(math.cos(ang) * d, math.sin(ang) * d),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = seg;
    // The size the export will burn, scaled to the screen, with no floor and
    // no cap. A 9 dp "legibility" floor drew a small logo half as big again
    // as the file it exported to - the client's own @clipscart at 40%.
    final size = math.max(0.5, s.effectiveSize * scale);
    final radius = BorderRadius.circular(TextBoxMetrics.radius(size));
    // the same shadow the export burns, so the preview is the export even
    // alongside an outline
    final style = layerTextStyle(s, scale).copyWith(
      shadows: s.strokeWidth > 0
          ? [
              if (s.shadow) _paramShadow(s),
              for (final o in const [Offset(-1, -1), Offset(1, -1), Offset(1, 1), Offset(-1, 1)])
                Shadow(color: Color(s.strokeColor), offset: o * (s.strokeWidth * scale).clamp(0.5, 4)),
            ]
          : (s.shadow ? [_paramShadow(s)] : const [Shadow(color: Colors.black54, blurRadius: 3)]),
    );
    return Container(
      constraints: BoxConstraints(maxWidth: frameWidth * kTextMaxWidthFrac),
      padding: EdgeInsets.symmetric(
        horizontal: TextBoxMetrics.padX(s, size),
        vertical: TextBoxMetrics.padY(s, size),
      ),
      decoration: s.bgEnabled ? BoxDecoration(color: Color(s.bgColor), borderRadius: radius) : null,
      foregroundDecoration:
          outline == null ? null : BoxDecoration(border: Border.all(color: outline!, width: 1.5), borderRadius: radius),
      child: Text.rich(
        s.richSpan(style),
        textAlign: _align(s.align),
        // the phone's text-size setting must not make the preview disagree
        // with the file
        textScaler: TextScaler.noScaling,
      ),
    );
  }
}

/// Puts its child's centre at ([dx], [dy]) of the space it is given, moved in
/// only as far as it takes to keep the whole child on the frame. The export
/// places text by the same rule ([keepInside]).
class CenterInside extends StatelessWidget {
  const CenterInside({super.key, required this.dx, required this.dy, required this.child});
  final double dx, dy;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      CustomSingleChildLayout(delegate: _CenterInsideDelegate(dx, dy), child: child);
}

class _CenterInsideDelegate extends SingleChildLayoutDelegate {
  _CenterInsideDelegate(this.dx, this.dy);
  final double dx, dy;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    final cx = keepInside(dx * size.width, child.width, size.width);
    final cy = keepInside(dy * size.height, child.height, size.height);
    return Offset(cx - child.width / 2, cy - child.height / 2);
  }

  @override
  bool shouldRelayout(_CenterInsideDelegate old) => old.dx != dx || old.dy != dy;
}
