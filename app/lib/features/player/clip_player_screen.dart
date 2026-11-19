import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../core/theme.dart';
import '../../core/ui_kit.dart';
import '../../models/clip.dart';
import '../../services/billing_service.dart';
import '../../services/catalog_service.dart';
import '../../services/font_service.dart';
import '../../widgets/designed_clip.dart';
import '../../widgets/fun_fx.dart';
import '../home/home_shell.dart';
import '../library/library_screen.dart' show LibraryPart, libraryShow;

/// Deep-link entry (/clip/:slug): fetch one clip, show it in the player.
class ClipPlayerScreen extends StatelessWidget {
  const ClipPlayerScreen({super.key, required this.slug});
  final String slug;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: FutureBuilder<Clip>(
        future: context.read<CatalogService>().getClip(slug),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(color: EdColors.brand));
          }
          if (snap.hasError || !snap.hasData) {
            return SafeArea(
              child: Stack(children: [
                Align(
                  alignment: Alignment.topLeft,
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () => context.canPop() ? context.pop() : context.go('/home'),
                  ),
                ),
                Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('Could not load clip', style: TextStyle(color: Colors.grey.shade400)),
                    const SizedBox(height: 12),
                    TextButton(onPressed: () => context.go('/home'), child: const Text('Go home', style: TextStyle(color: EdColors.brand))),
                  ]),
                ),
              ]),
            );
          }
          return ReelsPlayerScreen(clips: [snap.data!], startIndex: 0);
        },
      ),
    );
  }
}

/// §06 Video — a full-bleed clip player: swipe up/down between clips, each
/// auto-plays a looping preview. Tap to pause/play. Editing a clip spends one
/// credit (§11 credit-confirm sheet) before opening the editor.
class ReelsPlayerScreen extends StatefulWidget {
  const ReelsPlayerScreen({super.key, required this.clips, required this.startIndex});
  final List<Clip> clips;
  final int startIndex;

  @override
  State<ReelsPlayerScreen> createState() => _ReelsPlayerScreenState();
}

class _ReelsPlayerScreenState extends State<ReelsPlayerScreen> {
  late final PageController _pc;
  late int _current;
  final Map<int, VideoPlayerController> _ctrls = {};
  final Map<int, bool> _loading = {};
  final Set<String> _faved = {}; // clip ids saved this session (optimistic)
  final _heartKey = GlobalKey();
  // Client: audio should play by default (not muted). Only the CURRENT clip is
  // audible — neighbours stay muted via the `i == _current` gate in _sync/_ensure.
  bool _muted = false;
  int _gen = 0; // bumps whenever we tear controllers down; stale async _ensure bail on mismatch
  Map<String, dynamic>? _sub; // active subscription (drives editable / credit count) or null
  // per-clip edit state from the server (charged / exported / credits_left)
  final Map<String, Map<String, dynamic>> _edit = {};
  final Set<String> _stateLoading = {}; // clip ids whose edit-state is in flight
  bool _subLoading = true; // first subscription fetch in flight → never flash "Unlock"

  /// Each clip's creator layout, read once. Null for a clip with none.
  final Map<String, ClipDesign?> _designs = {};
  ClipDesign? _designOf(Clip clip) => _designs.putIfAbsent(clip.id, () => ClipDesign.from(clip.overlays));

  /// Height of the panel along the bottom, measured once it has laid out. A
  /// clip with layers is fitted above it, so its captions are not under the
  /// title and the button.
  double _panelH = 0;

  // ── plan / credit state ────────────────────────────────────────────────────
  bool get _hasPlan => (_sub?['status']?.toString())?.toLowerCase() == 'active';

  /// Whether this account may take this clip into the editor.
  ///
  /// A plan is what Pro clips cost. A free clip is free: the server has always
  /// allowed it without one (only `access == pro` is refused), and the free
  /// export is what the app's own mark and the mandatory handle are the price
  /// of. The app was refusing every clip without a plan, which made those two
  /// rules unreachable - nobody could ever be the free user they describe.
  bool _editableFor(Clip clip) => _hasPlan || !clip.isPro;

