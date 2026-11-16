import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/brand_logo.dart';
import '../../core/theme.dart';
import '../../models/clip.dart';
import '../../services/billing_service.dart';
import '../../services/catalog_service.dart';
import '../../state/auth_controller.dart';
import '../../widgets/fun_fx.dart';
import '../../widgets/skeleton_grid.dart';
import 'home_shell.dart';

/// Home: the wordmark header, then rows of clips - the newest uploads, the
/// admin's picks, then one row per category with a way into Explore. The
/// footage carries no text; the title sits under each clip.
class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});
  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _CatRow {
  _CatRow(this.name, this.slug, this.clips);
  final String name;
  final String? slug;
  final List<Clip> clips;
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  final _scroll = ScrollController();
  List<_CatRow> _rows = [];
  List<Clip> _newest = []; // the latest uploads, so a creator sees theirs
  List<Clip> _featured = []; // the admin's picks
  Map<String, dynamic>? _sub; // active subscription or null
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    homeTab.addListener(_onTab);
    _boot();
  }

  void _onTab() {
    if (homeTab.value == 0 && mounted && !_loading) _refreshSub();
  }

  @override
  void dispose() {
    homeTab.removeListener(_onTab);
    _scroll.dispose();
    super.dispose();
  }

  CatalogService get _cs => context.read<CatalogService>();
  bool get _hasPlan => (_sub?['status']?.toString())?.toLowerCase() == 'active';

  /// The plan by its own name ("Basic", "Professional"), as the server sends it.
  String get _planName {
    final n = (_sub?['plan_name'] ?? _sub?['plan'] ?? '').toString().trim();
    return n.isEmpty ? 'Pro' : n;
  }

  /// The plan as a short tag for the header: "Professional" is PRO, "Basic" is
  /// BASIC, anything else its first word, so the tag never crowds the bell.
  String get _planTag {
    final n = _planName.trim();
    if (n.toLowerCase().startsWith('pro')) return 'PRO';
    final first = n.split(RegExp(r'\s+')).first.toUpperCase();
    return first.length > 7 ? first.substring(0, 7) : first;
  }

  Future<void> _refreshSub() async {
    try {
      final s = await context.read<BillingService>().subscription();
      if (mounted) setState(() => _sub = s);
    } catch (_) {}
  }

  Future<void> _boot({bool force = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    if (force) _cs.clearCache(); // pull-to-refresh: fresh; otherwise the cache is instant
    _refreshSub();
    try {
      // Newest, featured and the category list run at once; each category's
      // row is then fetched in parallel too, so the page fills in one go.
      final gathered = await Future.wait<Object?>([
        _cs.listClips(sort: 'newest', limit: 12, force: force).catchError((_) => <Clip>[]),
        _cs.listClips(featured: true, limit: 10, force: force).catchError((_) => <Clip>[]),
        _cs.categories(force: force),
      ]);
      _newest = gathered[0] as List<Clip>;
      _featured = gathered[1] as List<Clip>;
      final cats = gathered[2] as List<Map<String, dynamic>>;
      final rowFutures = cats.map((c) {
        final slug = (c['slug'] as String?) ?? c['name'] as String?;
        final name = (c['name'] as String?) ?? 'Clips';
        return _cs
            .listClips(category: slug, limit: 12, sort: 'trending', force: force)
            .then<_CatRow?>((clips) => clips.isNotEmpty ? _CatRow(name, slug, clips) : null)
            .catchError((_) => null);
      }).toList();
      var rows = (await Future.wait(rowFutures)).whereType<_CatRow>().toList();
      // no category produced a row: one Trending row instead of an empty page
      if (rows.isEmpty) {
        final all = await _cs.listClips(limit: 18, sort: 'trending', force: force);
        if (all.isNotEmpty) rows = [_CatRow('Trending', null, all)];
      }
      if (!mounted) return;
      setState(() => _rows = rows);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _onScroll() {
    final dir = _scroll.position.userScrollDirection;
    if (_scroll.position.pixels < 120) {
      navMinimized.value = false;
    } else if (dir == ScrollDirection.reverse) {
      navMinimized.value = true;
    } else if (dir == ScrollDirection.forward) {
      navMinimized.value = false;
    }
  }

  void _open(List<Clip> list, int i) => context.push('/player', extra: {'clips': list, 'index': i});

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Column(children: [_header(), const Expanded(child: SkeletonGrid(count: 12))]);
    }
    if (_error != null) return _ErrorState(onRetry: _boot);
    return Stack(children: [
      RefreshIndicator(
      onRefresh: () => _boot(force: true),
      color: AppColors.ink,
      child: ListView(
        controller: _scroll,
        padding: EdgeInsets.only(bottom: 24 + MediaQuery.of(context).viewPadding.bottom),
        children: [
          _header(),
          if (_newest.isNotEmpty) _rail('Newly released', _newest, null),
          if (_featured.isNotEmpty) _rail('Featured', _featured, null),
          for (final row in _rows)
            _rail(row.name, row.clips, () {
              exploreCategory.value = row.slug;
              homeTab.value = 1;
            }),
          const SizedBox(height: 4),
        ],
      ),
      ),
      const Positioned.fill(child: MemeBuddy()),
    ]);
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
      child: Row(children: [
        Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: AppColors.signal, borderRadius: BorderRadius.circular(9)),
          child: const ClipCartLogo(size: 26, color: AppColors.onSignal),
        ),
        const SizedBox(width: 9),
        const Text('ClipCart', style: TextStyle(fontFamily: kSans, fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: AppColors.ink)),
        const Spacer(),
        _planPill(),
        const SizedBox(width: 8),
        Material(
          color: AppColors.surface,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => context.push('/notifications'),
            child: const SizedBox(
              width: 40,
              height: 40,
              child: Icon(Icons.notifications_none_rounded, size: 22, color: AppColors.ink, semanticLabel: 'Notifications'),
            ),
          ),
        ),
      ]),
    );
  }

  // The header's one button, in the states a person can act on: Subscribe with
  // no plan, Renew while it runs out, a quiet Pro otherwise. An admin gets the
  // studio instead.
  Widget _planPill() {
    if (context.watch<AuthController>().user?.isEditor == true) {
      return _HeaderPill(label: 'Studio', bg: AppColors.ink, fg: AppColors.bg, onTap: () => context.push('/creator'));
    }
    Future<void> plans() async {
      await context.push('/plans');
      if (mounted) _refreshSub();
    }

    final expiresRaw = _sub?['expires_at'] ?? _sub?['current_period_end'] ?? _sub?['end_at'];
    final expires = expiresRaw is String ? DateTime.tryParse(expiresRaw) : null;
    final daysLeft = expires?.difference(DateTime.now()).inDays;
    if (_hasPlan) {
      final ending = daysLeft != null && daysLeft >= 0 && daysLeft <= 7;
      final left = daysLeft == null || daysLeft < 0 ? '' : (daysLeft == 0 ? ', ends today' : ', ${daysLeft}d left');
      return ending
          ? _HeaderPill(label: 'Renew$left', bg: AppColors.warnBg, fg: AppColors.warnText, onTap: plans)
          // a compact tag, with the full 40 dp height still tappable
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: plans,
              child: SizedBox(
                height: 40,
                child: Center(child: ProBadge(size: ProSize.medium, label: _planTag, semanticLabel: '$_planName plan')),
              ),
            );
    }
    return _HeaderPill(label: 'Subscribe', bg: AppColors.brand, fg: AppColors.onBrand, onTap: plans);
  }

  /// A face for each shelf, as the client's Home mockup has it. Matched on the
  /// category name because categories are admin-managed and carry no emoji of
  /// their own; anything unrecognised gets the neutral one, so a new category
  /// never looks broken.
  static const Map<String, String> _railEmoji = {
    'newly released': '✨',
    'featured': '⭐',
    'trending': '🔥',
    'anime': '🌸',
    'comedy': '😂',
    'movie edits': '🎬',
    'reactions': '😮',
    'wholesome': '💛',
  };

  String _emojiFor(String title) => _railEmoji[title.trim().toLowerCase()] ?? '🎞️';

  // One row: a heading, then the clips side by side with their titles below.
  Widget _rail(String title, List<Clip> clips, VoidCallback? onSeeAll) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 6, 6),
        child: SizedBox(
          // every heading the same height, with or without See all
          height: 30,
          child: Row(children: [
          ExcludeSemantics(child: Text(_emojiFor(title), style: const TextStyle(fontSize: 18, height: 1.1))),
          const SizedBox(width: 8),
          Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: T.section)),
          if (onSeeAll != null)
            TextButton(
              onPressed: onSeeAll,
              style: TextButton.styleFrom(
                foregroundColor: AppColors.ink,
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                textStyle: const TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w700),
              ),
              child: const Text('See all'),
            ),
          ]),
        ),
      ),
      SizedBox(
        height: _RailCard.width * 16 / 9 + 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: clips.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, i) => _RailCard(
            clip: clips[i],
            locked: clips[i].isPro && !_hasPlan,
            onTap: () => _open(clips, i),
          ),
        ),
      ),
    ]);
  }
}

