import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../core/theme.dart';

/// The app's moments of fun: the Pro badge that shines, the cartoon buddy
/// that wanders across Home, the emoji that fly off a like and rain on a
/// finished export.
/// Everything here goes still when the phone asks for reduced motion.

bool _calm(BuildContext context) => MediaQuery.maybeOf(context)?.disableAnimations ?? false;

const _memeEmoji = ['😂', '🔥', '💀', '🤣', '😭', '👀', '💯', '🙌', '😎', '🤯'];

// ─────────────────────────────────────────────────────────────────────────────
// Pro badge
// ─────────────────────────────────────────────────────────────────────────────

enum ProSize { small, medium, large }

/// Platinum, with a soft glow and a band of light that sweeps across it every
/// few seconds - the one place in the app that is allowed to gleam, so being
/// Pro looks like something.
class ProBadge extends StatefulWidget {
  const ProBadge({super.key, this.size = ProSize.small, this.label = 'PRO', this.semanticLabel, this.onTap});
  final ProSize size;
  final String label;
  /// What a screen reader says, when the tag is a short form ("PRO" for
  /// "Professional plan").
  final String? semanticLabel;
  final VoidCallback? onTap;

  @override
  State<ProBadge> createState() => _ProBadgeState();
}

class _ProBadgeState extends State<ProBadge> with SingleTickerProviderStateMixin {
  late final AnimationController _shine = AnimationController(vsync: this, duration: const Duration(milliseconds: 3200));

  static const gold = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF7F9FC), Color(0xFFCDD5E3), Color(0xFF9AA6BE), Color(0xFFE6EBF3)],
    stops: [0.0, 0.38, 0.72, 1.0],
  );
  static const ink = Color(0xFF141821);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_calm(context)) {
      _shine.stop();
    } else if (!_shine.isAnimating) {
      _shine.repeat();
    }
  }

  @override
  void dispose() {
    _shine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (double h, double font, double icon, double padH) = switch (widget.size) {
      ProSize.small => (19.0, 10.0, 11.0, 6.0),
      ProSize.medium => (26.0, 12.5, 15.0, 9.0),
      ProSize.large => (40.0, 14.5, 18.0, 14.0),
    };
    final badge = Container(
      height: h,
      padding: EdgeInsets.symmetric(horizontal: padH),
      decoration: BoxDecoration(
        gradient: gold,
        borderRadius: BorderRadius.circular(h),
        border: Border.all(color: const Color(0x99FFFFFF), width: widget.size == ProSize.small ? 0.6 : 1),
      ),
      child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.workspace_premium_rounded, size: icon, color: ink),
          SizedBox(width: h * 0.14),
          Text(widget.label,
              style: TextStyle(fontFamily: kSans, fontSize: font, height: 1.0, fontWeight: FontWeight.w900, letterSpacing: 0.4, color: ink)),
        ]),
      ]),
    );
    final shiny = ClipRRect(
      borderRadius: BorderRadius.circular(h),
      child: Stack(children: [
        badge,
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: _shine,
                // the sweep takes the first third of each cycle; the rest is rest
                builder: (_, __) => CustomPaint(painter: _ShinePainter((_shine.value / 0.34).clamp(0.0, 1.0))),
              ),
            ),
          ),
        ),
      ]),
    );
    // the glow sits outside the clip, so it is painted by an unclipped twin
    final glow = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(h),
        boxShadow: [BoxShadow(color: const Color(0x5598A6C0), blurRadius: h * 0.5, offset: Offset(0, h * 0.1))],
      ),
      child: shiny,
    );
    final semantic = Semantics(label: widget.semanticLabel ?? (widget.label == 'PRO' ? 'Pro' : widget.label), child: ExcludeSemantics(child: glow));
    if (widget.onTap == null) return semantic;
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.onTap, child: semantic);
  }
}

class _ShinePainter extends CustomPainter {
  _ShinePainter(this.p);
  final double p;

