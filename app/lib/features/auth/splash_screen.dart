import 'package:flutter/material.dart';

import '../../core/brand_logo.dart';
import '../../core/theme.dart';

/// Shown for the moment it takes to learn whether someone is signed in.
///
/// It used to be a show of its own - a violet field of drifting glow orbs, a
/// pulsing halo and a shimmering wordmark - for a screen whose whole job is to
/// get out of the way. Now it is the launcher icon and the name, the way a
/// real app opens: the same mark the person just tapped, then the app.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _in =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 420))..forward();

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fade = CurvedAnimation(parent: _in, curve: Curves.easeOut);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Center(
        child: FadeTransition(
          opacity: fade,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 76,
              height: 76,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: AppColors.signal, borderRadius: BorderRadius.circular(20)),
              child: const ClipCartLogo(size: 58),
            ),
            const SizedBox(height: 18),
            const Text('ClipCart',
                style: TextStyle(fontFamily: kSans, fontSize: 26, height: 1.0, fontWeight: FontWeight.w800, letterSpacing: -0.6, color: AppColors.ink)),
          ]),
        ),
      ),
    );
  }
}