/// A 9:16 clip with its duration and, on a gated clip, a lock - and nothing
/// written on the footage. The title sits underneath.
class _RailCard extends StatelessWidget {
  const _RailCard({required this.clip, required this.locked, required this.onTap});
  final Clip clip;
  final bool locked;
  final VoidCallback onTap;

  static const width = 108.0;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '${clip.title}${clip.isPro ? ', Pro' : ''}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: width,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(R.thumb),
              child: SizedBox(
                width: width,
                height: width * 16 / 9,
                child: Stack(fit: StackFit.expand, children: [
                  const ColoredBox(color: AppColors.mediaPlaceholder),
                  if (clip.thumb != null)
                    CachedNetworkImage(
                      imageUrl: clip.thumb!,
                      fit: BoxFit.cover,
                      memCacheWidth: 320,
                      fadeInDuration: const Duration(milliseconds: 180),
                      placeholder: (_, __) => const ColoredBox(color: AppColors.mediaPlaceholder),
                      errorWidget: (_, __, ___) => const ColoredBox(color: AppColors.mediaPlaceholder),
                    ),
                  Positioned(left: 7, bottom: 7, child: _Chip(text: clip.durationLabel)),
                  if (clip.isPro) const Positioned(left: 7, top: 7, child: ProBadge()),
                  if (clip.usesLabel != null)
                    Positioned(right: 7, bottom: 7, child: _Chip(text: clip.usesLabel!, icon: Icons.download_rounded)),
                  // play badge, and the lock beside it on a gated clip - the
                  // same as the Explore grid, so a clip reads the same in both
                  Positioned(
                    top: 7,
                    right: 7,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const _CornerBadge(icon: Icons.play_arrow_rounded),
                      if (locked) ...[
                        const SizedBox(width: 4),
                        const _CornerBadge(icon: Icons.lock_outline_rounded),
                      ],
                    ]),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 6),
            // two lines: a caption cut after three words is not a caption
            Text(clip.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontFamily: kSans, fontSize: 12.5, height: 1.25, fontWeight: FontWeight.w600, color: AppColors.ink)),
          ]),
        ),
      ),
    );
  }
}