  @override
  void paint(Canvas canvas, Size size) {
    if (p <= 0 || p >= 1) return;
    final w = size.width * 0.42;
    final x = -w + p * (size.width + w * 2);
    final rect = Rect.fromLTWH(x, -size.height, w, size.height * 3);
    final paint = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0x00FFFFFF), Color(0xCCFFFFFF), Color(0x00FFFFFF)],
      ).createShader(rect);
    canvas.save();
    canvas.translate(x + w / 2, size.height / 2);
    canvas.rotate(0.45);
    canvas.translate(-(x + w / 2), -size.height / 2);
    canvas.drawRect(rect, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ShinePainter old) => old.p != p;
}

// ─────────────────────────────────────────────────────────────────────────────
// Meme buddy: a little cartoon that wanders across the screen
// ─────────────────────────────────────────────────────────────────────────────

/// A clapperboard with legs. Every half minute or so it walks in from the
/// right, stops to wave and say something, then walks off to the left. A tap
/// makes it hop and laugh. It lives in a layer of its own: anywhere it is not
/// standing, touches go straight through to the screen underneath.
class MemeBuddy extends StatefulWidget {
  const MemeBuddy({super.key, this.bottom = 10});

  /// Distance from the bottom of the area it walks across.
  final double bottom;

  @override
  State<MemeBuddy> createState() => _MemeBuddyState();
}

class _MemeBuddyState extends State<MemeBuddy> with TickerProviderStateMixin {
  late final AnimationController _step = AnimationController(vsync: this, duration: const Duration(milliseconds: 440));
  late final AnimationController _trip = AnimationController(vsync: this, duration: const Duration(milliseconds: 9500));
  late final AnimationController _hop = AnimationController(vsync: this, duration: const Duration(milliseconds: 650));
  final _rnd = math.Random();
  Timer? _next;
  String _say = '';
  bool _tapped = false;

  static const _lines = [
    'Bruh 💀',
    'Ek aur clip? 🍿',
    'Kya scene hai 🔥',
    'Meme time 😎',
    'Ye wala viral hoga 🚀',
    'POV: you are scrolling 👀',
    'Hasna mana hai 🤭',
  ];

  // the trip: walk in (0-0.36), stand and talk (0.36-0.64), walk off (0.64-1)
  static const _arrive = 0.36, _leave = 0.64;

