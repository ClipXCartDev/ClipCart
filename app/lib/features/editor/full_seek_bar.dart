import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../core/theme.dart';

/// The seek bar under the full-screen preview.
///
/// Thick enough to hit without aiming: the whole 56 px strip takes a touch,
/// a tap jumps, a drag scrubs. While held it grows, and a bubble over the
/// finger shows the frame and the time being looked for. Sliding the finger
/// up while dragging slows the scrub down for the exact frame. Ticks on the
/// track mark where each caption starts.
class FullSeekBar extends StatefulWidget {
  const FullSeekBar({
    super.key,
    required this.position,
    required this.start,
    required this.end,
    required this.onSeek,
    this.onScrubStart,
    this.onScrubEnd,
    this.frameAt,
    this.frameAspect = 9 / 16,
    this.marks = const [],
  });

  /// Seconds into the source, as the editor keeps it.
  final ValueListenable<double> position;

  /// The part of the source that plays (the trim window), in seconds.
  final double start, end;
  final ValueChanged<double> onSeek;
  final VoidCallback? onScrubStart, onScrubEnd;

  /// A small still for the time under the finger, when one is ready.
  final File? Function(double t)? frameAt;
  final double frameAspect;

  /// Seconds where something starts, drawn as ticks.
  final List<double> marks;

  @override
  State<FullSeekBar> createState() => _FullSeekBarState();
}

class _FullSeekBarState extends State<FullSeekBar> {
  static const _pad = 14.0;
  bool _held = false;
  double _t = 0;
  double _fine = 1;

  double get _span => (widget.end - widget.start) <= 0 ? 1 : widget.end - widget.start;

  double _timeAt(double x, double width) {
    final f = ((x - _pad) / (width - 2 * _pad)).clamp(0.0, 1.0);
    return widget.start + f * _span;
  }

  void _begin(double x, double width) {
    HapticFeedback.selectionClick();
    widget.onScrubStart?.call();
    setState(() {
      _held = true;
      _fine = 1;
      _t = _timeAt(x, width);
    });
    widget.onSeek(_t);
  }

  void _move(DragUpdateDetails d, double width) {
    // How far above the bar the finger is decides the speed: on the bar it
    // follows the finger, a thumb's width up it moves at a quarter.
    final up = -d.localPosition.dy;
    final fine = up > 90 ? 0.25 : (up > 45 ? 0.5 : 1.0);
    final dt = d.delta.dx / (width - 2 * _pad) * _span * fine;
    final t = (_t + dt).clamp(widget.start, widget.end);
    if ((t == widget.start || t == widget.end) && t != _t) HapticFeedback.selectionClick();
    setState(() {
      _fine = fine;
      _t = t;
    });
    widget.onSeek(_t);
  }

  void _finish() {
    if (!_held) return;
    setState(() => _held = false);
    widget.onScrubEnd?.call();
  }

  String _clock(double s) {
    final ms = ((s - widget.start) * 1000).round().clamp(0, 1 << 31);
    final d = Duration(milliseconds: ms);
    final m = d.inMinutes, sec = d.inSeconds % 60;
    return '$m:${sec.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth;
      return ValueListenableBuilder<double>(
        valueListenable: widget.position,
        builder: (context, pos, _) {
          final t = _held ? _t : pos.clamp(widget.start, widget.end);
          final f = ((t - widget.start) / _span).clamp(0.0, 1.0);
          final x = _pad + f * (width - 2 * _pad);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _begin(d.localPosition.dx, width),
            onTapUp: (_) => _finish(),
            onTapCancel: _finish,
            onHorizontalDragStart: (d) {
              if (!_held) _begin(d.localPosition.dx, width);
            },
            onHorizontalDragUpdate: (d) => _move(d, width),
            onHorizontalDragEnd: (_) => _finish(),
            onHorizontalDragCancel: _finish,
            child: SizedBox(
              height: 56,
              width: width,
              child: Stack(clipBehavior: Clip.none, children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _TrackPainter(
                      fraction: f,
                      held: _held,
                      pad: _pad,
                      marks: [
                        for (final m in widget.marks)
                          if (m > widget.start && m < widget.end) (m - widget.start) / _span,
                      ],
                    ),
                  ),
                ),
                if (_held) _bubble(x, width, t),
              ]),
            ),
          );
        },
      );
    });
  }

  Widget _bubble(double x, double width, double t) {
    final frame = widget.frameAt?.call(t);
    const fw = 92.0;
    final fh = (fw / widget.frameAspect).clamp(52.0, 164.0);
    final left = (x - fw / 2).clamp(0.0, width - fw);
    return Positioned(
      left: left,
      bottom: 46,
      width: fw,
      child: IgnorePointer(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (frame != null)
            Container(
              width: fw,
              height: fh,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white, width: 2),
                boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 12)],
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.file(frame, fit: BoxFit.cover, gaplessPlayback: true),
            ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(8)),
            child: Text(
              _fine < 1 ? '${_clock(t)}  ·  fine' : _clock(t),
              maxLines: 1,
              style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700, fontFamily: kSans, fontFeatures: [FontFeature.tabularFigures()]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  _TrackPainter({required this.fraction, required this.held, required this.pad, required this.marks});
  final double fraction;
  final bool held;
  final double pad;
  final List<double> marks;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final h = held ? 9.0 : 5.0;
    final w = size.width - 2 * pad;
    final track = RRect.fromLTRBR(pad, y - h / 2, pad + w, y + h / 2, Radius.circular(h));
    canvas.drawRRect(track, Paint()..color = Colors.white24);
    final x = pad + fraction * w;
    canvas.drawRRect(RRect.fromLTRBR(pad, y - h / 2, x, y + h / 2, Radius.circular(h)), Paint()..color = Colors.white);
    final tick = Paint()..color = Colors.white70;
    for (final m in marks) {
      final mx = pad + m * w;
      canvas.drawRect(Rect.fromLTWH(mx - 1, y - h / 2 - 4, 2, 3), tick);
    }
    final r = held ? 11.0 : 8.0;
    canvas.drawCircle(Offset(x, y), r + 2, Paint()..color = Colors.black38);
    canvas.drawCircle(Offset(x, y), r, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_TrackPainter o) => o.fraction != fraction || o.held != held || o.marks.length != marks.length;
}