class _CornerBadge extends StatelessWidget {
  const _CornerBadge({required this.icon});
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
        width: 24,
        height: 24,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: const Color(0x8C000000), borderRadius: BorderRadius.circular(R.pill)),
        child: Icon(icon, size: 13, color: Colors.white),
      );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text, this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(color: const Color(0xA8000000), borderRadius: BorderRadius.circular(R.pill)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 10, color: Colors.white), const SizedBox(width: 3)],
          Text(text, style: const TextStyle(fontFamily: kSans, fontSize: 10.5, height: 1.0, fontWeight: FontWeight.w700, color: Colors.white)),
        ]),
      );
}

class _HeaderPill extends StatelessWidget {
  const _HeaderPill({required this.label, required this.bg, required this.fg, required this.onTap});
  final String label;
  final Color bg, fg;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: bg,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(label, style: TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w800, color: fg)),
            ]),
          ),
        ),
      );
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});
  final Future<void> Function() onRetry;
  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        const SizedBox(height: 140),
        const Center(child: Text('Clips could not load. Check your connection.', textAlign: TextAlign.center, style: T.body)),
        const SizedBox(height: 12),
        Center(child: SizedBox(width: 200, child: OutlinedButton(onPressed: onRetry, child: const Text('Try again')))),
      ],
    );
  }
}