  @override
  void initState() {
    super.initState();
    _trip.addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        _step.stop();
        _schedule(Duration(seconds: 22 + _rnd.nextInt(14)));
      }
    });
    _trip.addListener(_onTrip);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_calm(context)) {
      _next?.cancel();
      _trip.stop();
      _step.stop();
    } else if (_next == null && !_trip.isAnimating) {
      _schedule(const Duration(seconds: 3));
    }
  }

  void _schedule(Duration d) {
    _next?.cancel();
    _next = Timer(d, () {
      if (!mounted || _calm(context)) return;
      setState(() {
        _say = _lines[_rnd.nextInt(_lines.length)];
        _tapped = false;
      });
      _step.repeat();
      _trip.forward(from: 0);
    });
  }

  void _onTrip() {
    final t = _trip.value;
    final walking = t < _arrive || t > _leave;
    if (walking && !_step.isAnimating) {
      _step.repeat();
    } else if (!walking && _step.isAnimating) {
      _step.stop();
    }
  }

  void _poke() {
    if (_hop.isAnimating) return;
    setState(() {
      _tapped = true;
      _say = 'Hehe 😂';
    });
    _hop.forward(from: 0);
    final box = context.findRenderObject() as RenderBox?;
    if (box != null) {
      final x = _x(box.size.width);
      final origin = box.localToGlobal(Offset(x + _w / 2, box.size.height - widget.bottom - _h * 0.6));
      EmojiFx.burst(context, Rect.fromCenter(center: origin, width: 1, height: 1), emoji: const ['😂', '🤣', '💀', '🔥']);
    }
  }

  static const _w = 74.0, _h = 86.0;

  double _x(double width) {
    final t = _trip.value;
    final stop = width * 0.52;
    if (t < _arrive) return width + 10 - (width + 10 - stop) * Curves.easeOut.transform(t / _arrive);
    if (t <= _leave) return stop;
    return stop - (stop + _w + 20) * Curves.easeIn.transform((t - _leave) / (1 - _leave));
  }

  @override
  void dispose() {
    _next?.cancel();
    _step.dispose();
    _trip.dispose();
    _hop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      return AnimatedBuilder(
        animation: Listenable.merge([_trip, _step, _hop]),
        builder: (context, _) {
          final t = _trip.value;
          if (!_trip.isAnimating || t <= 0 || t >= 1) return const SizedBox.shrink();
          final standing = t >= _arrive && t <= _leave;
          final talk = standing || _hop.isAnimating;
          final hopY = math.sin(_hop.value * math.pi) * 26;
          final x = _x(box.maxWidth);
          // the bubble pops in when it stops and goes before it walks off
          final bubbleIn = _tapped && _hop.isAnimating ? 1.0 : ((t - _arrive) / 0.04).clamp(0.0, 1.0) * ((_leave - t) / 0.04).clamp(0.0, 1.0);
          return Stack(children: [
            Positioned(
              left: x,
              bottom: widget.bottom + hopY,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _poke,
                child: SizedBox(
                  width: _w,
                  height: _h,
                  child: CustomPaint(
                    painter: _BuddyPainter(
                      step: _step.value,
                      walking: !standing,
                      talking: talk,
                      wave: standing ? t : 0,
                      blink: (t * 9.5 % 1) > 0.94,
                    ),
                  ),
                ),
              ),
            ),
            if (bubbleIn > 0)
              Positioned(
                left: (x - 40).clamp(8.0, box.maxWidth - 190),
                bottom: widget.bottom + hopY + _h + 2,
                child: IgnorePointer(
                  child: Transform.scale(
                    scale: 0.6 + 0.4 * bubbleIn,
                    alignment: Alignment.bottomCenter,
                    child: Opacity(opacity: bubbleIn, child: _Bubble(text: _say)),
                  ),
                ),
              ),
          ]);
        },
      );
    });
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(maxWidth: 182),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF111113), width: 2),
          boxShadow: const [BoxShadow(color: Color(0x26000000), blurRadius: 10, offset: Offset(0, 3))],
        ),
        child: Text(text,
            style: const TextStyle(fontFamily: kSans, fontSize: 13.5, height: 1.2, fontWeight: FontWeight.w800, color: Color(0xFF111113), decoration: TextDecoration.none)),
      );
}

/// The buddy, drawn: a white clapperboard body, the striped clapper on top
/// that snaps while it talks, googly eyes looking the way it walks, rosy
/// cheeks, and two legs in a walk cycle.
class _BuddyPainter extends CustomPainter {
  _BuddyPainter({required this.step, required this.walking, required this.talking, required this.wave, required this.blink});
  final double step; // 0..1 walk cycle
  final bool walking, talking, blink;
  final double wave; // trip time while standing, drives the waving arm

  static const ink = Color(0xFF111113);
  static const yellow = Color(0xFFF5F5F7); // the slate: white, like a real one
  static const limb = Color(0xFFB9BFCB);   // arms, legs, shoes: light, so they read on the dark app

