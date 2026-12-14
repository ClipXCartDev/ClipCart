import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../core/runtime_config.dart';
import '../models/editor_state.dart';
import '../models/video_geometry.dart';
import '../models/video_look.dart';
import 'layer_view.dart';

/// The layers a creator laid out on a clip, read from its `overlays`.
///
/// Read through the editor's own model so the player understands exactly
/// the fields the editor does, defaults included.
class ClipDesign {
  ClipDesign._(this.project, this.authoredShort, this.logoUrl);

  final EditorProject project;

  /// Short edge of the frame the layers were laid out on. Text sizes are in
  /// that frame's pixels.
  final double authoredShort;

  /// The creator's image logo, signed for this reader. Null when there is none.
  final String? logoUrl;

  bool get _showsLogo => logoUrl != null && !project.logoHidden;

  /// The design of a clip, or null when it has nothing to draw: the footage
  /// is then shown as it is.
  static ClipDesign? from(Map<String, dynamic>? overlays) {
    if (overlays == null || overlays.isEmpty) return null;
    final p = EditorProject(baseClipPath: '', defaultFontPath: '');
    try {
      // the editor's defaults for whatever a payload leaves out
      p.restore({
        'trimStart': 0.0, 'logoDx': 0.85, 'logoDy': 0.10, 'logoScale': 1.0,
        'logoRotation': 0.0, 'aspect': 0, 'subs': const [],
        ...overlays,
      });
    } catch (_) {
      return null;
    }
    final url = (overlays['logoUrl'] ?? overlays['logo_url']);
    final d = ClipDesign._(
      p,
      (overlays['authoredShort'] as num?)?.toDouble() ?? 0,
      url is String && url.isNotEmpty ? RuntimeConfig.absolute(url) : null,
    );
    final drawsSomething = p.subtitles.any((s) => !s.hidden && s.text.trim().isNotEmpty) || d._showsLogo;
    return drawsSomething ? d : null;
  }

  /// The frame the layers sit on, in the video's pixels: the output frame
  /// the editor measures against and the export renders.
  Size frameFor(Size video) {
    final f = VideoGeometry.frameIn(video.width, video.height, project.aspect.ratio, project.videoFitContain);
    return Size(f.w, f.h);
  }
}

/// A clip as its creator laid it out: the footage, and over it their title,
/// logo and captions where they put them and as they styled them.
///
/// Customers were shown the bare footage while browsing, and only found the
/// layers once they opened the editor - so a clip uploaded with a title,
/// a logo and subtitles looked like it had none of them. This draws the same
/// layers the editor opens with, by the same rules the export burns them
/// with. Sized in the video's own pixels: put it in a [FittedBox].
class DesignedClip extends StatelessWidget {
  const DesignedClip({super.key, required this.controller, required this.design});

  final VideoPlayerController controller;
  final ClipDesign design;

  @override
  Widget build(BuildContext context) {
    final video = controller.value.size;
    final vw = video.width > 0 ? video.width : 720.0;
    final vh = video.height > 0 ? video.height : 1280.0;
    final frame = design.frameFor(video);
    final fw = frame.width, fh = frame.height;
    final p = design.project;
    // Text sizes in frame units become pixels of this frame (size x frame
    // height / kRefFrameHeight). Clips laid out before frame units hold
    // pixels of the creator's file, rescaled to this preview as the editor
    // rescales them.
    final k = p.textUnits == 1
        ? fh / kRefFrameHeight
        : (design.authoredShort > 0 ? math.min(vw, vh) / design.authoredShort : 1.0);
    final geo = VideoGeometry.resolve(
      aspectRatio: p.aspect.ratio,
      scale: p.videoScale,
      dx: p.videoDx,
      dy: p.videoDy,
      fitContain: p.videoFitContain,
      bgColor: p.videoBgColor,
      sourceAspect: vw / vh,
    );
    final look = VideoLook.byId(p.lookId);
    final picture = SizedBox(width: vw, height: vh, child: VideoPlayer(controller));

    return SizedBox(
      width: fw,
      height: fh,
      child: Stack(fit: StackFit.expand, children: [
        ClipRect(
          child: ColoredBox(
            color: Color(p.videoBgColor),
            child: Transform.translate(
              offset: Offset(geo.panPixelsX(fw), geo.panPixelsY(fh)),
              child: Transform.scale(
                scale: geo.effectiveScale,
                child: FittedBox(
                  fit: p.videoFitContain ? BoxFit.contain : BoxFit.cover,
                  clipBehavior: Clip.hardEdge,
                  child: look.isIdentity
                      ? picture
                      : ColorFiltered(colorFilter: ColorFilter.matrix(look.matrix), child: picture),
                ),
              ),
            ),
          ),
        ),
        IgnorePointer(
          child: ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: controller,
            builder: (context, v, _) {
              final t = v.position.inMilliseconds / 1000.0;
              final layers = <MapEntry<double, Widget>>[
                for (final s in p.subtitles)
                  if (!s.hidden && s.text.trim().isNotEmpty && t >= s.start && t <= s.end)
                    MapEntry(s.z, _text(s, t, k, fw, fh)),
                if (design._showsLogo) MapEntry(p.logoZ, _logo(fw, fh)),
              ]..sort((a, b) => a.key.compareTo(b.key));
              return Stack(fit: StackFit.expand, children: [for (final l in layers) l.value]);
            },
          ),
        ),
      ]),
    );
  }

  Widget _text(SubtitleSegment s, double t, double k, double fw, double fh) {
    final af = s.animAt(t);
    final op = (s.opacityAt(t) * af.opacity * s.opacity).clamp(0.0, 1.0).toDouble();
    return CenterInside(
      dx: s.dx,
      dy: s.dy,
      child: Opacity(
        opacity: op,
        child: Transform.translate(
          offset: Offset(af.ox * fw, af.oy * fh),
          child: Transform.scale(
            scale: af.scale,
            child: Transform.rotate(
              angle: s.rotation,
              child: LayerTextBox(seg: s, scale: k, frameWidth: fw),
            ),
          ),
        ),
      ),
    );
  }

  // Centred on its point, a fixed share of the frame wide - the editor's and
  // the export's rule for the mark.
  Widget _logo(double fw, double fh) {
    final p = design.project;
    return Positioned(
      left: p.logoDx * fw,
      top: p.logoDy * fh,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: Transform.rotate(
          angle: p.logoRotation,
          child: CachedNetworkImage(
            imageUrl: design.logoUrl!,
            width: fw * 0.18 * p.logoScale,
            fit: BoxFit.contain,
            fadeInDuration: Duration.zero,
            errorWidget: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}
