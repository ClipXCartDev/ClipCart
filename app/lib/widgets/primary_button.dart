import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme.dart';

/// Primary CTA - flat accent. The one colour that carries every commit action.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({super.key, required this.label, this.onPressed, this.loading = false, this.icon});

  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          color: enabled ? AppColors.brand : AppColors.brand.withValues(alpha: 0.38),
          borderRadius: BorderRadius.circular(R.inner),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(R.inner),
          onTap: loading ? null : onPressed,
          child: Container(
            height: 56,
            alignment: Alignment.center,
            child: loading
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: AppColors.onBrand))
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icon != null) ...[Icon(icon, color: AppColors.onBrand.withValues(alpha: enabled ? 1 : 0.5), size: 19), const SizedBox(width: 8)],
                      Text(label, style: TextStyle(fontFamily: kSans, color: AppColors.onBrand.withValues(alpha: enabled ? 1 : 0.5), fontWeight: FontWeight.w700, fontSize: 16)),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class GoogleButton extends StatelessWidget {
  const GoogleButton({super.key, this.onPressed, this.label = 'Continue with Google'});
  final VoidCallback? onPressed;
  final String label;

  @override
  Widget build(BuildContext context) {
    // Secondary/outlined style per the design: white, 1px --ln, ink text w500,
    // with a small conic-gradient dot standing in for the Google mark.
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.ink,
        side: const BorderSide(color: AppColors.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        // the real mark, not a rainbow dot standing in for it
        const SizedBox(width: 18, height: 18, child: CustomPaint(painter: _GoogleG())),
        const SizedBox(width: 10),
        Text(label, style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 16, color: AppColors.ink)),
      ]),
    );
  }
}

/// Google's four-colour G, drawn: an open ring in four arcs and the blue bar.
class _GoogleG extends CustomPainter {
  const _GoogleG();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width * 0.22;
    final r = (size.width - w) / 2;
    final c = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: c, radius: r);
    double rad(double d) => d * math.pi / 180;
    Paint p(int color) => Paint()
      ..color = Color(color)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w;
    canvas.drawArc(rect, rad(0), rad(42), false, p(0xFF4285F4));    // blue, lower right
    canvas.drawArc(rect, rad(42), rad(110), false, p(0xFF34A853));  // green, bottom
    canvas.drawArc(rect, rad(152), rad(63), false, p(0xFFFBBC05));  // yellow, left
    canvas.drawArc(rect, rad(215), rad(105), false, p(0xFFEA4335)); // red, over the top
    canvas.drawRect(Rect.fromLTRB(c.dx, c.dy - w / 2, c.dx + r + w / 2, c.dy + w / 2), Paint()..color = const Color(0xFF4285F4));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