  @override
  void paint(Canvas canvas, Size s) {
    final line = Paint()
      ..color = ink
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..style = PaintingStyle.fill;
    final limbs = Paint()
      ..color = limb
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final ph = step * math.pi * 2;
    final bob = walking ? -(math.sin(ph * 2).abs()) * 3 : 0.0;

    // ground shadow
    fill.color = const Color(0x1FFFFFFF);
    canvas.drawOval(Rect.fromCenter(center: Offset(s.width / 2, s.height - 3), width: 44, height: 7), fill);

    // legs and shoes (the shoes point left, the way it walks)
    for (final (hipX, sign) in [(28.0, 1.0), (46.0, -1.0)]) {
      final swing = walking ? math.sin(ph) * 0.55 * sign : 0.0;
      final hip = Offset(hipX, 62 + bob);
      final foot = hip + Offset(math.sin(swing) * 15, math.cos(swing) * 15);
      canvas.drawLine(hip, foot, limbs);
      fill.color = limb;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(foot.dx - 9, foot.dy - 2, 13, 7), const Radius.circular(4)), fill);
    }
    line.strokeWidth = 3;

    canvas.save();
    canvas.translate(0, bob);

    // arms: the left one swings as it walks, the right one waves when it stops
    final armSwing = walking ? math.sin(ph) * 0.5 : 0.0;
    final l0 = const Offset(12, 42);
    limbs.strokeWidth = 3;
    canvas.drawLine(l0, l0 + Offset(-9 * math.cos(armSwing), 12 + 4 * math.sin(armSwing)), limbs);
    final r0 = const Offset(62, 42);
    final waveA = wave > 0 ? -1.9 + math.sin(wave * 60) * 0.45 : 0.6 - armSwing;
    canvas.drawLine(r0, r0 + Offset(math.cos(waveA) * 13, math.sin(waveA) * 13), limbs);

    // body
    final body = RRect.fromRectAndRadius(const Rect.fromLTWH(10, 24, 54, 40), const Radius.circular(13));
    fill.color = yellow;
    canvas.drawRRect(body, fill);
    canvas.drawRRect(body, line);

    // clapper: hinged at its left end, snapping open while it talks
    final clap = talking ? (math.sin(wave * 90).abs() * 0.32 + 0.05) : 0.0;
    canvas.save();
    canvas.translate(10, 22);
    canvas.rotate(-clap);
    final slab = RRect.fromRectAndRadius(const Rect.fromLTWH(0, -11, 54, 11), const Radius.circular(4));
    fill.color = ink;
    canvas.drawRRect(slab, fill);
    canvas.save();
    canvas.clipRRect(slab);
    fill.color = Colors.white;
    for (var i = 0; i < 5; i++) {
      final x0 = 4.0 + i * 12;
      final path = Path()
        ..moveTo(x0, 0)
        ..lineTo(x0 + 6, 0)
        ..lineTo(x0 + 12, -11)
        ..lineTo(x0 + 6, -11)
        ..close();
      canvas.drawPath(path, fill);
    }
    canvas.restore();
    canvas.restore();

    // eyes, looking left
    for (final cx in [29.0, 46.0]) {
      final eye = Rect.fromCenter(center: Offset(cx, 39), width: 14, height: blink ? 2 : 16);
      fill.color = Colors.white;
      canvas.drawOval(eye, fill);
      canvas.drawOval(eye, line..strokeWidth = 2);
      if (!blink) {
        fill.color = ink;
        canvas.drawCircle(Offset(cx - 2.5, 40), 3.6, fill);
        fill.color = Colors.white;
        canvas.drawCircle(Offset(cx - 3.6, 38.6), 1.2, fill);
      }
    }
    line.strokeWidth = 3;

    // cheeks
    fill.color = const Color(0x99FF7A93);
    canvas.drawCircle(const Offset(20, 51), 4, fill);
    canvas.drawCircle(const Offset(55, 51), 4, fill);

    // mouth: a grin, or wide open while it talks
    if (talking) {
      final mouth = Path()
        ..moveTo(31, 51)
        ..quadraticBezierTo(37.5, 62, 44, 51)
        ..close();
      fill.color = ink;
      canvas.drawPath(mouth, fill);
      fill.color = const Color(0xFFFF6B81);
      canvas.drawCircle(const Offset(37.5, 56.5), 2.6, fill);
    } else {
      final smile = Path()
        ..moveTo(31, 52)
        ..quadraticBezierTo(37.5, 58, 44, 52);
      canvas.drawPath(smile, line..strokeWidth = 2.5);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BuddyPainter o) =>
      o.step != step || o.walking != walking || o.talking != talking || o.wave != wave || o.blink != blink;
}

// ─────────────────────────────────────────────────────────────────────────────
// Emoji burst (a like) and emoji rain (a finished export)
// ─────────────────────────────────────────────────────────────────────────────

