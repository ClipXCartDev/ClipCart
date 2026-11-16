import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/api_client.dart';
import '../../core/brand_logo.dart';
import '../../core/runtime_config.dart';
import '../../core/theme.dart';

/// The first screen anyone sees.
///
/// The product is the picture: three clips from the catalogue dealt out as
/// posters, then one line on what you do
/// with them and the two ways in. Without a connection the cards are blank
/// and the screen still works.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> with SingleTickerProviderStateMixin {
  // the one moment of motion: the cards are dealt out from a stack
  late final AnimationController _deal =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 750));
  List<({String thumb, String? title})> _clips = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _deal.value = 1;
    } else if (!_deal.isAnimating && _deal.value == 0) {
      _deal.forward();
    }
  }

  Future<void> _load() async {
    try {
      final r = await context.read<ApiClient>().dio.get('/showcase');
      final items = ((r.data as Map)['items'] as List?) ?? const [];
      final clips = [
        for (final i in items)
          if (i is Map && i['thumb'] is String)
            (thumb: RuntimeConfig.absolute(i['thumb'] as String), title: i['title'] as String?),
      ];
      if (mounted && clips.isNotEmpty) setState(() => _clips = clips);
    } catch (_) {/* the cards stay blank */}
  }

  @override
  void dispose() {
    _deal.dispose();
    super.dispose();
  }

  String? _thumb(int i) => _clips.isEmpty ? null : _clips[i % _clips.length].thumb;

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Padding(
        padding: EdgeInsets.only(top: pad.top, bottom: pad.bottom),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
            child: Row(children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: AppColors.signal, borderRadius: BorderRadius.circular(9)),
                child: const ClipCartLogo(size: 26),
              ),
              const SizedBox(width: 9),
              const Text('ClipCart', style: TextStyle(fontFamily: kSans, fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: AppColors.ink)),
            ]),
          ),
          Expanded(
            child: ExcludeSemantics(
              child: LayoutBuilder(builder: (context, box) {
                // the deck is drawn for a 390-wide phone and scaled to fit
                final s = math.min(box.maxWidth / 390, box.maxHeight / 470).clamp(0.45, 1.25);
                return Center(
                  child: SizedBox(
                    width: 390 * s,
                    height: 470 * s,
                    child: AnimatedBuilder(
                      animation: _deal,
                      builder: (context, _) {
                        final t = Curves.easeOutBack.transform(_deal.value);
                        Widget place(double left, double top, double deg, Widget card) => Positioned(
                              left: (195 - 109 + (left - 195 + 109) * t) * s,
                              top: (64 + (top - 64) * t) * s,
                              child: Transform.rotate(angle: deg * t * math.pi / 180, child: card),
                            );
                        return Stack(clipBehavior: Clip.none, children: [
                          place(40, 40, -8, _DeckCard(width: 172 * s, thumb: _thumb(1))),
                          place(178, 24, 7, _DeckCard(width: 172 * s, thumb: _thumb(2))),
                          place(86, 64, -1.5, _DeckCard(width: 218 * s, thumb: _thumb(0))),
                        ]);
                      },
                    ),
                  ),
                );
              }),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Funny movie clips, ready to make yours.',
                  style: TextStyle(fontFamily: kSans, fontSize: 34, height: 1.06, fontWeight: FontWeight.w800, letterSpacing: -1.1, color: AppColors.ink)),
              SizedBox(height: 12),
              Text('Pick a clip, put your captions and logo on it, and export it in a minute.',
                  style: TextStyle(fontFamily: kSans, fontSize: 16, height: 1.45, color: AppColors.inkMuted)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 26, 24, 14),
            child: Column(children: [
              SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton(
                  onPressed: () => context.go('/register'),
                  style: FilledButton.styleFrom(textStyle: const TextStyle(fontFamily: kSans, fontSize: 17, fontWeight: FontWeight.w800)),
                  child: const Text('Create free account'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: OutlinedButton(
                  onPressed: () => context.go('/login'),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppColors.surface,
                    foregroundColor: AppColors.ink,
                    side: const BorderSide(color: AppColors.line),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    textStyle: const TextStyle(fontFamily: kSans, fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  child: const Text('I have an account'),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// A clip dealt onto the onboarding deck: a 9:16 poster, nothing written on it.
class _DeckCard extends StatelessWidget {
  const _DeckCard({required this.width, required this.thumb});
  final double width;
  final String? thumb;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: width * 16 / 9,
      decoration: BoxDecoration(
        color: AppColors.mediaPlaceholder,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [BoxShadow(color: Color(0x26000000), blurRadius: 24, offset: Offset(0, 10))],
      ),
      clipBehavior: Clip.antiAlias,
      child: thumb == null
          ? null
          : CachedNetworkImage(
              imageUrl: thumb!,
              fit: BoxFit.cover,
              memCacheWidth: 480,
              placeholder: (_, __) => const ColoredBox(color: AppColors.mediaPlaceholder),
              errorWidget: (_, __, ___) => const ColoredBox(color: AppColors.mediaPlaceholder),
            ),
    );
  }
}