  /// Remaining edit credits — an int when the server sends a finite quota, or
  /// null when the plan is unlimited / the quota is unknown. Never fabricated.
  int? get _creditsLeft {
    final v = _sub?['edit_credits'] ?? _sub?['credits_left'];
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  /// Fetch this clip's edit state (cached per clip; `force` after an edit session).
  Future<void> _loadEditState(Clip clip, {bool force = false}) async {
    if (!force && _edit.containsKey(clip.id)) return;
    if (_stateLoading.contains(clip.id)) return;
    _stateLoading.add(clip.id);
    if (mounted) setState(() {});
    try {
      final s = await context.read<CatalogService>().editState(clip.id);
      if (mounted) setState(() => _edit[clip.id] = s);
    } catch (_) {
      // unknown → fall back to the subscription-only view
    } finally {
      _stateLoading.remove(clip.id);
      if (mounted) setState(() {});
    }
  }

  int? _clipCredits(Clip clip) {
    final v = _edit[clip.id]?['credits_left'];
    if (v is int) return v;
    if (v is num) return v.toInt();
    return _creditsLeft;
  }

  /// Leave the player and land on My Clips (the exported video lives there).
  void _viewExports() {
    libraryShow.value = LibraryPart.exported;
    homeTab.value = 3;
    if (context.canPop()) context.pop();
  }

  Future<void> _loadSub({bool force = false}) async {
    try {
      final s = await context.read<BillingService>().subscription(force: force);
      if (mounted) setState(() { _sub = s; _subLoading = false; });
    } catch (_) {
      if (mounted) setState(() => _subLoading = false);
      // leave _sub null → "Preview only" / Unlock affordance
    }
  }

  Future<void> _toggleFav(Clip clip) async {
    final id = clip.id;
    final wasFav = _faved.contains(id);
    HapticFeedback.selectionClick();
    setState(() => wasFav ? _faved.remove(id) : _faved.add(id));
    try {
      final cs = context.read<CatalogService>();
      wasFav ? await cs.unfavorite(id) : await cs.favorite(id);
    } catch (_) {
      if (mounted) setState(() => wasFav ? _faved.add(id) : _faved.remove(id)); // revert
    }
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    // Only the current clip carries audio; neighbours stay muted regardless.
    _ctrls.forEach((i, c) => c.setVolume((i == _current && !_muted) ? 1 : 0));
  }

  @override
  void initState() {
    super.initState();
    // clamp the start index so a bad/out-of-range index never crashes the build.
    _current = widget.clips.isEmpty ? 0 : widget.startIndex.clamp(0, widget.clips.length - 1);
    _pc = PageController(initialPage: _current);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    _loadSub();
    if (widget.clips.isNotEmpty) _loadEditState(widget.clips[_current]);
    // A creator's captions name the caption fonts the app ships with, which
    // load on first use; drawn before then they would fall back to the
    // system face.
    if (widget.clips.any((c) => _designOf(c) != null)) {
      context.read<FontService>().loadBuiltins();
    }
    // seed the heart state from the server so an already-saved clip shows filled
    // (prevents a silent unsave when the user taps a heart that was wrongly empty).
    context.read<CatalogService>().favoriteIds().then((ids) {
      if (mounted && ids.isNotEmpty) setState(() => _faved.addAll(ids));
    });
  }

  @override
  void dispose() {
    _gen++; // invalidate any in-flight _ensure
    for (final c in _ctrls.values) {
      c.dispose();
    }
    _ctrls.clear();
    _pc.dispose();
    super.dispose();
  }

  Future<void> _sync() async {
    // Mute + pause + rewind every non-current controller IMMEDIATELY so a
    // pre-buffered neighbour never bleeds audio for a frame after a swipe
    // (client-reported: "pehli video ka audio 1-2 sec play hota rehta hai").
    _ctrls.forEach((i, c) {
      if (i != _current) {
        c.setVolume(0);
        c.pause();
        c.seekTo(Duration.zero);
      }
    });
    // Play the CURRENT clip first — don't make its playback wait on the
    // neighbour prefetch network calls (that caused a 1-2s freeze on swipe).
    await _ensure(_current);
    // Warm the edit-state of the neighbours so a swipe lands on Edit/Continue/
    // View instantly instead of a "Checking your plan…" beat (cached per clip).
    for (final i in [_current, _current - 1, _current + 1]) {
      if (i >= 0 && i < widget.clips.length) _loadEditState(widget.clips[i]);
    }
    final cur = _ctrls[_current];
    if (cur != null) {
      cur.setVolume(_muted ? 0 : 1); // only the current clip is audible
      cur.play();
    }
    if (mounted) setState(() {}); // refresh chrome (heart / Edit bar) immediately
    // Then pre-buffer the neighbours (±1), kept muted+paused.
    for (final i in [_current - 1, _current + 1]) {
      if (i >= 0 && i < widget.clips.length) await _ensure(i);
    }
    _ctrls.forEach((i, c) {
      if (i != _current) {
        c.setVolume(0);
        c.pause();
      }
    });
    // drop controllers outside the window. Remove from the map + rebuild FIRST so
    // no VideoPlayer widget is still pointing at a controller we're about to dispose,
    // THEN dispose after the frame (prevents "used after dispose" on fast swipes).
    final keep = {_current, _current - 1, _current + 1};
    final drop = _ctrls.keys.where((i) => !keep.contains(i)).toList();
    final dropped = <VideoPlayerController>[];
    for (final i in drop) {
      final c = _ctrls.remove(i);
      if (c != null) dropped.add(c);
      _loading.remove(i);
    }
    if (mounted) setState(() {});
    if (dropped.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final c in dropped) {
          c.dispose();
        }
      });
    }
  }

  /// Free ALL reels video decoders before opening the editor — otherwise the
  /// editor's decoder + the reels current±1 decoders exhaust MediaCodec (SIGABRT
  /// "could not create MediaCodec.BufferInfo" on larger clips). Re-init on return.
  Future<void> _openEditor(Clip clip) async {
    _gen++; // invalidate any in-flight _ensure so it can't re-insert a decoder while the editor is open
    for (final c in _ctrls.values) {
      c.dispose();
    }
    _ctrls.clear();
    _loading.clear();
    if (mounted) setState(() {});
    await context.push('/editor', extra: clip);
    if (mounted) {
      _sync();
      _loadSub(force: true); // refresh the credit count after an edit session
      _loadEditState(clip, force: true); // charged / exported may have changed
    }
  }

  Future<void> _ensure(int i) async {
    if (_ctrls.containsKey(i) || _loading[i] == true) return;
    final gen = _gen; // snapshot: if controllers get torn down mid-init, abandon this one
    _loading[i] = true;
    try {
      final url = await context.read<CatalogService>().previewUrl(widget.clips[i].id);
      final c = VideoPlayerController.networkUrl(Uri.parse(url));
      await c.initialize();
      await c.setLooping(true);
      // Only the current clip is audible; pre-buffered neighbours stay muted so
      // they can't bleed sound before the user swipes to them.
      await c.setVolume((i == _current && !_muted) ? 1 : 0);
      if (!mounted || gen != _gen) {
        c.dispose(); // screen gone OR a teardown (editor/dispose) happened while we loaded
        return;
      }
      _ctrls[i] = c;
      if (i == _current) {
        c.play();
      } else {
        c.pause();
      }
      setState(() {});
    } catch (_) {
      // leave gradient/thumb fallback
    } finally {
      _loading[i] = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.clips.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: TextButton(
            onPressed: () => context.canPop() ? context.pop() : context.go('/home'),
            child: const Text('Could not load clip', style: TextStyle(color: Colors.white)),
          ),
        ),
      );
    }
    final clip = widget.clips[_current.clamp(0, widget.clips.length - 1)];
    final pad = MediaQuery.of(context).padding;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        // the clip fills the screen; everything else floats over it
        PageView.builder(
          controller: _pc,
          scrollDirection: Axis.vertical,
          itemCount: widget.clips.length,
          onPageChanged: (i) {
            setState(() {
              _current = i; // refresh the overlay for the new page at once
              _titleOpen = false;
            });
            _sync();
            _loadEditState(widget.clips[i]);
          },
          itemBuilder: (context, i) => _page(widget.clips[i], i),
        ),
        // top: a soft shade so the glass buttons read on a bright frame
        const Positioned(
          top: 0, left: 0, right: 0,
          child: IgnorePointer(
            child: SizedBox(
              height: 130,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x99000000), Color(0x00000000)],
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: pad.top + 6, left: 14, right: 14,
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            CircleIconBtn(
              Icons.arrow_back_rounded,
              size: H.mediaIconBtn + 4,
              glass: true,
              onTap: () => context.canPop() ? context.pop() : context.go('/home'),
            ),
            CircleIconBtn(
              _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              size: H.mediaIconBtn + 4,
              glass: true,
              onTap: _toggleMute,
            ),
          ]),
        ),
        // bottom: what the clip is and the one thing to do with it
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _ReportSize(
            onSize: (sz) {
              // the collapsed height: opening a long title must not shove the clip about
              if (!_titleOpen && mounted && (sz.height - _panelH).abs() > 1) setState(() => _panelH = sz.height);
            },
            child: _overlay(clip),
          ),
        ),
      ]),
    );
  }

  // The clip, as big as the screen allows: a vertical clip covers it edge to
  // edge; a wide one sits whole across the middle over a blur of itself.
  Widget _page(Clip clip, int i) {
    final c = _ctrls[i];
    final ready = c != null && c.value.isInitialized;
    void toggle() {
      if (c == null) return;
      setState(() { c.value.isPlaying ? c.pause() : c.play(); });
    }

    final design = _designOf(clip);
    if (design != null) return _designedPage(clip, design, c, ready, toggle);

    return LayoutBuilder(builder: (context, box) {
      final screen = box.maxWidth / box.maxHeight;
      final aspect = ready && c.value.aspectRatio > 0 ? c.value.aspectRatio : 9 / 16;
      // close enough to the screen's shape that cropping costs nothing worth keeping
      final cover = aspect <= screen * 1.35;
      return GestureDetector(
        onTap: toggle,
        child: Stack(fit: StackFit.expand, children: [
          if (!cover && clip.thumb != null)
            ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
              child: Opacity(
                opacity: 0.7,
                child: CachedNetworkImage(imageUrl: clip.thumb!, fit: BoxFit.cover, errorWidget: (_, __, ___) => _fill()),
              ),
            )
          else
            _fill(),
          // a wide clip sits a little above centre, in the space the title and
          // button below leave clear
          if (ready)
            FittedBox(
              fit: cover ? BoxFit.cover : BoxFit.contain,
              alignment: cover ? Alignment.center : const Alignment(0, -0.42),
              child: SizedBox(width: c.value.size.width, height: c.value.size.height, child: VideoPlayer(c)),
            )
          else if (clip.thumb != null)
            CachedNetworkImage(
              imageUrl: clip.thumb!,
              fit: cover ? BoxFit.cover : BoxFit.contain,
              alignment: cover ? Alignment.center : const Alignment(0, -0.42),
              errorWidget: (_, __, ___) => const SizedBox.shrink(),
            )
          else
            const Center(child: CircularProgressIndicator(color: EdColors.brand)),
          // only while paused: a permanent disc over a playing clip reads as stuck
          if (ready && !c.value.isPlaying)
            Center(child: GlassPlayButton(playing: false, size: 66, onTap: toggle)),
        ]),
      );
    });
  }

  /// A clip that came with layers, shown whole and as wide as the screen.
  ///
  /// Whole, because a title in the top band or a logo on the edge is the
  /// point of the layout and cropping the frame would cut them. As wide as
  /// the screen, because fitting it above the bottom panel left a strip down
  /// each side on taller panels (client, 2026-11-18). When the full-width
  /// frame fits above the panel it is centred there; when it does not, it
  /// starts under the status bar and the panel lies over its foot, as on any
  /// reels app.
  Widget _designedPage(Clip clip, ClipDesign design, VideoPlayerController? c, bool ready, VoidCallback toggle) {
    final top = MediaQuery.of(context).padding.top;
    // the panel's first stretch is a fade over the footage, not content
    final bottom = math.max(0.0, _panelH - 70);
    final video = ready ? c!.value.size : const Size(720, 1280);
    final f = design.frameFor(video);
    final ar = f.width / f.height;
    return GestureDetector(
      onTap: toggle,
      child: LayoutBuilder(builder: (context, box) {
        var w = box.maxWidth, h = w / ar;
        if (h > box.maxHeight - top) {
          h = box.maxHeight - top;
          w = h * ar;
        }
        final room = box.maxHeight - top - bottom;
        final y = h <= room ? top + (room - h) / 2 : top;
        return Stack(children: [
          // black, so a Fit frame's own black bands run on into the screen
          const Positioned.fill(child: ColoredBox(color: Colors.black)),
          Positioned(
            left: (box.maxWidth - w) / 2,
            top: y,
            width: w,
            height: h,
            child: ready
                ? FittedBox(fit: BoxFit.fill, child: DesignedClip(controller: c!, design: design))
                : ColoredBox(
                    color: Color(design.project.videoBgColor),
                    child: clip.thumb != null
                        ? CachedNetworkImage(
                            imageUrl: clip.thumb!,
                            fit: BoxFit.contain,
                            errorWidget: (_, __, ___) => const SizedBox.shrink(),
                          )
                        : const Center(child: CircularProgressIndicator(color: EdColors.brand)),
                  ),
          ),
          if (ready && !c!.value.isPlaying)
            Center(child: GlassPlayButton(playing: false, size: 66, onTap: toggle)),
        ]);
      }),
    );
  }

  // A thin bar along the bottom edge; tap or drag it to seek.
  Widget _scrubber(VideoPlayerController c) {
    void seekTo(double frac, int durMs) {
      c.seekTo(Duration(milliseconds: (frac.clamp(0.0, 1.0) * durMs).round()));
    }

    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: c,
      builder: (context, v, _) {
        final durMs = v.duration.inMilliseconds;
        final posMs = durMs == 0 ? 0 : v.position.inMilliseconds.clamp(0, durMs);
        final frac = durMs == 0 ? 0.0 : posMs / durMs;
        return Semantics(
          label: 'Position ${_fmt(v.position)} of ${_fmt(v.duration)}',
          child: LayoutBuilder(builder: (context, cons) {
            final w = cons.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => seekTo(d.localPosition.dx / w, durMs),
              onHorizontalDragUpdate: (d) => seekTo(d.localPosition.dx / w, durMs),
              child: SizedBox(
                height: 16, // touch target around the 3px track
                child: Stack(alignment: Alignment.centerLeft, children: [
                  Container(
                    height: 3,
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(2)),
                  ),
                  Container(
                    height: 3,
                    width: (w * frac).clamp(0.0, w),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(2)),
                  ),
                ]),
              ),
            );
          }),
        );
      },
    );
  }

  bool _titleOpen = false;

  /// Everything about this clip, floating on a shade over the bottom of the
  /// footage. The button names the one next step for this clip.
  Widget _overlay(Clip clip) {
    final editable = _editableFor(clip);
    final st = _edit[clip.id];
    final charged = st?['charged'] == true;
    final exported = st?['exported'] == true;
    final credits = _clipCredits(clip);
    final saved = _faved.contains(clip.id);
    // Until the plan + this clip's state are known, show a neutral "checking"
    // state: a Pro member must never see "Unlock" for a second and get bounced
    // to the plans page.
    final checking = _subLoading || (editable && st == null && _stateLoading.contains(clip.id));
    // One edit == one purchase: the button reflects exactly where this clip is.
    final String note, label;
    final VoidCallback? onTap;
    Future<void> plans() async {
      await context.push('/plans');
      if (mounted) { _loadSub(force: true); _loadEditState(clip, force: true); }
    }

    if (checking) {
      note = 'Checking your plan…';
      label = 'Edit this clip';
      onTap = null;
    } else if (exported) {
      note = 'You exported this clip. It is final.';
      label = 'View export';
      onTap = _viewExports;
    } else if (charged) {
      note = 'Your edit is saved. Carry on, no extra credit.';
      label = 'Continue editing';
      onTap = () => _openEditor(clip);
    } else if (!editable) {
      note = 'A Pro clip. Subscribe to edit and export it.';
      label = 'Subscribe to edit';
      onTap = plans;
    } else if (_hasPlan && credits != null && credits <= 0) {
      // Only a plan has credits to run out of.
      note = 'No credits left. Renew to edit more clips.';
      label = 'Renew plan';
      onTap = plans;
    } else if (!_hasPlan) {
      note = 'Free export, with the ClipCart mark and your handle.';
      label = 'Edit this clip';
      onTap = () => _showCreditSheet(clip);
    } else {
      note = credits == null ? 'Included in your plan.' : 'Uses 1 of your $credits credits.';
      label = 'Edit this clip';
      onTap = () => _showCreditSheet(clip);
    }

    final kind = (clip.genre ?? '').isNotEmpty ? clip.genre! : (clip.category ?? '');
    final chips = <String>[
      if ((clip.movieName ?? '').isNotEmpty) clip.movieName!,
      if (kind.isNotEmpty) kind,
      if ((clip.durationSec ?? 0) > 0) clip.durationLabel,
      if ((clip.editorName ?? '').isNotEmpty) 'by ${clip.editorName}',
    ];
    final c = _ctrls[_current];
    final bottom = MediaQuery.of(context).padding.bottom;
    const titleStyle = TextStyle(
      fontFamily: kSans, fontSize: 19, height: 1.25, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: Colors.white,
      shadows: [Shadow(color: Color(0x99000000), blurRadius: 8)],
    );
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xB3000000), Color(0xF2000000)],
          stops: [0.0, 0.42, 1.0],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 70, 16, bottom + 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          if (clip.isPro) const Padding(padding: EdgeInsets.only(bottom: 8), child: ProBadge(size: ProSize.medium)),
          // The title is the clip's caption: two lines, and the rest a tap away
          // rather than cut off mid-joke.
          LayoutBuilder(builder: (context, box) {
            final tp = TextPainter(
              text: TextSpan(text: clip.title, style: titleStyle),
              maxLines: 2,
              textDirection: TextDirection.ltr,
              textScaler: MediaQuery.textScalerOf(context),
            )..layout(maxWidth: box.maxWidth);
            final long = tp.didExceedMaxLines;
            tp.dispose();
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: long ? () => setState(() => _titleOpen = !_titleOpen) : null,
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                alignment: Alignment.topLeft,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(clip.title, maxLines: _titleOpen ? null : 2, overflow: _titleOpen ? null : TextOverflow.ellipsis, style: titleStyle),
                  if (long)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(_titleOpen ? 'less' : 'more',
                          style: const TextStyle(fontFamily: kSans, fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xCCFFFFFF))),
                    ),
                ]),
              ),
            );
          }),
          if (chips.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final t in chips)
                ClipRRect(
                  borderRadius: BorderRadius.circular(R.pill),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0x26FFFFFF),
                        borderRadius: BorderRadius.circular(R.pill),
                        border: Border.all(color: const Color(0x1FFFFFFF)),
                      ),
                      child: Text(t, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontFamily: kSans, fontSize: 12.5, fontWeight: FontWeight.w600, color: Colors.white)),
                    ),
                  ),
                ),
            ]),
          ],
          const SizedBox(height: 10),
          Text(note, style: const TextStyle(fontFamily: kSans, fontSize: 13, height: 1.3, color: Color(0xB3FFFFFF))),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: SizedBox(
                height: 52,
                child: FilledButton(
                  onPressed: onTap,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF0B0B0D),
                    disabledBackgroundColor: const Color(0x33FFFFFF),
                    disabledForegroundColor: const Color(0x99FFFFFF),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    textStyle: const TextStyle(fontFamily: kSans, fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Semantics(
              button: true,
              toggled: saved,
              label: saved ? 'Liked' : 'Like this clip',
              child: ClipRRect(
                key: _heartKey,
                borderRadius: BorderRadius.circular(16),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: Material(
                    color: const Color(0x26FFFFFF),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: const BorderSide(color: Color(0x26FFFFFF)),
                    ),
                    child: InkWell(
                      onTap: () {
                        // a like gets a burst of reactions; an unlike just goes quiet
                        if (!_faved.contains(clip.id)) {
                          final box = _heartKey.currentContext?.findRenderObject() as RenderBox?;
                          if (box != null) EmojiFx.burst(context, box.localToGlobal(Offset.zero) & box.size);
                        }
                        _toggleFav(clip);
                      },
                      child: SizedBox(
                        width: 52,
                        height: 52,
                        child: Icon(saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                            size: 24, color: saved ? const Color(0xFFFF4D67) : Colors.white),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          if (c != null && c.value.isInitialized) _scrubber(c) else const SizedBox(height: 16),
        ]),
      ),
    );
  }

  // ── §11 credit confirm ──────────────────────────────────────────────────────
  /// What opening a free clip without a plan means, said before it happens.
  void _showFreeEditSheet(Clip clip) {
    showAppSheet(context, (ctx) {
      Widget point(IconData icon, String text) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 17, color: AppColors.ink),
              const SizedBox(width: 10),
              Expanded(
                child: Text(text,
                    style: const TextStyle(
                        fontFamily: kSans, fontSize: 13, height: 1.5,
                        fontWeight: FontWeight.w400, color: AppColors.inkMuted)),
              ),
            ]),
          );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44, height: 44, alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.brandTint, borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.edit_outlined, size: 22, color: AppColors.ink),
          ),
          const SizedBox(height: 16),
          const Text('Edit this clip for free',
              style: TextStyle(fontFamily: kSans, fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: AppColors.ink)),
          const SizedBox(height: 12),
          point(Icons.branding_watermark_outlined, 'Free exports carry the ClipCart mark.'),
          point(Icons.alternate_email_rounded, 'Add your handle. It goes on the clip, and the export needs it.'),
          point(Icons.lock_outline_rounded, 'Once you export, this clip is final and cannot be re-edited.'),
          const SizedBox(height: 10),
          PrimaryBtn('Open editor', onTap: () {
            Navigator.of(ctx).pop();
            _openEditor(clip);
          }),
          const SizedBox(height: 4),
          GhostBtn('See plans', onTap: () async {
            Navigator.of(ctx).pop();
            await context.push('/plans');
            if (mounted) { _loadSub(force: true); _loadEditState(clip, force: true); }
          }),
        ],
      );
    });
  }

  void _showCreditSheet(Clip clip) {
    // Without a plan there are no credits to spend, so there is no accounting
    // to show - only what a free export will carry.
    if (!_hasPlan) {
      _showFreeEditSheet(clip);
      return;
    }
    final left = _clipCredits(clip);
    final unlimited = left == null;
    final leftLabel = left == null ? 'Unlimited' : '$left';
    final afterLabel = left == null ? 'Unlimited' : '${left > 0 ? left - 1 : 0}';
    showAppSheet(context, (ctx) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44, height: 44, alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.brandTint, borderRadius: BorderRadius.circular(12)),
            child: Icon(unlimited ? Icons.all_inclusive_rounded : Icons.toll_outlined,
                size: 22, color: AppColors.ink),
          ),
          const SizedBox(height: 16),
          Text(
            unlimited ? 'Open this clip in the editor?' : 'Opening the editor uses 1 credit',
            style: const TextStyle(fontFamily: kSans, fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: AppColors.ink),
          ),
          const SizedBox(height: 10),
          Text(
            unlimited
                ? 'You can keep editing it as long as you like. Once you export, this clip is final and cannot be edited again.'
                : 'The credit is charged once for this clip. You can keep editing it as long as you like. Once you export, this clip is final and cannot be edited again.',
            style: const TextStyle(fontFamily: kSans, fontSize: 13.5, height: 1.55, fontWeight: FontWeight.w400, color: AppColors.inkMuted),
          ),
          // On an unlimited plan there is no before-and-after to show: it read
          // "Unlimited" on both rows, which is noise dressed up as accounting.
          if (!unlimited) ...[
            const SizedBox(height: 18),
            Container(
              decoration: BoxDecoration(
                color: AppColors.brandTint,
                borderRadius: BorderRadius.circular(R.thumb),
              ),
              child: Column(children: [
                _creditRow('Credits left now', leftLabel, AppColors.ink),
                const Divider(height: 1, thickness: 1, color: AppColors.brandBorder, indent: 16, endIndent: 16),
                _creditRow('After opening', afterLabel, AppColors.ink),
              ]),
            ),
          ],
          if (_pacePlayerHint(left) != null) ...[
            const SizedBox(height: 10),
            Text(_pacePlayerHint(left)!, style: const TextStyle(fontFamily: kSans, fontSize: 12, color: AppColors.inkMuted)),
          ],
          const SizedBox(height: 20),
          PrimaryBtn(unlimited ? 'Open editor' : 'Use 1 credit and edit', onTap: () {
            Navigator.of(ctx).pop();
            _openEditor(clip);
          }),
          const SizedBox(height: 4),
          GhostBtn('Not now', onTap: () => Navigator.of(ctx).pop()),
        ],
      );
    });
  }

  /// Same pacing math as the Account plan card — a raw credit count doesn't say
  /// whether it's comfortable or about to run out; days-left-in-period does.
  String? _pacePlayerHint(int? left) {
    if (left == null) return null; // unlimited plan
    final end = _sub?['expires_at']?.toString();
    final endDate = end != null ? DateTime.tryParse(end) : null;
    if (endDate == null) return null;
    final daysLeft = endDate.difference(DateTime.now()).inHours / 24;
    if (daysLeft <= 0) return null;
    if (left <= 0) return 'No credits left. Renews in ${daysLeft.round()} days';
    final perDay = left / daysLeft;
    return perDay >= 1 ? '≈${perDay.round()}/day left to stay on pace' : '${daysLeft.round()}d of edits left at this pace';
  }

  Widget _creditRow(String label, String value, Color valueColor) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(fontFamily: kSans, fontSize: 13.5, fontWeight: FontWeight.w500, color: AppColors.brandInk))),
          Text(value, style: TextStyle(fontFamily: kSans, fontSize: 15, fontWeight: FontWeight.w800, color: valueColor)),
        ]),
      );

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _fill() => const DecoratedBox(decoration: BoxDecoration(color: EdColors.mediaPlaceholder));
}

/// Reports its child's size after each layout that changes it.
class _ReportSize extends SingleChildRenderObjectWidget {
  const _ReportSize({required this.onSize, super.child});
  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReportSize(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderReportSize renderObject) => renderObject.onSize = onSize;
}

class _RenderReportSize extends RenderProxyBox {
  _RenderReportSize(this.onSize);
  ValueChanged<Size> onSize;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (size != _last) {
      _last = size;
      final s = size;
      WidgetsBinding.instance.addPostFrameCallback((_) => onSize(s));
    }
  }
}