class EmojiFx {
  /// A handful of reactions fly up out of [from] - the heart that was tapped.
  static void burst(BuildContext context, Rect from, {List<String> emoji = const ['❤️', '😂', '🔥', '💯', '😍', '🙌']}) {
    if (_calm(context)) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    HapticFeedback.lightImpact();
    late final OverlayEntry entry;
    entry = OverlayEntry(
        builder: (_) => Material(
              type: MaterialType.transparency,
              child: _Burst(origin: from.center, emoji: emoji, onDone: () => entry.remove()),
            ));
    overlay.insert(entry);
  }

  /// Emoji fall across the whole screen for a couple of seconds.
  static void rain(BuildContext context) {
    if (_calm(context)) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    HapticFeedback.mediumImpact();
    late final OverlayEntry entry;
    entry = OverlayEntry(builder: (_) => Material(type: MaterialType.transparency, child: _Rain(onDone: () => entry.remove())));
    overlay.insert(entry);
  }
}

class _Burst extends StatefulWidget {
  const _Burst({required this.origin, required this.emoji, required this.onDone});
  final Offset origin;
  final List<String> emoji;
  final VoidCallback onDone;
  @override
  State<_Burst> createState() => _BurstState();
}

class _BurstState extends State<_Burst> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))
    ..forward().whenComplete(widget.onDone);
  final _rnd = math.Random();
  late final List<(String, double, double, double, double)> _bits = List.generate(9, (i) {
    final angle = -math.pi / 2 + (_rnd.nextDouble() - 0.5) * 1.6; // mostly upward
    return (
      widget.emoji[i % widget.emoji.length],
      angle,
      90 + _rnd.nextDouble() * 110, // distance
      18 + _rnd.nextDouble() * 14, // size
      (_rnd.nextDouble() - 0.5) * 1.2, // spin
    );
  });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, __) {
          final t = Curves.easeOutCubic.transform(_c.value);
          final fade = (1 - ((_c.value - 0.55) / 0.45).clamp(0.0, 1.0));
          return Stack(children: [
            for (final b in _bits)
              Positioned(
                left: widget.origin.dx + math.cos(b.$2) * b.$3 * t - b.$4 / 2,
                top: widget.origin.dy + math.sin(b.$2) * b.$3 * t - b.$4 / 2 + 40 * _c.value * _c.value,
                child: Opacity(
                  opacity: fade,
                  child: Transform.rotate(
                    angle: b.$5 * t,
                    child: Transform.scale(
                      scale: 0.4 + 0.8 * Curves.easeOutBack.transform(_c.value.clamp(0.0, 1.0)),
                      child: Text(b.$1, style: TextStyle(fontSize: b.$4, decoration: TextDecoration.none)),
                    ),
                  ),
                ),
              ),
          ]);
        },
      ),
    );
  }
}

class _Rain extends StatefulWidget {
  const _Rain({required this.onDone});
  final VoidCallback onDone;
  @override
  State<_Rain> createState() => _RainState();
}

class _RainState extends State<_Rain> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600))
    ..forward().whenComplete(widget.onDone);
  final _rnd = math.Random();
  late final List<(String, double, double, double, double, double)> _drops = List.generate(34, (i) => (
        _memeEmoji[_rnd.nextInt(_memeEmoji.length)],
        _rnd.nextDouble(), // x, as a fraction of the width
        _rnd.nextDouble() * 0.35, // start delay, fraction of the run
        0.45 + _rnd.nextDouble() * 0.4, // fall time, fraction of the run
        22 + _rnd.nextDouble() * 18, // size
        (_rnd.nextDouble() - 0.5) * 3, // spin
      ));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Stack(children: [
          for (final d in _drops)
            () {
              final local = ((_c.value - d.$3) / d.$4).clamp(0.0, 1.0);
              if (local <= 0 || local >= 1) return const SizedBox.shrink();
              final y = -50 + (size.height + 100) * Curves.easeIn.transform(local);
              final x = d.$2 * (size.width - d.$5) + math.sin(local * math.pi * 2) * 14;
              return Positioned(
                left: x,
                top: y,
                child: Transform.rotate(
                  angle: d.$6 * local,
                  child: Text(d.$1, style: TextStyle(fontSize: d.$5, decoration: TextDecoration.none)),
                ),
              );
            }(),
        ]),
      ),
    );
  }
}
