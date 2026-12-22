import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:dio/dio.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback, SystemChrome, SystemUiMode, SystemUiOverlayStyle;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../../core/runtime_config.dart';
import '../../core/theme.dart' show EdColors, buildStageTheme, kStageOverlay, kSans;
import '../../core/ui_kit.dart' show GlassPlayButton;
import '../../models/caption_preset.dart';
import '../../services/caption_preset_service.dart';
import '../../services/support_service.dart';
import '../../models/clip.dart' as models;
import '../../models/editor_state.dart';
import '../../models/video_geometry.dart';
import '../../models/video_look.dart';
import 'filmstrip.dart';
import 'full_seek_bar.dart';
import 'handle_stack.dart';
import 'timeline_panel.dart';
import 'export_progress_screen.dart';
import 'export_player.dart';
import '../../services/brand_kit_service.dart';
import '../../services/billing_service.dart';
import '../../services/catalog_service.dart';
import '../../services/export_service.dart';
import '../../services/font_service.dart';
import '../../services/layout_template_service.dart';
import '../../services/project_store.dart';
import '../../services/sticker_service.dart';
import '../../services/text_render.dart';
import '../../widgets/fun_fx.dart';
import '../../widgets/layer_view.dart';
import '../../widgets/primary_button.dart';

// Editor warm-paper light chrome (v3 spec §12) — the app's warm-paper theme.
const _kBg = EdColors.bg;            // #FCFAF6 canvas backdrop / top bar
const _kPanel = EdColors.surfaceHover; // #F7F5F1 control panels / bottom sheets
const _kChip = EdColors.bgAlt;       // #EFECE5 raised tool tiles / fields
const _kAccent = EdColors.brand;     // subtitle yellow; black on it

/// Pro layers editor: draggable / pinch-scalable / rotatable overlays on a dark
/// canvas, scrubbable timeline with trim, undo/redo, aspect crop, on-device export.
class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, this.clip, this.title, this.resume, this.authorFile, this.authorInitial});
  final models.Clip? clip;
  final String? title;
  final SavedProject? resume; // reopen a saved in-progress project

  /// AUTHOR MODE — a creator laying out the layers that ship WITH a clip, on a
  /// local file they just picked (no catalog clip, no credit, no export). The
  /// screen pops the layer set back as a snapshot map for the upload form to
  /// attach as the clip's `overlays`; the customer then opens those same layers
  /// in this same editor and restyles them.
  final String? authorFile;
  final Map<String, dynamic>? authorInitial; // re-open a previously designed set

  /// Where the popped layer set says whether the mark is still on it — the
  /// author can delete it while laying out. The form removes the key before
  /// anything is sent: it is a path on this device.
  static const authorMarkPathKey = 'authorMarkPath';

  bool get isAuthoring => authorFile != null;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  VideoPlayerController? _vc;
  EditorProject? _project;
  String? _defaultFont;
  bool _busy = false;

  /// Playback position in seconds. Separate from the controller so the timeline
  /// repaints on this alone — rebuilding the whole editor sixty times a second
  /// is what makes a scrub feel heavy.
  final ValueNotifier<double> _posSec = ValueNotifier<double>(0);
  /// Whether the video is playing, for the timeline, which runs under its
  /// fixed playhead while it is.
  final ValueNotifier<bool> _playing = ValueNotifier<bool>(false);
  /// Full-screen preview: the canvas alone, black around it, with its own
  /// play and exit controls. Client (2026-12-16) asked for this in place of
  /// the play button beside the clock.
  bool _fullPreview = false;

  /// Real frames for the base track. Empty until extraction finishes, which it
  /// does in the background.
  Filmstrip _strip = Filmstrip.empty;

  /// Whether this account has an active plan. Every paid plan sells "No
  /// watermark", so it decides the watermark default on a NEW project.
  bool _hasPlan = false;

  Future<void> _refreshPlan() async {
    try {
      final sub = await context.read<BillingService>().subscription();
      if (mounted) setState(() => _hasPlan = sub != null && sub['status'] == 'active');
    } catch (_) {/* default stays on, which is the safe way round */}
  }
  double? _dlProgress; // 0..1 while the small preview is fetched (null = not fetching)

  void _onDownload(int received, int total) {
    if (!mounted) return;
    final frac = total > 0 ? (received / total).clamp(0.0, 1.0) : null;
    // throttle rebuilds to whole-percent steps
    final prev = _dlProgress == null ? -1 : (_dlProgress! * 100).floor();
    final next = frac == null ? -1 : (frac * 100).floor();
    if (next != prev) setState(() => _dlProgress = frac);
  }
  String? _error;

  Object? _selectedLayer; // SubtitleSegment | StickerOverlay | 'logo' | null
  Object? get _selected => _selectedLayer;

  /// Clearing the selection ends an edit, and an ended edit folds the timeline
  /// back to one entry per kind. The group was opened to reach a layer, not to
  /// leave the timeline tall afterwards — going through a setter means every
  /// path that finishes an edit gets this without having to remember to.
  set _selected(Object? v) {
    _selectedLayer = v;
    if (v == null) {
      // Deselecting used to collapse every group, which hid the user's layers
      // the moment they finished with one. Lanes stay open; collapsing is the
      // chevron's job now.
    } else {
      // Opening the layer's own kind is the other half of this: selecting a
      // caption from the canvas used to leave the timeline showing a collapsed
      // "Text", so its trim grips — the only way to change how long it shows —
      // were a tap further away than they had been before grouping.
      _closedTimelineKinds.remove(_layerKind(v));
    }
  }
  bool _trimMode = false;
  /// Which main tool's options are open under the tool row (null = none):
  /// 'edit', 'text', 'filter', 'aspect' or 'bg' (client design, 2026-12-22).
  String? _menu;

  /// A selected caption shows its actions first; Style or Transform opens
  /// the full panel in their place.
  bool _textPanelOpen = false;
  int _textTab = 0; // client §3 text panel sub-tab: 0 Font · 1 Styling · 2 Advance

  // Stable id for this project's on-disk save (reused when resuming so re-saving
  // updates the same file rather than piling up duplicates).
  String? _projectId;
  // Autosave (§4.0 feedback 8): every edit is written automatically — there is no
  // save button and no discard prompt; leaving never loses work.
  Timer? _autosaveTimer;
  DateTime? _lastSaved;
  bool _saving = false;

  // inline text editing (CapCut-style — video stays visible, live updates)
  bool _typing = false;
  final _textCtl = TextEditingController();
  final _textFocus = FocusNode();

  final _undo = <Map<String, dynamic>>[];
  final _redo = <Map<String, dynamic>>[];

  final _canvasKey = GlobalKey();
  bool _snapX = false, _snapY = false;
  String? _hint; // live scale%/angle° readout during manipulation

  String _deg(double rad) => (rad * 180 / math.pi).round().toString();
  bool _wasAngleSnapped = false, _wasXSnapped = false, _wasYSnapped = false;
  double _snapAngle(double rad) {
    const step = 45 * 3.1415926535 / 180; // CapCut snaps at 45° increments
    final n = (rad / step).round();
    final snapped = (rad - n * step).abs() < 0.06;
    if (snapped && !_wasAngleSnapped) HapticFeedback.selectionClick();
    _wasAngleSnapped = snapped;
    return snapped ? n * step : rad;
  }
  void _snapHaptic(bool x, bool y) {
    if (x && !_wasXSnapped) HapticFeedback.selectionClick();
    if (y && !_wasYSnapped) HapticFeedback.selectionClick();
    _wasXSnapped = x; _wasYSnapped = y;
  }

  // gesture start state
  double _gDx = 0, _gDy = 0, _gScale = 1, _gRot = 0, _gDist = 1, _gAngle = 0;
  // One-shot guard so a whole drag/pinch pushes exactly ONE undo snapshot.
  // MUST be a State field (not a per-build local) — every onScaleUpdate calls
  // setState → rebuild → a fresh local would reset to false every frame and
  // flood the undo stack (one snapshot per frame). Reset in every gesture start.
  bool _gestureSnapped = false;
  double _gBoxH = 0.2;

  Offset? _toCanvas(Offset global) {
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.globalToLocal(global);
  }

  double _snap(double v, double target, [double tol = 0.02]) => (v - target).abs() < tol ? target : v;

  /// How far the video may pan (fraction of frame) at a given scale. When zoomed
  /// in (>1) it's the croppable margin; when scaled DOWN (<1) it's the empty gap
  /// the video can travel within the frame before hitting an edge.
  /// How the video sits in the frame, resolved by the same code the exporter
  /// uses. The canvas below renders from this, so what the user drags here is
  /// literally what the filtergraph will be told to do.
  VideoGeometry _geo() => VideoGeometry.resolve(
        aspectRatio: _project!.aspect.ratio,
        scale: _project!.videoScale,
        dx: _project!.videoDx,
        dy: _project!.videoDy,
        fitContain: _project!.videoFitContain,
        bgColor: _project!.videoBgColor,
        sourceAspect: _sourceAspect,
      );

  /// The clip's own width over height, once it has loaded.
  double? get _sourceAspect {
    final v = _vc?.value;
    return (v == null || v.aspectRatio <= 0) ? null : v.aspectRatio;
  }

  /// Timeline kinds the user has collapsed. Open is the default: every layer
  /// gets its own lane, as a timeline is supposed to look, and a kind becomes a
  /// single entry only when its chevron is tapped — which is what you want on a
  /// clip carrying a dozen captions.
  final Set<String> _closedTimelineKinds = <String>{};

  /// How far the video may move each way at zoom [s]: into a Fit's bands as
  /// well as across what a zoom crops or a shrink leaves.
  ({double x, double y}) _videoPanLimits(double s) => VideoGeometry.panLimits(
      scale: s, aspect: _project!.aspect.ratio, fit: _project!.videoFitContain, sourceAspect: _sourceAspect);

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    // before the project is built: it decides the watermark default. Bounded,
    // so a slow network delays the editor by at most a moment rather than
    // holding it shut; on a timeout the mark stays on, which is the safe way.
    await _refreshPlan().timeout(const Duration(seconds: 3), onTimeout: () {});
    try {
      final fs = context.read<FontService>();
      _defaultFont = await fs.ensureDefaultFont();
      fs.loadBuiltins(); // load the full bundled family for the font picker (bg)
    } catch (_) {
      _defaultFont = '';
    }
    // AUTHOR MODE: the creator's own local file, laid out for the customers who
    // will edit these layers later. No credit, no draft store, no export.
    if (widget.isAuthoring) {
      try {
        await _load(widget.authorFile!);
        if (widget.authorInitial != null) await _applyCreatorOverlays(widget.authorInitial!);
        _error = null;
      } catch (_) {
        _error = 'Could not open this video.';
      }
      if (mounted) setState(() {});
      return;
    }
    // RESUME a saved in-progress project: reopen its base clip + restore all edits.
    if (widget.resume != null) {
      _projectId = widget.resume!.id;
      final saved = widget.resume!;
      try {
        final restored = saved.toProject();
        // Re-fetch the base clip file if the cached path is gone (app reinstall / cache clear).
        var basePath = restored.baseClipPath;
        if (!File(basePath).existsSync() && saved.clipId != null) {
          basePath = await context.read<CatalogService>().previewFile(saved.clipId!, onProgress: _onDownload);
          _dlProgress = null;
        }
        await _load(basePath);
        // Overlay the restored edits on top of the freshly-loaded project.
        if (_project != null) {
          restored.baseClipPath = _project!.baseClipPath;
          restored.defaultFontPath = _project!.defaultFontPath;
          restored.duration = _project!.duration;
          if (restored.authoredShort <= 0) restored.authoredShort = _project!.authoredShort;
          _toFrameUnits(restored);
          // it is already on disk: say when, instead of a "Saving…" that never ends
          setState(() { _project = restored; _lastSaved = saved.updatedAt; });
        }
        _error = null;
      } catch (_) {
        _error = 'Could not reopen this project.';
      }
      if (mounted) setState(() {});
      return;
    }
    if (widget.clip != null) {
      final cs = context.read<CatalogService>();
      final store = context.read<ProjectStore>();
      final clipId = widget.clip!.id;
      // ONE saved draft per clip (no duplicates): a stable id, resume any existing
      // draft, and collapse older duplicate drafts for the same clip.
      final stableId = 'clip_$clipId';
      List<SavedProject> existing = const [];
      try { existing = (await store.list()).where((p) => p.clipId == clipId).toList(); } catch (_) {}
      cs.purgeRenderCache(); // never leave an original-quality file behind
      // attempt 0 uses any cache; attempt 1 forces a fresh re-download (recovers
      // from a corrupt/partial cache or a transient failure).
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          // Content safety: the credit is charged here, but the editor works on the
          // small 720p preview. The full-res original is fetched ONLY for the
          // render (inside _export) and deleted the moment it finishes.
          await cs.chargeEdit(clipId);
          final path = await cs.previewFile(clipId, fresh: attempt > 0, onProgress: _onDownload);
          _dlProgress = null;
          await _load(path);
          if (existing.isNotEmpty) {
            // Continue the existing draft (it already holds any creator overlays
            // the customer was editing, plus their changes).
            final restored = existing.first.toProject(); // list is newest-first
            restored.baseClipPath = _project!.baseClipPath;
            restored.defaultFontPath = _project!.defaultFontPath;
            restored.duration = _project!.duration;
            if (restored.authoredShort <= 0) restored.authoredShort = _project!.authoredShort;
            _toFrameUnits(restored);
            setState(() => _project = restored);
          } else {
            if (widget.clip!.overlays != null) {
              // First time editing this clip: load the creator's overlays over the
              // raw video — rendered, not burned (the customer edits; export burns).
              await _applyCreatorOverlays(widget.clip!.overlays!);
            }
          }
          _projectId = stableId; // all saves target the one stable file for this clip
          // persist under the stable id before pruning
          if (await _saveProject()) _lastSaved = DateTime.now();
          // collapse older duplicate drafts for this clip
          for (final p in existing) {
            if (p.id != stableId) { try { await store.delete(p.id); } catch (_) {} }
          }
          _error = null;
          break;
        } on DioException catch (e) {
          // 402 = the gate said no (no credits left / subscribe) — a retry can't fix it
          final d = e.response?.data;
          final detail = d is Map ? d['detail'] : null;
          if (e.response?.statusCode == 402) {
            _error = detail is Map && detail['message'] != null
                ? detail['message'].toString()
                : 'Subscribe to edit this clip.';
            break;
          }
          _error = _loadFailure(e);
        } catch (e) {
          _error = _loadFailure(e);
        }
      }
    }
    if (mounted) setState(() {});
  }

  /// Persist the current project to the on-device store so it appears in the
  /// Editor tab and can be resumed. Returns true on success.
  Future<bool> _saveProject() async {
    final p = _project;
    // Author mode designs layers for a clip that doesn't exist yet — there is no
    // customer draft to store.
    if (p == null || widget.isAuthoring) return false;
    try {
      // one stable file per clip → editing the same clip never duplicates.
      _projectId ??= widget.clip != null ? 'clip_${widget.clip!.id}' : 'proj_${DateTime.now().microsecondsSinceEpoch}';
      final name = (widget.title ?? widget.clip?.title ?? widget.resume?.name ?? 'My project').trim();
      await context.read<ProjectStore>().save(SavedProject(
            id: _projectId!,
            name: name.isEmpty ? 'My project' : name,
            clipId: widget.clip?.id ?? widget.resume?.clipId,
            thumb: widget.clip?.thumb ?? widget.resume?.thumb,
            updatedAt: DateTime.now(),
            data: p.toProjectJson(),
          ));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _retry() async {
    setState(() => _error = null);
    await _init();
  }

  Future<void> _pickClip() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.video);
    if (res != null && res.files.single.path != null) await _load(res.files.single.path!);
  }

  /// Why a clip would not load, in the user's terms.
  ///
  /// A 401 means the session ended — removing a device revokes it — and no
  /// amount of checking the connection will help. Everything else really is
  /// worth a retry.
  static String _loadFailure(Object e) =>
      (e is DioException && e.response?.statusCode == 401)
          ? 'You have been signed out. Sign in again to keep editing.'
          : 'Could not load the clip. Check your connection and retry.';

  Future<void> _load(String path) async {
    _vc?.removeListener(_playbackTick);
    await _vc?.dispose();
    final c = VideoPlayerController.file(File(path));
    await c.initialize();
    await c.setLooping(false); // stop at the end like a real editor (not an endless loop)
    if (!mounted) {
      await c.dispose(); // backed out during init — don't leak the decoder
      return;
    }
    c.addListener(_playbackTick);
    // the strip arrives whenever it arrives; the timeline draws plain until then
    final clipDur = c.value.duration.inMilliseconds / 1000.0;
    Filmstrip.forClip(path, clipDur).then((f) {
      if (mounted) setState(() => _strip = f);
    });
    setState(() {
      _vc = c;
      final dur = c.value.duration.inMilliseconds / 1000.0;
      final sz = c.value.size;
      _project = EditorProject(
        baseClipPath: path,
        defaultFontPath: _defaultFont ?? '',
        duration: dur,
        // the frame the user lays text out on — export scales px values to the original
        authoredShort: sz.width > 0 && sz.height > 0 ? (sz.width < sz.height ? sz.width : sz.height) : 0.0,
        // Every paid plan sells "No watermark". Leaving it on by default made a
        // subscriber turn off the thing they had already paid to remove.
        watermarkOn: !_hasPlan,
      );
      _error = null;
      _undo.clear();
      _redo.clear();
    });
  }

  /// Apply creator-authored overlays (snapshot-format JSON) onto the freshly
  /// loaded blank project. Subtitles/stickers are pure data; a `logoUrl` is
  /// downloaded to a local file first so the logo can render.
  Future<void> _applyCreatorOverlays(Map<String, dynamic> overlays) async {
    final p = _project;
    if (p == null) return;
    final data = Map<String, dynamic>.from(overlays);
    final logoUrl = (data['logoUrl'] ?? data['logo_url']) as String?;
    if (logoUrl != null && logoUrl.isNotEmpty && (data['logoPath'] == null)) {
      try {
        final dir = await getTemporaryDirectory();
        final file = '${dir.path}/creatorlogo_${logoUrl.hashCode}.png';
        if (!File(file).existsSync()) {
          await Dio().download(RuntimeConfig.absolute(logoUrl), file);
        }
        data['logoPath'] = file;
      } catch (_) {/* logo download failed — keep other overlays */}
    }
    // restore() non-null-asserts a few keys; supply safe defaults for any the
    // creator payload omits (mirrors EditorProject.fromProjectJson).
    final merged = <String, dynamic>{
      'trimStart': 0.0, 'logoDx': 0.85, 'logoDy': 0.10, 'logoScale': 1.0,
      'logoRotation': 0.0, 'aspect': 0, 'subs': <dynamic>[],
      ...data,
      // The ClipCart mark follows the plan of whoever is editing, not the
      // author's: clips laid out in the app carried the creator's setting,
      // which put the mark back on for every subscriber who opened one.
      'watermarkOn': p.watermarkOn,
    };
    try {
      p.restore(merged);
      // Clips laid out before frame units carry pixels of the file the
      // creator worked on; read them over into frame units, which look the
      // same on this preview and every other size.
      final authored = (data['authoredShort'] as num?)?.toDouble() ?? 0;
      _toFrameUnits(p, setOnShort: authored > 0 ? authored : null);
      if (mounted) setState(() { _undo.clear(); _redo.clear(); });
    } catch (_) {/* malformed overlays — leave the canvas blank */}
  }

  /// Bring a project's text sizes over to frame units against the video
  /// loaded now. Nothing to do for anything saved since.
  void _toFrameUnits(EditorProject p, {double? setOnShort}) {
    final sz = _vc?.value.size ?? Size.zero;
    if (sz.width <= 0 || sz.height <= 0) return;
    p.ensureFrameUnits(sz.width, sz.height, setOnShort: setOnShort);
  }

  bool _endHandled = false;

  /// The frame shown over the player while a scrub is in flight.
  ///
  /// Throttling the seeks was not enough: an exact seek has to decode from the
  /// preceding keyframe, and on a 1080p original that is far slower than a
  /// finger moves, so the picture only caught up once the drag stopped. The
  /// strip already holds a frame every fraction of a second, and it is the
  /// same footage - so the preview shows that while the finger is down and
  /// hands back to the decoder once it has arrived at the same place.
  final ValueNotifier<File?> _scrubFrame = ValueNotifier<File?>(null);
  Timer? _scrubSettle;

  /// Full screen: a double tap on either half skips 5 s that way; this shows
  /// which way for a moment (-1, +1, 0 = nothing).
  final ValueNotifier<int> _skipFlash = ValueNotifier<int>(0);
  Timer? _skipTimer;
  double _doubleTapX = 0;
  bool _seekResume = false;
  DateTime? _lastSeekAt;
  DateTime? _seekHoldUntil;
  Timer? _seekTail;
  double? _pendingSeek;
  // Trim window in ms. When no trim is set, outEnd == full duration and trimStart
  // == 0, so all of this collapses to normal full-clip behavior.
  int get _startMs => ((_project?.trimStart ?? 0) * 1000).round();
  int get _endMs => ((_project?.outEnd ?? _duration) * 1000).round();

  /// Playback respects the trim window: stop + rewind to trimStart at outEnd so the
  /// preview matches the exported cut (which is -ss trimStart -t outDuration).
  DateTime? _lastPlayingAt;

  void _playbackTick() {
    final vc = _vc;
    final v = vc?.value;
    if (vc == null || v == null || !v.isInitialized) return;
    final pos = v.position.inMilliseconds;
    _playing.value = v.isPlaying;
    final now = DateTime.now();
    if (v.isPlaying) _lastPlayingAt = now;
    // While a scrub is in flight the finger is the truth, not the decoder.
    if (v.isPlaying ||
        _seekHoldUntil == null ||
        DateTime.now().isAfter(_seekHoldUntil!)) {
      _posSec.value = pos / 1000.0;
    }
    final atEnd = pos >= _endMs - 60;
    if (atEnd) {
      // Stop at the trim end (video may still have footage past outEnd) and rewind.
      if (v.isPlaying) {
        vc.pause();
        vc.seekTo(Duration(milliseconds: _startMs));
        _endHandled = true;
      } else if (!_endHandled) {
        _endHandled = true;
        // Only when playback ran out. A finger that takes the timeline to the
        // end is looking at the end; rewinding showed it 0:00 instead.
        final ranOut = _lastPlayingAt != null &&
            now.difference(_lastPlayingAt!).inMilliseconds < 600 &&
            (_seekHoldUntil == null || now.isAfter(_seekHoldUntil!));
        if (ranOut) vc.seekTo(Duration(milliseconds: _startMs));
      }
    } else if (pos < _startMs - 60) {
      // Scrubbed/seeked before the window start → clamp forward.
      vc.seekTo(Duration(milliseconds: _startMs));
    } else {
      _endHandled = false;
    }
  }

  @override
  void dispose() {
    if (_fullPreview) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _autosaveTimer?.cancel();
    _seekTail?.cancel();
    _scrubSettle?.cancel();
    _skipTimer?.cancel();
    _skipFlash.dispose();
    _vc?.removeListener(_playbackTick);
    _vc?.dispose();
    _textCtl.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  double get _duration => (_vc?.value.duration.inMilliseconds ?? 0) / 1000.0;
  double get _t => (_vc?.value.position.inMilliseconds ?? 0) / 1000.0;

  /// Has the user made ANY edit worth warning about before discarding (back)?
  bool get _hasEdits {
    final p = _project;
    if (p == null) return false;
    return p.subtitles.isNotEmpty ||
        p.stickers.isNotEmpty ||
        p.logoPath != null ||
        p.trimStart > 0.01 ||
        (p.trimEnd != null && p.trimEnd! < p.duration - 0.01) ||
        !p.aspect.isOriginal ||
        _undo.isNotEmpty;
  }

  /// Autosave means back never loses work (§4.0 feedback 8) — no dialog. Flush a
  /// final save on the way out and pop. Always safe to leave.
  Future<bool> _confirmDiscard() async {
    _autosaveTimer?.cancel();
    if (_hasEdits && !_busy) await _saveProject();
    return true;
  }

  /// Back, from the arrow or the system. Laying out a clip keeps no draft, so
  /// there leaving hands the layers back exactly as Save layers does.
  Future<void> _leave() async {
    if (widget.isAuthoring && _project != null && _hasEdits) {
      _saveAuthorLayers();
      return;
    }
    if (await _confirmDiscard() && mounted) Navigator.of(context).pop();
  }

  /// Debounced autosave — every meaningful edit reschedules a quiet write to the
  /// draft store ~1.2s later. No spinner, no button.
  void _scheduleAutosave() {
    _autosaveTimer?.cancel();
    if (widget.isAuthoring) return;
    _autosaveTimer = Timer(const Duration(milliseconds: 1200), () async {
      if (!mounted || _project == null || _busy) return;
      final ok = await _saveProject();
      if (ok && mounted) setState(() => _lastSaved = DateTime.now());
    });
  }

  /// Human "Saved just now / Xm ago" label for the top bar.
  String get _savedLabel {
    // Laying out a clip's layers keeps no draft — Save layers is the save.
    if (widget.isAuthoring) return '';
    final t = _lastSaved;
    if (_saving) return 'Saving…';
    if (t == null) return _hasEdits ? 'Saving…' : '';
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 5) return 'Saved just now';
    if (d.inMinutes < 1) return 'Saved ${d.inSeconds}s ago';
    if (d.inMinutes < 60) return 'Saved ${d.inMinutes}m ago';
    return 'Saved';
  }

  /// Play/pause. Restarts from trimStart when parked at/outside the trim window.
  void _togglePlay() {
    final vc = _vc;
    if (vc == null) return;
    final v = vc.value;
    if (v.isPlaying) {
      vc.pause();
    } else {
      final pos = v.position.inMilliseconds;
      if (pos >= _endMs - 80 || pos < _startMs) {
        vc.seekTo(Duration(milliseconds: _startMs));
      }
      vc.play();
    }
    setState(() {});
  }

  // ---------- undo / redo ----------
  void _snapshot() {
    _undo.add(_project!.snapshot());
    if (_undo.length > 40) _undo.removeAt(0);
    _redo.clear();
    _scheduleAutosave(); // every meaningful edit triggers a quiet autosave
  }

  void _undoAction() {
    if (_undo.isEmpty) return;
    _redo.add(_project!.snapshot());
    setState(() {
      _project!.restore(_undo.removeLast());
      _deselect();
    });
  }

  void _redoAction() {
    if (_redo.isEmpty) return;
    _undo.add(_project!.snapshot());
    setState(() {
      _project!.restore(_redo.removeLast());
      _deselect();
    });
  }

  // ---------- subtitle ops (inline, CapCut-style — video stays visible) ----------
  /// Just under the lowest text layer (or on top when there is no text).
  double _belowTextZ() {
    // under every text layer, over the pictures and blur boxes already there
    double? hi = _project!.logoPath != null ? _project!.logoZ : null;
    for (final s in _project!.subtitles) {
      if (hi == null || s.z < hi) hi = s.z;
    }
    double? lo;
    for (final s in _project!.stickers) {
      if (s.underText && (lo == null || s.z > lo)) lo = s.z;
    }
    if (hi == null) return lo == null ? _topZ() : lo + 1;
    if (lo == null || lo >= hi) return hi - 1;
    return (lo + hi) / 2;
  }

  /// Where a new or copied sticker goes: a blur box or a picture under the
  /// text, an emoji on top.
  double _zFor(StickerOverlay s) => s.underText ? _belowTextZ() : _topZ();

  double _topZ() {
    var m = _project!.logoPath != null ? _project!.logoZ : 0.0;
    for (final s in _project!.subtitles) {
      if (s.z > m) m = s.z;
    }
    for (final s in _project!.stickers) {
      if (s.z > m) m = s.z;
    }
    return m + 1;
  }

  /// The line a new caption starts on — whatever the author last put one on.
  int _nextLine = 0;

  /// The other captions that are being styled along with the selected one.
  ///
  /// Giving eight captions the same font, colour and place meant opening each
  /// one and repeating the same eight changes — and getting one of them
  /// slightly wrong is exactly how a set of captions stops looking like a set.
  final Set<SubtitleSegment> _multi = {};

  /// While on, tapping a caption adds it to [_multi] instead of replacing the
  /// selection. A mode rather than a modifier: there is no shift key here, and
  /// a plain tap has to keep meaning "edit that one instead".
  bool _multiPick = false;

  /// Drop the selection, companions and all. A multiple selection left behind
  /// would silently restyle captions the author is no longer looking at.
  void _deselect() {
    _selected = null;
    _textPanelOpen = false;
    _multi.clear();
    _multiPick = false;
  }

  /// The selected caption's look as its companions last matched it.
  Map<String, dynamic>? _leadLook;
  Object? _leadLookOf;

  /// Carry whatever just changed on the selected caption over to the rest of
  /// the selection.
  ///
  /// Only what changed, and from every control: the size slider, the font,
  /// the colours, a drag, the line. Copying the whole look on the few paths
  /// that remembered to ask left the size slider moving one caption - the
  /// one selected first, which for a whole file sits at the end of the clip,
  /// so "style these 29 together" looked as if it did nothing (client,
  /// 2026-12-12). Called after every setState, so no control can forget.
  /// Text is sized by its size, 1 to [_kMaxText], whatever size the layer
  /// started at. The slider used to run the scale from 0.4x, so its lowest
  /// size depended on the layer: 18 on one, 26 on the next (client,
  /// 2026-12-16).
  static const double _kMaxText = 400;
  double _clampTextScale(SubtitleSegment s, double v) {
    final f = math.max(1.0, s.fontSize);
    return v.clamp(1 / f, math.max(1.0, _kMaxText / f)).toDouble();
  }

  void _setTextSize(SubtitleSegment s, double size) =>
      s.scale = _clampTextScale(s, size.roundToDouble() / math.max(1.0, s.fontSize));

  /// One press of A- or A+: a size at a time when small, about a twelfth
  /// when large.
  void _stepTextSize(SubtitleSegment s, int way) {
    final z = s.effectiveSize;
    _setTextSize(s, z + way * math.max(1.0, (z * 0.08).roundToDouble()));
  }

  void _mirrorToMulti() {
    final lead = _selected;
    if (_multi.isEmpty || lead is! SubtitleSegment) {
      _leadLook = null;
      _leadLookOf = null;
      return;
    }
    final now = lead.toJson();
    final before = _leadLook;
    _leadLook = now;
    if (before == null || !identical(_leadLookOf, lead)) {
      _leadLookOf = lead;
      return;
    }
    final changed = <String, dynamic>{
      for (final k in SubtitleSegment.styleKeys)
        if (now[k] != before[k]) k: now[k],
    };
    if (changed.isEmpty) return;
    // a size is the two together: sent alone, the scale would leave captions
    // that started at different sizes at different sizes
    if (changed.containsKey('sc') || changed.containsKey('fs')) {
      changed['sc'] = now['sc'];
      changed['fs'] = now['fs'];
    }
    for (final o in _multi) {
      if (!identical(o, lead)) o.adoptStyle(changed);
    }
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(() {
      fn();
      _mirrorToMulti();
    });
  }

  void _addSubtitle() {
    _snapshot();
    // Guarantee a usable, non-degenerate window even when parked at/near the end
    // (the common "punchline" case). Back-shift start so [start,end] is >= 0.5s;
    // otherwise a zero-length caption silently never renders in preview or export.
    final dz = _duration;
    final s0 = dz <= 0 ? _t : _t.clamp(0.0, (dz - 0.5).clamp(0.0, dz));
    final e0 = (dz <= 0 || dz - s0 < 0.5) ? s0 + 3 : (s0 + 3).clamp(s0 + 0.5, dz);
    // Adding three replies in a row should not mean setting the line three
    // times: the last line chosen is the one the next caption starts on.
    final seg = SubtitleSegment(
        text: '', start: s0, end: e0, z: _topZ(), line: _nextLine);
    setState(() {
      _project!.subtitles.add(seg);
      _project!.subtitles.sort((a, b) => a.start.compareTo(b.start));
      _selected = seg;
    });
    _startTyping(seg);
  }

  /// Client-required overlay presets. All reuse SubtitleSegment (styled text that
  /// exports through the same PNG-overlay path) so they're fully editable after.
  /// Logo = the page's name as a text mark (top corner, whole clip). Meme pages
  /// stamp their handle/name, not an image — so the page's mark is text.
  ///
  /// Logo and Handle were two tools that did the same thing in two places,
  /// and a page has one name, so there is one now. Finds this project's
  /// handle if it has one, else creates it — at most one per project. Shared
  /// by the Handle tool (blank placeholder, opens for typing) and Brand Kit's
  /// "Apply brand" (supplies the saved handle/colour/font and updates it
  /// silently instead of stacking a second mark).
  SubtitleSegment _handleTextLayer({String? text, int? color, String? fontFamily, String? fontFilePath}) {
    final existing = _project!.subtitles.where((s) => s.kind == 'handle').toList();
    if (existing.isNotEmpty) {
      final s = existing.first;
      if (text != null) s.text = text;
      if (color != null) s.color = color;
      if (fontFamily != null) { s.fontFamily = fontFamily; s.fontFilePath = fontFilePath; }
      return s;
    }
    // The page's name as its logo, high in the corner where meme pages put
    // theirs: small, no box, a shadow to keep it legible on any footage.
    final seg = SubtitleSegment(
      text: text ?? '@yourpage', start: 0, end: _duration <= 0 ? 3 : _duration,
      fontSize: 44, dx: 0.82, dy: 0.20, bold: true, shadow: true, shadowOpacity: 0.8,
      color: color ?? 0xFFFFFFFF, fontFamily: fontFamily, fontFilePath: fontFilePath, z: _topZ(),
      kind: 'handle',
    );
    _project!.subtitles.add(seg);
    return seg;
  }

  void _addUsername() {
    _snapshot();
    final seg = _handleTextLayer();
    setState(() => _selected = seg);
    _startTyping(seg);
  }

  void _addCta() {
    _snapshot();
    final dz = _duration;
    // last ~2.5s call-to-action pill
    final s0 = dz <= 0 ? 0.0 : (dz - 2.5).clamp(0.0, dz);
    final seg = SubtitleSegment(
      text: 'Follow for more', start: s0, end: dz <= 0 ? 3 : dz,
      fontSize: 60, dx: 0.5, dy: 0.5, bold: true,
      bgEnabled: true, bgColor: 0xFF0E9E6E, color: 0xFFFFFFFF,
      anim: OverlayAnim.popIn, z: _topZ(), kind: 'cta',
    );
    setState(() { _project!.subtitles.add(seg); _selected = seg; });
    _startTyping(seg);
  }

  void _addEndingScreen() {
    _snapshot();
    final dz = _duration <= 0 ? 3.0 : _duration;
    final s0 = (dz - 2.5).clamp(0.0, dz);
    // Full-width dark outro card with big centered text over the last ~2.5s.
    final card = SubtitleSegment(
      text: 'Thanks for watching', start: s0, end: dz,
      fontSize: 78, dx: 0.5, dy: 0.5, bold: true,
      bgEnabled: true, bgColor: 0xE60B0A0C, color: 0xFFFFFFFF,
      anim: OverlayAnim.fade, fadeIn: 0.3, z: _topZ(), kind: 'outro',
    );
    setState(() { _project!.subtitles.add(card); _selected = card; });
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Outro card added to the last 2.5s — tap to edit')));
    _startTyping(card);
  }

  /// The page's own mark: a handle layer with something written on it.
  SubtitleSegment? get _handleLayer {
    for (final s in _project!.subtitles) {
      if (s.kind == 'handle' && !s.hidden && s.text.trim().isNotEmpty) return s;
    }
    return null;
  }

  void _toggleWatermark() {
    // Removing the mark is what a plan buys. Offering the switch to everyone
    // and then quietly putting the mark back at export would be worse than
    // not offering it.
    if (!_hasPlan && _project!.watermarkOn) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('The ClipCart mark stays on free exports.'),
        behavior: SnackBarBehavior.floating,
      ));
      return;
    }
    _mutate(() => _project!.watermarkOn = !_project!.watermarkOn);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_project!.watermarkOn ? 'Watermark on' : 'Watermark removed'),
      ));
    }
  }

  void _editSelectedSubtitle() {
    if (_selected is SubtitleSegment) _startTyping(_selected as SubtitleSegment);
  }

  void _startTyping(SubtitleSegment s) {
    _vc?.pause();
    _textCtl.text = s.text;
    _textCtl.selection = TextSelection.collapsed(offset: s.text.length);
    setState(() {
      _selected = s;
      _typing = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _textFocus.requestFocus());
  }

  void _doneTyping() {
    _textFocus.unfocus();
    setState(() {
      _typing = false;
      if (_selected is SubtitleSegment && (_selected as SubtitleSegment).text.trim().isEmpty) {
        _project!.subtitles.remove(_selected);
        _deselect();
      }
    });
    // Typing changes the text without a snapshot, so nothing else would save
    // the new wording until the editor is closed.
    _scheduleAutosave();
  }

  /// CapCut-style font picker: live "Aa" chips (bundled + uploaded) + import.
  Future<void> _openFontPicker() async {
    if (_selected is! SubtitleSegment) return;
    final s = _selected as SubtitleSegment;
    final fs = context.read<FontService>();
    await fs.loadBuiltins();
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.6),
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 16 + MediaQuery.of(context).viewPadding.bottom),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Center(child: _Grabber()),
                Row(children: [
                  const Text('Font', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('Done', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600)),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final f = await fs.uploadFont();
                      if (f != null) { _mutate(() { s.fontFamily = f.family; s.fontFilePath = f.path; }); setSheet(() {}); }
                    },
                    icon: const Icon(Icons.add, size: 18, color: _kAccent),
                    label: const Text('Import', style: TextStyle(color: _kAccent, fontWeight: FontWeight.w600)),
                  ),
                ]),
                const SizedBox(height: 10),
                Flexible(
                  child: GridView.count(
                    shrinkWrap: true,
                    crossAxisCount: 4,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.92,
                    children: [
                      // Default (system) option
                      _fontChip('Default', null, null, s, setSheet, context),
                      for (final f in fs.all) _fontChip(f.name, f.family, f.path, s, setSheet, context),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fontChip(String label, String? family, String? path, SubtitleSegment s,
      void Function(void Function()) setSheet, BuildContext sheetCtx) {
    final selected = s.fontFamily == family;
    return GestureDetector(
      // Picking is the whole point of being here, and the sheet covers the
      // canvas - leaving it up hid the very change it had just made, which
      // read as the font not applying at all.
      onTap: () {
        _mutate(() { s.fontFamily = family; s.fontFilePath = path; });
        setSheet(() {});
        Navigator.of(sheetCtx).maybePop();
      },
      child: Container(
        decoration: BoxDecoration(
          color: _kChip,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? _kAccent : EdColors.line, width: selected ? 2 : 1),
        ),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text('Aa', style: TextStyle(fontFamily: family, color: EdColors.ink, fontSize: 26, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: TextStyle(color: selected ? _kAccent : EdColors.inkMuted, fontSize: 10, fontWeight: FontWeight.w500)),
          ),
        ]),
      ),
    );
  }

  /// Advanced font/timing sheet (opened from the Font tool), not the primary flow.
  /// Adjust sheet — fine typography controls: bold / italic / shadow toggles +
  /// letter-spacing and line-height sliders (live, applied to the selected text).
  Future<void> _openStyleSheet() async {
    if (_selected is! SubtitleSegment) return;
    final s = _selected as SubtitleSegment;
    // Snapshot lazily on the FIRST edit only — opening + closing without touching
    // anything must not pollute the undo stack.
    var snapped = false;
    void snap() { if (!snapped) { _snapshot(); snapped = true; } }
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + MediaQuery.of(context).viewPadding.bottom),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Center(child: _Grabber()),
                const Text('Adjust', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
                const SizedBox(height: 14),
                Wrap(spacing: 10, runSpacing: 10, children: [
                  _adjToggle('B', s.bold, () { snap(); setSheet(() { s.bold = !s.bold; setState(() {}); }); }, bold: true),
                  _adjToggle('I', s.italic, () { snap(); setSheet(() { s.italic = !s.italic; setState(() {}); }); }, italic: true),
                  _adjIconToggle(Icons.format_color_fill, 'Shadow', s.shadow, () { snap(); setSheet(() { s.shadow = !s.shadow; setState(() {}); }); }),
                  _adjIconToggle(Icons.title, 'BG', s.bgEnabled, () { snap(); setSheet(() { s.bgEnabled = !s.bgEnabled; setState(() {}); }); }),
                  _adjIconToggle(_alignIcon(s.align), 'Align', false, () { snap(); setSheet(() { s.align = TextAlignH.values[(s.align.index + 1) % 3]; setState(() {}); }); }),
                ]),
                const SizedBox(height: 16),
                // Text SIZE slider (client-requested: length/size adjust). Drives the
                // same scale as pinch; range matches the pinch clamp (0.4–4.0).
                _fadeRowGeneric('Size', s.scale, 0.01, 4.0, (v) { snap(); setSheet(() { s.scale = v; setState(() {}); }); }, suffix: 'x'),
                _fadeRowGeneric('Opacity', s.opacity, 0.1, 1.0, (v) { snap(); setSheet(() { s.opacity = v; setState(() {}); }); }, suffix: ''),
                _fadeRowGeneric('Outline', s.strokeWidth, 0, 12, (v) { snap(); setSheet(() { s.strokeWidth = v; setState(() {}); }); }, suffix: 'px'),
                _fadeRowGeneric('Letter spacing', s.letterSpacing, -3, 12, (v) { snap(); setSheet(() { s.letterSpacing = v; setState(() {}); }); }, suffix: 'px'),
                _fadeRowGeneric('Line gap', s.lineHeight, 0.6, 3.0, (v) { snap(); setSheet(() { s.lineHeight = v; setState(() {}); }); }, suffix: 'x'),
                const SizedBox(height: 14),
                // Exact numeric entry (feedback 5): size + X/Y position (%) + scale.
                Row(children: [
                  Expanded(child: _NumField(label: 'Size', value: s.fontSize, min: 1, max: 400, onChanged: (v) { snap(); setSheet(() { s.fontSize = v; setState(() {}); }); })),
                  const SizedBox(width: 10),
                  Expanded(child: _NumField(label: 'X %', value: s.dx * 100, min: 0, max: 100, onChanged: (v) { snap(); setSheet(() { s.dx = (v / 100).clamp(0.0, 1.0); setState(() {}); }); })),
                  const SizedBox(width: 10),
                  Expanded(child: _NumField(label: 'Y %', value: s.dy * 100, min: 0, max: 100, onChanged: (v) { snap(); setSheet(() { s.dy = (v / 100).clamp(0.0, 1.0); setState(() {}); }); })),
                  const SizedBox(width: 10),
                  Expanded(child: _NumField(label: 'Scale', value: s.scale, min: 0.01, max: 4.0, decimals: 2, onChanged: (v) { snap(); setSheet(() { s.scale = v; setState(() {}); }); })),
                ]),
                const SizedBox(height: 14),
                // Timing — the text appears only between Start and End (seconds).
                Row(children: [
                  Expanded(child: _NumField(label: 'Start (s)', value: s.start, min: 0, max: (_duration <= 0 ? 9999 : _duration), decimals: 1, onChanged: (v) { snap(); setSheet(() { s.start = v.clamp(0.0, s.end - 0.2); setState(() {}); }); })),
                  const SizedBox(width: 10),
                  Expanded(child: _NumField(label: 'End (s)', value: s.end, min: 0, max: (_duration <= 0 ? 9999 : _duration), decimals: 1, onChanged: (v) { snap(); setSheet(() { s.end = v.clamp(s.start + 0.2, _duration <= 0 ? 9999 : _duration); setState(() {}); }); })),
                  const Spacer(flex: 2),
                ]),
                const SizedBox(height: 4),
                Align(alignment: Alignment.centerLeft, child: Text('Text shows from ${s.start.toStringAsFixed(1)}s to ${s.end.toStringAsFixed(1)}s', style: const TextStyle(color: EdColors.inkMuted, fontSize: 11, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]))),
                const SizedBox(height: 12),
                SizedBox(width: double.infinity, child: PrimaryButton(label: 'Done', icon: Icons.check, onPressed: () => Navigator.pop(context))),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _adjToggle(String label, bool on, VoidCallback onTap, {bool bold = false, bool italic = false}) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 46, height: 40,
          decoration: BoxDecoration(color: on ? EdColors.brandTint : _kChip, borderRadius: BorderRadius.circular(10), border: Border.all(color: on ? _kAccent : EdColors.line)),
          alignment: Alignment.center,
          child: Text(label, style: TextStyle(color: on ? _kAccent : EdColors.ink, fontSize: 18, fontWeight: FontWeight.w600, fontStyle: italic ? FontStyle.italic : FontStyle.normal)),
        ),
      );

  Widget _adjIconToggle(IconData i, String label, bool on, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          height: 40, padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(color: on ? EdColors.brandTint : _kChip, borderRadius: BorderRadius.circular(10), border: Border.all(color: on ? _kAccent : EdColors.line)),
          alignment: Alignment.center,
          child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(i, size: 16, color: on ? _kAccent : EdColors.ink), const SizedBox(width: 6), Text(label, style: TextStyle(color: on ? _kAccent : EdColors.ink, fontWeight: FontWeight.w600, fontSize: 13))]),
        ),
      );

  /// A slider whose number reads as a percentage. "1.2x" is a developer's way
  /// of saying 120%, and the client asked for the one people use.
  Widget _fadeRowPercent(String label, double value, double min, double max, ValueChanged<double> onChanged) => Row(children: [
        SizedBox(width: 96, child: Text(label, style: const TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w500, fontSize: 13))),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(activeTrackColor: _kAccent, thumbColor: Colors.white, inactiveTrackColor: EdColors.line, trackHeight: 4, overlayColor: _kAccent.withOpacity(0.15), thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5, elevation: 1.5), overlayShape: const RoundSliderOverlayShape(overlayRadius: 16)),
            child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
          ),
        ),
        SizedBox(width: 52, child: Text('${(value * 100).round()}%', textAlign: TextAlign.right, style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 12, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]))),
      ]);

  Widget _fadeRowGeneric(String label, double value, double min, double max, ValueChanged<double> onChanged, {String suffix = ''}) => Row(children: [
        SizedBox(width: 108, child: Text(label, style: const TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w500, fontSize: 13))),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(activeTrackColor: _kAccent, thumbColor: Colors.white, inactiveTrackColor: EdColors.line, trackHeight: 4, overlayColor: _kAccent.withOpacity(0.15), thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5, elevation: 1.5), overlayShape: const RoundSliderOverlayShape(overlayRadius: 16)),
            child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
          ),
        ),
        SizedBox(width: 52, child: Text('${value.toStringAsFixed(1)}$suffix', textAlign: TextAlign.right, style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 12, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]))),
      ]);

  // ---------- layers panel (CapCut-style: reorder z, select, hide, delete) ----------
  void _openLayers({bool startInSelect = false}) {
    // Two levels, because a flat list of every overlay stops being readable the
    // moment a clip has a few captions (client: "text par click karo, uske andar
    // text ki layers dikhein; back karo to ek hi Text entry"). Level one is one
    // row per kind; opening a kind shows that kind's layers and nothing else.
    final sel = <Object>{};
    var selectMode = startInSelect;
    String? openKind; // null = the kind list
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(builder: (ctx, setSheet) {
        List<Object> membersOf(String kind) => _layersOfKind(kind);

        // Whatever the Add row can create, its layers get their own group.
        VoidCallback addFor(String id) => switch (id) {
              'title' => _addTitle,
              'text' => _addSubtitle,
              'handle' => _addUsername,
              'cta' => _addCta,
              'outro' => _addEndingScreen,
              'emoji' => _openEmojiPicker,
              'sticker' => _pickSticker,
              'blur' => _addBlur,
              _ => () {},
            };
        final kinds = <(String, String, IconData, VoidCallback)>[
          for (final k in kLayerKinds) (k.$1, k.$2, k.$3, addFor(k.$1)),
        ];
        final present = [for (final k in kinds) if (membersOf(k.$1).isNotEmpty) k];
        final shown = openKind == null ? const <Object>[] : membersOf(openKind!);
        final totalLayers = present.fold<int>(0, (n, k) => n + membersOf(k.$1).length);

        /// Reorder inside one kind only. The z values that kind already occupies
        /// are redealt in the new order, so layers of other kinds keep their
        /// place in the stack instead of being renumbered around it.
        void reassignWithin(List<Object> items) {
          final slots = [for (final it in items) _layerZ(it)]..sort((a, b) => b.compareTo(a));
          for (var i = 0; i < items.length; i++) {
            _setLayerZ(items[i], slots[i]);
          }
        }

        Widget kindRow((String, String, IconData, VoidCallback) k) {
          final items = membersOf(k.$1);
          final allHidden = items.every(_layerHidden);
          return Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(
              color: _kChip,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: EdColors.line),
            ),
            child: ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              horizontalTitleGap: 12,
              leading: Icon(k.$3, color: allHidden ? EdColors.inkFaint : _kAccent, size: 24),
              title: Text(k.$2,
                  style: TextStyle(color: allHidden ? EdColors.inkFaint : EdColors.ink, fontWeight: FontWeight.w600, fontSize: 14)),
              subtitle: Text(items.length == 1 ? '1 layer' : '${items.length} layers',
                  style: const TextStyle(color: EdColors.inkFaint, fontSize: 11, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()])),
              onTap: () => setSheet(() {
                openKind = k.$1;
                sel.clear();
              }),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                _layerIconBtn(allHidden ? Icons.visibility_off_rounded : Icons.visibility_rounded, EdColors.inkMuted, () {
                  _snapshot();
                  setState(() {
                    for (final it in items) {
                      _setLayerHidden(it, !allHidden);
                    }
                  });
                  setSheet(() {});
                }),
                const Icon(Icons.chevron_right_rounded, color: EdColors.chevron, size: 22),
              ]),
            ),
          );
        }

        Widget rowFor(Object it) {
          final isLogo = it == 'logo';
          final hidden = _layerHidden(it);
          final locked = _layerLocked(it);
          final selected = isLogo ? _selected == 'logo' : identical(_selected, it);
          return Container(
            key: isLogo ? const ValueKey('logo') : ObjectKey(it),
            margin: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(
              color: selected ? EdColors.brandTint : _kChip,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? _kAccent : EdColors.line),
            ),
            child: ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              horizontalTitleGap: 10,
              leading: selectMode
                  ? Icon(sel.contains(it) ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                      color: sel.contains(it) ? _kAccent : EdColors.inkFaint, size: 26)
                  : _layerThumb(it, size: 38, selected: selected),
              title: Text(_layerName(it),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: hidden ? EdColors.inkFaint : EdColors.ink, fontWeight: FontWeight.w600, fontSize: 14)),
              subtitle: Text(_layerDurLabel(it),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: EdColors.inkFaint, fontSize: 11, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()])),
              onTap: () {
                if (selectMode) {
                  setSheet(() => sel.contains(it) ? sel.remove(it) : sel.add(it));
                  return;
                }
                setState(() => _selected = isLogo ? 'logo' : it);
                Navigator.pop(context);
              },
              trailing: selectMode ? null : Row(mainAxisSize: MainAxisSize.min, children: [
                _layerIconBtn(hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded, EdColors.inkMuted, () { _toggleVis(it); setSheet(() {}); }),
                _layerIconBtn(locked ? Icons.lock_rounded : Icons.lock_open_rounded, locked ? _kAccent : EdColors.inkMuted, () { _toggleLock(it); setSheet(() {}); }),
                if (!isLogo) _layerIconBtn(Icons.copy_rounded, EdColors.inkMuted, () { _duplicateLayer(it); setSheet(() {}); }),
                _layerIconBtn(Icons.delete_outline_rounded, EdColors.err, () { _deleteLayer(it); setSheet(() {}); }),
                const SizedBox(width: 1),
                const Icon(Icons.drag_handle_rounded, color: EdColors.chevron, size: 20),
              ]),
            ),
          );
        }

        final inKind = openKind != null;
        final kind = inKind ? kinds.firstWhere((k) => k.$1 == openKind) : null;
        final kindLabel = kind?.$2 ?? 'Layers';

        return Container(
          decoration: const BoxDecoration(color: EdColors.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
          padding: EdgeInsets.fromLTRB(14, 10, 14, 16 + MediaQuery.of(context).viewPadding.bottom),
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.6),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Center(child: _Grabber()),
            Row(children: [
              if (inKind)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setSheet(() {
                    openKind = null;
                    sel.clear();
                    selectMode = false;
                  }),
                  child: const Padding(
                    padding: EdgeInsets.only(right: 6, top: 2, bottom: 2),
                    child: Icon(Icons.arrow_back_rounded, size: 20, color: EdColors.ink),
                  ),
                ),
              Text(kindLabel, style: const TextStyle(color: EdColors.ink, fontSize: 16, fontWeight: FontWeight.w600)),
              if (inKind) ...[
                const SizedBox(width: 8),
                Text('${shown.length}', style: const TextStyle(color: EdColors.inkFaint, fontSize: 13, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()])),
              ],
              const Spacer(),
              // Caption timing lives here rather than in the text panel's tabs,
              // which the client pinned to Font / Styling / Advance.
              if (!selectMode && openKind == 'text' && _project!.subtitles.isNotEmpty) ...[
                GestureDetector(
                  onTap: () { Navigator.pop(context); _openCaptionSync(); },
                  behavior: HitTestBehavior.opaque,
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.compare_arrows_rounded, size: 16, color: _kAccent),
                    SizedBox(width: 5),
                    Text('Sync', style: TextStyle(color: _kAccent, fontSize: 13.5, fontWeight: FontWeight.w600)),
                  ]),
                ),
                const SizedBox(width: 14),
              ],
              // Every caption at once, for a file of thirty: picking them one
              // by one to restyle or delete them all was the client's ask.
              if (inKind && selectMode && shown.isNotEmpty) ...[
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setSheet(() {
                    if (sel.length == shown.length) {
                      sel.clear();
                    } else {
                      sel
                        ..clear()
                        ..addAll(shown);
                    }
                  }),
                  child: Text(sel.length == shown.length ? 'Select none' : 'Select all',
                      style: const TextStyle(color: _kAccent, fontSize: 13.5, fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 16),
              ],
              if (inKind && shown.isNotEmpty)
                GestureDetector(
                  onTap: () => setSheet(() { selectMode = !selectMode; sel.clear(); }),
                  child: Text(selectMode ? 'Done' : 'Select', style: const TextStyle(color: _kAccent, fontSize: 13.5, fontWeight: FontWeight.w600)),
                ),
            ]),
            // Add layer (relocated from the bottom toolbar per client section 4).
            if (!selectMode) ...[
              const SizedBox(height: 12),
              if (inKind)
                // inside a kind, the only add that makes sense is that kind's own
                Align(
                  alignment: Alignment.centerLeft,
                  child: _addTile(kind!.$3, 'Add $kindLabel', () { Navigator.pop(context); kind.$4(); }),
                )
              else
                SizedBox(
                  height: 78,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    children: [
                      for (final t in <(IconData, String, VoidCallback, bool)>[
                        (Icons.format_size_rounded, 'Title', () { Navigator.pop(context); _addTitle(); }, false),
                        (Icons.title_rounded, 'Text', () { Navigator.pop(context); _addSubtitle(); }, false),
                        // the page's name as text, or its logo as an image
                        // the page's name as text: the client wants no image logo
                        (Icons.alternate_email_rounded, 'Logo', () { Navigator.pop(context); _addUsername(); }, false),
                        (Icons.emoji_emotions_outlined, 'Emoji', () { Navigator.pop(context); _openEmojiPicker(); }, false),
                        (Icons.add_photo_alternate_outlined, 'Sticker', () { Navigator.pop(context); _pickSticker(); }, false),
                        (Icons.blur_on_rounded, 'Blur', () { Navigator.pop(context); _addBlur(); }, false),
                        (Icons.campaign_rounded, 'CTA', () { Navigator.pop(context); _addCta(); }, false),
                        (Icons.movie_filter_rounded, 'Outro', () { Navigator.pop(context); _addEndingScreen(); }, false),
                        (Icons.palette_rounded, 'Brand', () { Navigator.pop(context); _openBrandKit(); }, false),
                        (Icons.dashboard_customize_rounded, 'Template', () { Navigator.pop(context); _openLayoutTemplates(); }, false),
                        (Icons.branding_watermark_outlined, _project!.watermarkOn ? 'Mark on' : 'Mark off', () { Navigator.pop(context); _toggleWatermark(); }, _project!.watermarkOn),
                      ])
                        Padding(padding: const EdgeInsets.only(right: 14), child: _addTile(t.$1, t.$2, t.$3, on: t.$4)),
                    ],
                  ),
                ),
              const Divider(height: 20, color: EdColors.line),
            ],
            const SizedBox(height: 8),
            if (!inKind && totalLayers == 0)
              const Padding(padding: EdgeInsets.all(28), child: Center(child: Text('No layers yet.\nAdd text or a logo.', textAlign: TextAlign.center, style: TextStyle(color: EdColors.inkMuted))))
            else if (!inKind)
              Flexible(child: ListView(shrinkWrap: true, children: [for (final k in present) kindRow(k)]))
            else if (shown.isEmpty)
              Padding(padding: const EdgeInsets.all(28), child: Center(child: Text('No $kindLabel layers yet.', style: const TextStyle(color: EdColors.inkMuted))))
            else
              Flexible(
                child: ReorderableListView(
                  shrinkWrap: true,
                  buildDefaultDragHandles: true,
                  onReorder: (oldI, newI) {
                    _snapshot();
                    final items = [...shown];
                    if (newI > oldI) newI--;
                    final it = items.removeAt(oldI);
                    items.insert(newI, it);
                    reassignWithin(items);
                    setSheet(() {});
                    setState(() {});
                  },
                  children: [for (final it in shown) rowFor(it)],
                ),
              ),
            // batch action bar (multi-select)
            if (selectMode && sel.whereType<SubtitleSegment>().length > 1) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () {
                    final picked = sel.whereType<SubtitleSegment>().toList();
                    Navigator.pop(context);
                    setState(() {
                      _selected = picked.first;
                      _multi
                        ..clear()
                        ..addAll(picked.skip(1));
                      _multiPick = true;
                    });
                  },
                  style: OutlinedButton.styleFrom(
                      foregroundColor: _kAccent,
                      side: const BorderSide(color: _kAccent),
                      padding: const EdgeInsets.symmetric(vertical: 12)),
                  icon: const Icon(Icons.done_all_rounded, size: 18),
                  label: Text('Style these ${sel.whereType<SubtitleSegment>().length} together'),
                ),
              ),
            ],
            if (selectMode && sel.isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: OutlinedButton.icon(
                  onPressed: () {
                    _snapshot();
                    setState(() {
                      for (final it in sel) {
                        _setLayerHidden(it, !_layerHidden(it));
                      }
                    });
                    setSheet(() {});
                  },
                  style: OutlinedButton.styleFrom(foregroundColor: EdColors.ink, side: const BorderSide(color: EdColors.line), padding: const EdgeInsets.symmetric(vertical: 12)),
                  icon: const Icon(Icons.visibility_off_rounded, size: 18),
                  label: const Text('Hide/Show'),
                )),
                const SizedBox(width: 10),
                Expanded(child: OutlinedButton.icon(
                  onPressed: () {
                    _snapshot();
                    setState(() {
                      for (final it in sel) {
                        if (_layerLocked(it)) continue; // locked layers are protected from delete
                        if (it is SubtitleSegment) {
                          _project!.subtitles.remove(it);
                        } else if (it is StickerOverlay) {
                          _project!.stickers.remove(it);
                        } else {
                          _project!.logoPath = null;
                        }
                        if (identical(_selected, it)) _deselect();
                      }
                    });
                    setSheet(() { sel.clear(); selectMode = false; });
                  },
                  style: OutlinedButton.styleFrom(foregroundColor: EdColors.errText, side: const BorderSide(color: EdColors.errBg), padding: const EdgeInsets.symmetric(vertical: 12)),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: Text('Delete (${sel.length})'),
                )),
              ]),
            ],
          ]),
        );
      }),
    );
  }

  // Writers for the unified layer helpers further down, so grouped reordering
  // and group-level hiding can set z/visibility without caring which list the
  // layer actually lives in.
  void _setLayerZ(Object it, double z) {
    if (it is SubtitleSegment) {
      it.z = z;
    } else if (it is StickerOverlay) {
      it.z = z;
    } else {
      _project!.logoZ = z;
    }
  }

  void _setLayerHidden(Object it, bool hidden) {
    if (it is SubtitleSegment) {
      it.hidden = hidden;
    } else if (it is StickerOverlay) {
      it.hidden = hidden;
    } else {
      _project!.logoHidden = hidden;
    }
  }

  // Inline text bar (docked above the keyboard; video + live text stay visible).
  // Minimal / compact: one scrollable row of small transparent chips, then a
  // slim input + Done. Everything uses the same subtle chip language.
  Widget _inlineTextEditor() {
    final s = _selected is SubtitleSegment ? _selected as SubtitleSegment : null;
    const colors = [0xFFFFFFFF, 0xFF000000, 0xFF0E9E6E, 0xFFFFC400, 0xFF12B76A, 0xFF3B9EFF, 0xFF12B886, 0xFF9B5DE5];
    // read here, in this build, rather than inside the row's own builder
    final presets = context.watch<CaptionPresetService>().all.take(8).toList();
    return Container(
      color: _kPanel,
      padding: EdgeInsets.fromLTRB(10, 8, 10, 8 + MediaQuery.of(context).viewPadding.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _layerStyleRow(s, colors, presets),
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            // Multi-line: the keyboard shows a return key that inserts a newline
            // (client: "text ko next line mein le jaane ka option nahi hai").
            child: TextField(
              controller: _textCtl,
              focusNode: _textFocus,
              autofocus: true,
              minLines: 1,
              maxLines: 4,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w500, fontSize: 14),
              cursorColor: _kAccent,
              onChanged: (v) => setState(() => s?.setText(v)),
              decoration: InputDecoration(
                hintText: 'Type your text…  (Enter = new line)',
                hintStyle: const TextStyle(color: EdColors.inkFaint, fontSize: 14),
                filled: true, fillColor: EdColors.surface, isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: EdColors.line)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: EdColors.line)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: _kAccent, width: 1.5)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _doneTyping,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(color: _kAccent, borderRadius: BorderRadius.circular(10)),
              child: const Text('Done', style: TextStyle(color: EdColors.onBrand, fontWeight: FontWeight.w700, fontSize: 13.5)),
            ),
          ),
        ]),
        // While words are highlighted in the field, colours for just those
        // words. Below the field, because the phone's Cut / Copy bar opens
        // above a selection and covered a row placed there.
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _textCtl,
          builder: (context, v, _) {
            final sel = v.selection;
            if (s == null || !sel.isValid || sel.isCollapsed) return const SizedBox.shrink();
            return Padding(padding: const EdgeInsets.only(top: 8), child: _selectionColorRow(s, sel));
          },
        ),
      ]),
    );
  }

  /// The typing row's controls for the whole layer: font, size, looks,
  /// colour, outline, box and alignment.
  Widget _layerStyleRow(SubtitleSegment? s, List<int> colors, List<CaptionPreset> presets) => SizedBox(
        height: 30,
        child: ListView(scrollDirection: Axis.horizontal, physics: const BouncingScrollPhysics(), children: [
            // font chip
            _ghostChip(
              onTap: () async { _textFocus.unfocus(); await _openFontPicker(); if (mounted && _typing) WidgetsBinding.instance.addPostFrameCallback((_) => _textFocus.requestFocus()); },
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('Aa', style: TextStyle(fontFamily: s?.fontFamily, color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(width: 3),
                const Icon(Icons.expand_more_rounded, size: 13, color: EdColors.inkFaint),
              ]),
            ),
            _chipDivider(),
            // size steppers (client asked for text size adjust while typing)
            _ghostChip(
              onTap: () { if (s != null) setState(() => _stepTextSize(s, -1)); },
              child: const Text('A−', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
            _ghostChip(
              onTap: () { if (s != null) setState(() => _stepTextSize(s, 1)); },
              child: const Text('A+', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 15)),
            ),
            _chipDivider(),
            for (final p in presets) _presetChip(s, p),
            _chipDivider(),
            // color dots (undoable)
            for (final c in colors)
              GestureDetector(
                onTap: () { if (s != null) _mutate(() => s.color = c); },
                child: Container(
                  width: 22, height: 22, margin: const EdgeInsets.only(right: 7),
                  alignment: Alignment.center,
                  child: Container(
                    width: 20, height: 20,
                    decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: s?.color == c ? _kAccent : EdColors.line, width: s?.color == c ? 2.5 : 1)),
                  ),
                ),
              ),
            _chipDivider(),
            // Outline stroke matches the toolbar 'Outline' width (3) for consistency.
            _miniToggle(Icons.border_color, (s?.strokeWidth ?? 0) > 0, () { if (s != null) _mutate(() => s.strokeWidth = s.strokeWidth > 0 ? 0 : 3); }),
            _miniToggle(Icons.title, s?.bgEnabled ?? false, () { if (s != null) _mutate(() => s.bgEnabled = !s.bgEnabled); }),
            _miniToggle(_alignIcon(s?.align ?? TextAlignH.center), true, () { if (s != null) _mutate(() => s.align = TextAlignH.values[(s.align.index + 1) % 3]); }),
          ]),
        );

  /// Colours for the words highlighted in the field, and nothing else. This
  /// is what a highlight means in every other editor; recolouring the whole
  /// title instead was the bug the client hit.
  Widget _selectionColorRow(SubtitleSegment s, TextSelection sel) {
    const colors = [0xFFFFFFFF, 0xFF000000, 0xFFFFC400, 0xFFFF7A00, 0xFFDC2626, 0xFFFF4D9E, 0xFF12B76A, 0xFF3B9EFF, 0xFF9B5DE5];
    final a = sel.start.clamp(0, s.text.length), b = sel.end.clamp(0, s.text.length);
    // the colour the highlighted words already share, if they do
    int? current;
    if (b > a) {
      current = s.colorAt(a);
      for (var i = a + 1; i < b; i++) {
        if (s.colorAt(i) != current) { current = null; break; }
      }
    }
    void paint(int c) {
      if (b <= a) return;
      _snapshot();
      setState(() => s.colorRange(a, b, c));
    }
    return SizedBox(
      height: 30,
      child: ListView(scrollDirection: Axis.horizontal, physics: const BouncingScrollPhysics(), children: [
        Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          margin: const EdgeInsets.only(right: 9, top: 2, bottom: 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: EdColors.surface, borderRadius: BorderRadius.circular(999), border: Border.all(color: EdColors.line)),
          child: Text(b - a == 1 ? '1 letter' : 'Selected words',
              style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 12)),
        ),
        for (final c in colors)
          Semantics(
            button: true,
            selected: current == c,
            label: 'Colour the selected words',
            child: GestureDetector(
              onTap: () => paint(c),
              child: Container(
                width: 26, height: 26, margin: const EdgeInsets.only(right: 7, top: 2, bottom: 2),
                alignment: Alignment.center,
                child: Container(
                  width: 22, height: 22,
                  decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle,
                      border: Border.all(color: current == c ? _kAccent : EdColors.line, width: current == c ? 2.5 : 1)),
                ),
              ),
            ),
          ),
        _chipDivider(),
        // back to the layer's own colour
        _ghostChip(
          onTap: () => paint(s.color),
          child: const Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.format_color_reset_rounded, size: 14, color: EdColors.ink),
            SizedBox(width: 4),
            Text('Reset', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 12.5)),
          ]),
        ),
      ]),
    );
  }

  /// Logo Adjust — exact X / Y (%) + Scale + Rotation numeric boxes.
  Future<void> _openLogoAdjust() async {
    final p = _project!;
    var snapped = false;
    void snap() { if (!snapped) { _snapshot(); snapped = true; } }
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + MediaQuery.of(context).viewPadding.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              const Text('Logo position & size', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(child: _NumField(label: 'X %', value: p.logoDx * 100, min: 0, max: 100, onChanged: (v) { snap(); setSheet(() { p.logoDx = (v / 100).clamp(0.0, 1.0); setState(() {}); }); })),
                const SizedBox(width: 10),
                Expanded(child: _NumField(label: 'Y %', value: p.logoDy * 100, min: 0, max: 100, onChanged: (v) { snap(); setSheet(() { p.logoDy = (v / 100).clamp(0.0, 1.0); setState(() {}); }); })),
                const SizedBox(width: 10),
                Expanded(child: _NumField(label: 'Scale', value: p.logoScale, min: 0.2, max: 4.0, decimals: 2, onChanged: (v) { snap(); setSheet(() { p.logoScale = v; setState(() {}); }); })),
                const SizedBox(width: 10),
                Expanded(child: _NumField(label: 'Angle°', value: p.logoRotation * 180 / math.pi, min: -180, max: 180, onChanged: (v) { snap(); setSheet(() { p.logoRotation = v * math.pi / 180; setState(() {}); }); })),
              ]),
              const SizedBox(height: 8),
              const Text('Or just drag the logo on the canvas.', style: TextStyle(color: EdColors.inkMuted, fontSize: 12)),
              const SizedBox(height: 14),
              SizedBox(width: double.infinity, child: PrimaryButton(label: 'Done', icon: Icons.check, onPressed: () => Navigator.pop(context))),
            ]),
          ),
        ),
      ),
    );
  }

  // ---------- Brand Kit ----------
  Future<void> _openBrandKit() async {
    final bk = context.read<BrandKitService>();
    await bk.ensureLoaded();
    await context.read<FontService>().loadBuiltins();
    // Work on a DEEP COPY so dismissing the sheet (tap-outside / back) does NOT
    // leak unsaved color/font/logo edits into the shared service kit. Only Save
    // / Apply commit the copy via bk.saveKit.
    final kit = bk.kit != null ? BrandKit.fromJson(bk.kit!.toJson()) : BrandKit();
    final handleCtl = TextEditingController(text: kit.handle ?? '');
    await showModalBottomSheet(
      context: context,
      backgroundColor: EdColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(context).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              Row(children: [
                const Icon(Icons.palette_rounded, color: _kAccent, size: 20),
                const SizedBox(width: 8),
                const Text('Brand Kit', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
                const Spacer(),
                TextButton(onPressed: () async { await bk.saveKit(kit); if (context.mounted) Navigator.pop(context); }, child: const Text('Save', style: TextStyle(color: _kAccent, fontWeight: FontWeight.w600))),
              ]),
              Text('Save your colors, font & logo once — apply to any clip in a tap.', style: const TextStyle(color: EdColors.inkMuted, fontSize: 12)),
              const SizedBox(height: 16),
              // palette
              const Text('Colors', style: TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w600, fontSize: 12.5)),
              const SizedBox(height: 8),
              Wrap(spacing: 10, runSpacing: 10, children: [
                for (var i = 0; i < kit.colors.length; i++)
                  GestureDetector(
                    onTap: () async {
                      final c = await _pickBrandColor(kit.colors[i]);
                      if (c != null) setSheet(() => kit.colors[i] = c);
                    },
                    child: Container(width: 40, height: 40, decoration: BoxDecoration(color: Color(kit.colors[i]), shape: BoxShape.circle, border: Border.all(color: i == 0 ? _kAccent : EdColors.line, width: i == 0 ? 3 : 1))),
                  ),
                if (kit.colors.length < 4)
                  GestureDetector(
                    onTap: () => setSheet(() => kit.colors.add(0xFF12B76A)),
                    child: Container(width: 40, height: 40, decoration: BoxDecoration(color: _kChip, shape: BoxShape.circle, border: Border.all(color: EdColors.line)), child: const Icon(Icons.add, color: EdColors.inkMuted, size: 20)),
                  ),
              ]),
              const SizedBox(height: 16),
              // font
              Row(children: [
                const Text('Font', style: TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w600, fontSize: 12.5)),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: ListView(scrollDirection: Axis.horizontal, children: [
                      for (final f in context.read<FontService>().all)
                        GestureDetector(
                          onTap: () => setSheet(() { kit.fontFamily = f.family; kit.fontPath = f.path; }),
                          child: Container(
                            margin: const EdgeInsets.only(right: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: kit.fontFamily == f.family ? _kAccent : _kChip, borderRadius: BorderRadius.circular(9), border: Border.all(color: kit.fontFamily == f.family ? _kAccent : EdColors.line)),
                            child: Text('Aa', style: TextStyle(fontFamily: f.family, color: kit.fontFamily == f.family ? EdColors.onBrand : EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
                          ),
                        ),
                    ]),
                  ),
                ),
              ]),
              const SizedBox(height: 16),
              // logo — a text mark (the page's handle), not an image: matches
              // how the editor's own Logo tool works everywhere else.
              const Text('Logo · page handle', style: TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w600, fontSize: 12.5)),
              const SizedBox(height: 8),
              TextField(
                controller: handleCtl,
                onChanged: (v) => kit.handle = v,
                style: const TextStyle(color: EdColors.ink, fontSize: 14, fontWeight: FontWeight.w600),
                decoration: InputDecoration(
                  hintText: '@yourpage',
                  hintStyle: const TextStyle(color: EdColors.inkFaint, fontWeight: FontWeight.w600),
                  filled: true, fillColor: _kChip,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: EdColors.line)),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: EdColors.line)),
                  focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: _kAccent, width: 1.5)),
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(width: double.infinity, child: PrimaryButton(label: 'Apply brand to clip', icon: Icons.check_rounded, onPressed: () async { await bk.saveKit(kit); _applyBrand(kit); if (context.mounted) Navigator.pop(context); })),
            ]),
          ),
        ),
      ),
    );
    handleCtl.dispose();
  }

  Future<int?> _pickBrandColor(int current) async {
    const palette = [0xFFFFFFFF, 0xFF000000, 0xFF0E9E6E, 0xFF12B886, 0xFFFFC400, 0xFF12B76A, 0xFF3B9EFF, 0xFF9B5DE5, 0xFF17131F, 0xFF0E9E6E];
    return showModalBottomSheet<int>(
      context: context,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Wrap(spacing: 14, runSpacing: 14, children: [
            for (final c in palette)
              GestureDetector(
                onTap: () => Navigator.pop(context, c),
                child: Container(width: 42, height: 42, decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: c == current ? _kAccent : EdColors.line, width: c == current ? 3 : 1))),
              ),
          ]),
        ),
      ),
    );
  }

  /// One-tap: recolor all text to the brand primary, set the brand font, and
  /// drop the brand logo in (top-right) if not already present.
  void _applyBrand(BrandKit kit) {
    _mutate(() {
      for (final s in _project!.subtitles) {
        s.color = kit.primary;
        if (kit.fontFamily != null) { s.fontFamily = kit.fontFamily; s.fontFilePath = kit.fontPath; }
      }
      // The page's mark is its handle, stamped as text — same mechanism as the
      // Logo tool itself, not an image (kit.logoPath is legacy-only, see model).
      final handle = kit.handle?.trim();
      if (handle != null && handle.isNotEmpty) {
        _handleTextLayer(text: handle, color: kit.primary, fontFamily: kit.fontFamily, fontFilePath: kit.fontPath);
      }
    });
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Brand applied')));
  }

  // ---------- layout templates: reuse one clip's caption layout on another ----------

  Future<String?> _promptTemplateName() {
    final ctl = TextEditingController(text: 'My template');
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: EdColors.surface,
        title: const Text('Save template', style: TextStyle(color: EdColors.ink)),
        content: TextField(
          controller: ctl, autofocus: true,
          style: const TextStyle(color: EdColors.ink),
          cursorColor: _kAccent,
          decoration: const InputDecoration(hintText: 'Template name', hintStyle: TextStyle(color: EdColors.inkFaint), enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: EdColors.line))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, ctl.text), child: const Text('Save', style: TextStyle(color: _kAccent))),
        ],
      ),
    );
  }

  /// Copies [tpl]'s text layers onto the CURRENT project. Positions/sizes are
  /// fractions of the frame, so they hold on any aspect ratio; start/end times
  /// are clamped into this clip's own length so a template saved from a long
  /// clip never creates an out-of-range layer on a shorter one. A copy that
  /// lands exactly on the logo-mark position merges into any logo mark this
  /// clip already has instead of stacking a second one.
  void _applyLayoutTemplate(LayoutTemplate tpl) {
    _snapshot();
    setState(() {
      final dur = _project!.outEnd > 0 ? _project!.outEnd : _duration;
      for (final json in tpl.subtitles) {
        final src = SubtitleSegment.fromJson(json);
        if (src.dx == 0.20 && src.dy == 0.07) {
          _handleTextLayer(text: src.text, color: src.color, fontFamily: src.fontFamily, fontFilePath: src.fontFilePath);
          continue;
        }
        final copy = src.copy();
        if (!tpl.refUnits) {
          copy
            ..fontSize *= kLegacyPresetToRef
            ..strokeWidth *= kLegacyPresetToRef
            ..letterSpacing *= kLegacyPresetToRef;
        }
        copy.start = copy.start.clamp(0.0, (dur - 0.5).clamp(0.0, dur));
        copy.end = copy.end.clamp(copy.start + 0.5, dur);
        copy.z = _topZ();
        _project!.subtitles.add(copy);
      }
    });
    _scheduleAutosave();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Applied "${tpl.name}"')));
  }

  Future<void> _openLayoutTemplates() async {
    final svc = context.read<LayoutTemplateService>();
    await svc.ensureLoaded();
    await showModalBottomSheet(
      context: context,
      backgroundColor: EdColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(context).viewPadding.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              const Text('Layout templates', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
              const SizedBox(height: 4),
              const Text('Save this clip\'s caption layout once, drop it onto any other clip in a tap.', style: TextStyle(color: EdColors.inkMuted, fontSize: 12)),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _project!.subtitles.isEmpty
                      ? null
                      : () async {
                          final name = await _promptTemplateName();
                          if (name == null || name.trim().isEmpty) return;
                          await svc.save(name.trim(), _project!.subtitles.map((s) => s.toJson()).toList());
                          setSheet(() {});
                          if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Template saved')));
                        },
                  style: OutlinedButton.styleFrom(foregroundColor: EdColors.ink, side: const BorderSide(color: EdColors.line), padding: const EdgeInsets.symmetric(vertical: 13)),
                  icon: const Icon(Icons.save_outlined, size: 17),
                  label: Text(_project!.subtitles.isEmpty ? 'Add text layers first to save one' : 'Save this layout as a template'),
                ),
              ),
              const SizedBox(height: 16),
              if (svc.templates.isEmpty)
                const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: Text('No saved templates yet.', style: TextStyle(color: EdColors.inkFaint, fontSize: 13)))
              else
                ...svc.templates.map((t) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: _kChip,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () { Navigator.pop(context); _applyLayoutTemplate(t); },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            child: Row(children: [
                              const Icon(Icons.dashboard_customize_rounded, size: 18, color: _kAccent),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                                  Text(t.name, style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 14)),
                                  Text('${t.subtitles.length} layer${t.subtitles.length == 1 ? '' : 's'}', style: const TextStyle(color: EdColors.inkMuted, fontSize: 11.5)),
                                ]),
                              ),
                              GestureDetector(
                                onTap: () async { await svc.delete(t.name); setSheet(() {}); },
                                child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.delete_outline_rounded, size: 19, color: EdColors.inkFaint)),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    )),
            ]),
          ),
        ),
      ),
    );
  }

  /// Where a font family lives on this device, so the exporter can use it.
  String? _fontPathFor(String? family) {
    if (family == null) return null;
    final match = context.read<FontService>().all.where((f) => f.family == family);
    return match.isEmpty ? null : match.first.path;
  }

  /// Put a preset on a caption.
  ///
  /// Every value the preset decides is written. The presets this replaces set
  /// five fields and left the rest alone, so a stroke or a shadow survived
  /// from whatever the caption looked like before and two captions given the
  /// same preset did not match.
  void _applyStyle(SubtitleSegment s, CaptionPreset p) {
    _mutate(() => p.applyTo(s, fontPath: _fontPathFor(p.font)));
  }

  Widget _styleTile(SubtitleSegment s, CaptionPreset p, VoidCallback onTap, {VoidCallback? onLong}) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLong,
      child: Container(
        decoration: BoxDecoration(
          color: p.bgEnabled ? Color(p.bgColor) : EdColors.bgAlt,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: s.fontFamily == p.font ? _kAccent : EdColors.line,
              width: s.fontFamily == p.font ? 2 : 1),
        ),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(6),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text('Aa', style: TextStyle(
            fontFamily: p.font,
            color: Color(p.color),
            fontSize: 26,
            fontWeight: p.bold ? FontWeight.w900 : FontWeight.w500,
            fontStyle: p.italic ? FontStyle.italic : FontStyle.normal,
            shadows: p.strokeWidth > 0
                ? [for (final o in const [Offset(-1, -1), Offset(1, 1), Offset(1, -1), Offset(-1, 1)])
                    Shadow(color: Color(p.strokeColor), offset: o)]
                : null,
          )),
          const SizedBox(height: 3),
          Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w700)),
          if (p.custom)
            const Text('saved', style: TextStyle(color: Colors.white38, fontSize: 8.5, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  /// "Styles" gallery — one tap applies a full caption look (font+color+stroke+bg+anim).
  /// Shows the user's saved styles first (long-press to delete) + a "Save current" tile.
  Future<void> _openStyleGallery() async {
    if (_selected is! SubtitleSegment) return;
    final s = _selected as SubtitleSegment;
    await context.read<FontService>().loadBuiltins();
    final bk = context.read<BrandKitService>();
    await bk.ensureLoaded();
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
            child: Padding(
            padding: EdgeInsets.fromLTRB(16, 10, 16, 16 + MediaQuery.of(context).viewPadding.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              const Text('Styles', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
              const SizedBox(height: 4),
              Text('One-tap caption look. Long-press a saved style to remove.', style: const TextStyle(color: EdColors.inkMuted, fontSize: 12)),
              const SizedBox(height: 12),
              Flexible(
                child: GridView.count(
                  shrinkWrap: true,
                  crossAxisCount: 3,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.35,
                  children: [
                    // "Save current" tile
                    GestureDetector(
                      onTap: () async {
                        await _saveCurrentAsPreset(s);
                        setSheet(() {});
                      },
                      child: Container(
                        decoration: BoxDecoration(color: EdColors.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: EdColors.line)),
                        alignment: Alignment.center,
                        child: const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Icon(Icons.add_rounded, color: _kAccent, size: 24),
                          SizedBox(height: 3),
                          Text('Save current', style: TextStyle(color: EdColors.inkMuted, fontSize: 10, fontWeight: FontWeight.w600)),
                        ]),
                      ),
                    ),
                    for (final p in context.read<CaptionPresetService>().all)
                      _styleTile(s, p, () { _applyStyle(s, p); setSheet(() {}); },
                          onLong: p.custom
                              ? () async { await _removeCustomPreset(p); setSheet(() {}); }
                              : null),
                  ],
                ),
              ),
            ]),
          ),
          ),
        ),
      ),
    );
  }

  /// Keep the caption's current look under a name of the author's choosing.
  Future<void> _saveCurrentAsPreset(SubtitleSegment s) async {
    final name = await _promptStyleName();
    if (name == null || name.trim().isEmpty) return;
    await context.read<CaptionPresetService>().saveCustom(
        CaptionPreset.fromSegment(name.trim(), s));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Saved as "${name.trim()}"'),
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<void> _removeCustomPreset(CaptionPreset p) async {
    await context.read<CaptionPresetService>().removeCustom(p.name);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Removed "${p.name}"'),
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<String?> _promptStyleName() {
    final ctl = TextEditingController(text: 'My style');
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: EdColors.surface,
        title: const Text('Save style', style: TextStyle(color: EdColors.ink)),
        content: TextField(
          controller: ctl, autofocus: true,
          style: const TextStyle(color: EdColors.ink),
          cursorColor: _kAccent,
          decoration: const InputDecoration(hintText: 'Style name', hintStyle: TextStyle(color: EdColors.inkFaint), enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: EdColors.line))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, ctl.text), child: const Text('Save', style: TextStyle(color: _kAccent))),
        ],
      ),
    );
  }

  /// A minimal transparent pill used across the inline text bar.
  Widget _ghostChip({required Widget child, required VoidCallback onTap}) => GestureDetector(
        onTap: onTap,
        child: Container(
          height: 30,
          margin: const EdgeInsets.only(right: 7),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: _kChip, borderRadius: BorderRadius.circular(8), border: Border.all(color: EdColors.line)),
          child: child,
        ),
      );

  Widget _chipDivider() => Container(width: 1, height: 18, margin: const EdgeInsets.only(right: 9, top: 6), color: EdColors.line);

  Widget _presetChip(SubtitleSegment? s, CaptionPreset p) {
    final bg = p.bgEnabled;
    final color = Color(p.color);
    final sw = p.strokeWidth;
    return GestureDetector(
      onTap: () {
        if (s == null) return;
        _applyStyle(s, p);
      },
      child: Container(
        width: 30, height: 30,
        margin: const EdgeInsets.only(right: 7),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg ? Color(p.bgColor) : _kChip,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: EdColors.line),
        ),
        child: Text('Aa', style: TextStyle(
          fontFamily: p.font,
          color: color,
          fontWeight: FontWeight.w900,
          fontSize: 13,
          shadows: sw > 0 ? [for (final o in const [Offset(-0.8, -0.8), Offset(0.8, 0.8), Offset(0.8, -0.8), Offset(-0.8, 0.8)]) Shadow(color: Color(p.strokeColor), offset: o)] : null,
        )),
      ),
    );
  }

  Widget _miniToggle(IconData i, bool on, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 30, height: 30, margin: const EdgeInsets.only(right: 7),
          decoration: BoxDecoration(color: on ? _kAccent : _kChip, borderRadius: BorderRadius.circular(8), border: Border.all(color: on ? _kAccent : EdColors.line)),
          child: Icon(i, size: 15, color: on ? EdColors.onBrand : EdColors.ink),
        ),
      );

  void _duplicateSelected() {
    _snapshot();
    if (_selected is SubtitleSegment) {
      final s = (_selected as SubtitleSegment).copy();
      s.dy = (s.dy + 0.06).clamp(0.05, 0.95);
      s.z = _topZ(); // paint the copy on top (stable z, matches export ordering)
      setState(() {
        _project!.subtitles.add(s);
        _selected = s;
      });
    } else if (_selected is StickerOverlay) {
      final s = (_selected as StickerOverlay).copy();
      s.dx = (s.dx + 0.05).clamp(0.05, 0.95);
      s.dy = (s.dy + 0.05).clamp(0.05, 0.95);
      s.z = _zFor(s);
      setState(() {
        _project!.stickers.add(s);
        _selected = s;
      });
    }
  }

  void _deleteSelected() {
    final sel = _selected;
    if (sel != null && _layerLocked(sel)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Layer is locked — unlock it first')));
      return;
    }
    _snapshot();
    setState(() {
      if (_selected is SubtitleSegment) _project!.subtitles.remove(_selected);
      if (_selected is StickerOverlay) _project!.stickers.remove(_selected);
      if (_selected == 'logo') _project!.logoPath = null;
      _deselect();
    });
  }

  /// Every kind a layer can belong to, in add-menu order. The layers sheet and
  /// the timeline both read this, so they cannot end up grouping differently.
  static const List<(String, String, IconData)> kLayerKinds = [
    ('title', 'Title', Icons.format_size_rounded),
    ('text', 'Subtitles', Icons.title_rounded),
    // the page's name as text - the client's "logo / watermark"
    ('handle', 'Logo', Icons.alternate_email_rounded),
    ('cta', 'CTA', Icons.campaign_rounded),
    ('outro', 'Outro', Icons.movie_filter_rounded),
    ('emoji', 'Emoji', Icons.emoji_emotions_outlined),
    ('sticker', 'Stickers', Icons.add_photo_alternate_outlined),
    ('blur', 'Blur', Icons.blur_on_rounded),
    ('image', 'Logo image', Icons.image_rounded),
  ];

  /// Which kind a layer belongs to. Stickers split on whether they carry an
  /// emoji; the 'logo' sentinel is the imported image, not the text logo.
  String _layerKind(Object it) {
    if (it is SubtitleSegment) return it.kind;
    if (it is StickerOverlay) return it.isBlur ? 'blur' : (it.emoji != null ? 'emoji' : 'sticker');
    return 'image';
  }

  (String, String, IconData) _kindMeta(String id) =>
      kLayerKinds.firstWhere((k) => k.$1 == id, orElse: () => (id, 'Layer', Icons.layers_rounded));

  /// The layers of one kind, topmost first.
  List<Object> _layersOfKind(String id) {
    final out = <Object>[
      for (final s in _project!.subtitles) if (_layerKind(s) == id) s,
      for (final s in _project!.stickers) if (_layerKind(s) == id) s,
      if (id == 'image' && _project!.logoPath != null) 'logo',
    ]..sort((a, b) => _layerZ(b).compareTo(_layerZ(a)));
    return out;
  }

  // ---------- unified layer helpers (multi-track timeline + pro layers panel) ----------
  // A "layer" is a SubtitleSegment | StickerOverlay | the 'logo' sentinel string.
  double _layerZ(Object it) => it is SubtitleSegment ? it.z : it is StickerOverlay ? it.z : _project!.logoZ;
  /// Only text carries a line; everything else is one kind, one row.
  int _layerLine(Object it) => it is SubtitleSegment ? it.line : 0;

  bool _layerLocked(Object it) => it is SubtitleSegment ? it.locked : it is StickerOverlay ? it.locked : _project!.logoLocked;
  bool _layerHidden(Object it) => it is SubtitleSegment ? it.hidden : it is StickerOverlay ? it.hidden : _project!.logoHidden;
  /// One colour per kind so a timeline block reads as what it is even when the
  /// label is clipped to a few characters.
  Color _layerColor(Object it) => switch (_layerKind(it)) {
        'title' => const Color(0xFF8B6CF0),
        'handle' => const Color(0xFF2E8BD6),
        'cta' => const Color(0xFF0E9E6E),
        'outro' => const Color(0xFFB2642E),
        'emoji' || 'sticker' => const Color(0xFFD9A441),
        'blur' => const Color(0xFF6B7A90),
        'image' => const Color(0xFF17A2A2),
        _ => EdColors.brand,
      };

  IconData? _layerIcon(Object it) =>
      it is StickerOverlay && it.emoji != null ? null : _kindMeta(_layerKind(it)).$3;

  String _layerName(Object it) {
    if (it == 'logo') return 'Logo image';
    if (it is StickerOverlay) return it.isBlur ? 'Blur' : (it.emoji != null ? '${it.emoji} Emoji' : 'Sticker');
    if (it is SubtitleSegment) {
      // an untyped layer still says what it is rather than a bare "Text"
      return it.text.trim().isEmpty ? _kindMeta(it.kind).$2 : it.text.trim();
    }
    return 'Layer';
  }

  /// AUTHOR MODE done — hand the layer set back to the upload form as the map
  /// the customer's editor will `restore()` later. Device-local file paths are
  /// stripped: they mean nothing on the customer's phone (font families are
  /// bundled with the app, so the look survives; a path would not). The author's
  /// own trim is dropped too — that is the customer's call.
  Future<void> _saveAuthorLayers() async {
    // A hidden layer ships hidden: no customer sees it, in the player or in
    // their editor's preview. The client's title went out that way, one tap
    // on the eye away from what they meant, so say so before it goes.
    final hidden = [
      for (final s in _project!.subtitles)
        if (s.hidden && s.text.trim().isNotEmpty) s,
    ];
    final logoHidden = _project!.logoPath != null && _project!.logoHidden;
    if (hidden.isNotEmpty || logoHidden) {
      final names = [
        for (final s in hidden) '"${s.text.trim()}"',
        if (logoHidden) 'the image logo',
      ];
      final n = names.length;
      final show = await showModalBottomSheet<bool>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(color: EdColors.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
          padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Center(child: _Grabber()),
            const SizedBox(height: 6),
            Text(n == 1 ? '1 layer is hidden' : '$n layers are hidden',
                style: const TextStyle(color: EdColors.ink, fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('${names.take(3).join(', ')}${n > 3 ? ' and ${n - 3} more' : ''}. '
                'Customers will not see ${n == 1 ? 'it' : 'them'} on the clip.',
                style: const TextStyle(color: EdColors.inkMuted, fontSize: 12.5, height: 1.4)),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: PrimaryButton(
                  label: n == 1 ? 'Show it and save' : 'Show them and save',
                  icon: Icons.visibility_rounded,
                  onPressed: () => Navigator.pop(ctx, true)),
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep hidden and save', style: TextStyle(color: EdColors.inkMuted)),
              ),
            ),
          ]),
        ),
      );
      if (show == null || !mounted) return; // dismissed: stay and look
      if (show) {
        setState(() {
          for (final s in hidden) {
            s.hidden = false;
          }
          if (logoHidden) _project!.logoHidden = false;
        });
      }
    }
    final snap = _project!.snapshot();
    // Text sizes are in VIDEO pixels, so they only mean something against the
    // frame they were laid out on — record it so the customer's copy can be
    // rescaled to their own frame instead of coming out too big or too small.
    snap['authoredShort'] = _project!.authoredShort;
    for (final key in ['logoPath', 'trimStart', 'trimEnd', 'watermarkOn']) {
      snap.remove(key);
    }
    final mark = _project!.logoPath;
    if (mark != null) snap[EditorScreen.authorMarkPathKey] = mark;
    for (final list in ['subs', 'stk']) {
      final items = snap[list];
      if (items is List) {
        for (final item in items) {
          if (item is Map) item.remove('fp'); // SubtitleSegment.fontFilePath
        }
      }
    }
    // Stickers reference image files on the author's device — they can't travel.
    snap['stk'] = <dynamic>[];
    if (mounted) Navigator.of(context).pop(snap);
  }

  // ---------- caption sync: do the captions line up with the video? ----------

  /// Shifts EVERY text layer by [delta] seconds, keeping their spacing — the
  /// standard fix when a whole caption track (often the author's) runs early or
  /// late against the footage. Clamped so the earliest caption can't cross 0 and
  /// the latest can't run past the clip, so nudging never silently drops one out
  /// of the export.
  void _shiftCaptions(double delta) {
    final subs = _project!.subtitles;
    if (subs.isEmpty) return;
    final dur = _project!.outEnd > 0 ? _project!.outEnd : _duration;
    var lo = double.infinity, hi = -double.infinity;
    for (final s in subs) {
      if (s.start < lo) lo = s.start;
      if (s.end > hi) hi = s.end;
    }
    final d = delta.clamp(-lo, (dur - hi).clamp(0.0, double.infinity));
    if (d.abs() < 0.001) return;
    _snapshot();
    setState(() {
      for (final s in subs) {
        s.start += d;
        s.end += d;
      }
    });
  }

  /// Caption sync settings — a global nudge for the whole track plus exact
  /// start/end entry per caption, with tap-to-seek so the fix can be checked
  /// against the actual frame instead of guessed from a thumbnail-sized timeline.
  Future<void> _openCaptionSync() async {
    if (_project!.subtitles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No captions on this clip yet')));
      return;
    }
    await showModalBottomSheet(
      context: context,
      backgroundColor: EdColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) {
          final subs = [..._project!.subtitles]..sort((a, b) => a.start.compareTo(b.start));
          final dur = _project!.outEnd > 0 ? _project!.outEnd : _duration;
          Widget nudge(String label, double d) => Expanded(
                child: GestureDetector(
                  onTap: () { _shiftCaptions(d); setSheet(() {}); },
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    height: 40,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: _kChip, borderRadius: BorderRadius.circular(10), border: Border.all(color: EdColors.line)),
                    child: Text(label, style: const TextStyle(color: EdColors.ink, fontSize: 13, fontWeight: FontWeight.w600)),
                  ),
                ),
              );
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(context).viewPadding.bottom),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Center(child: _Grabber()),
                const Text('Caption sync', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
                const SizedBox(height: 4),
                const Text('Play the clip and watch a caption. If the whole track runs early or late, shift it all at once; fine-tune a single line below.',
                    style: TextStyle(color: EdColors.inkMuted, fontSize: 12, height: 1.45)),
                const SizedBox(height: 14),
                const Text('Shift every caption', style: TextStyle(fontSize: 11.5, color: EdColors.inkMuted, fontWeight: FontWeight.w600)),
                const SizedBox(height: 7),
                Row(children: [nudge('−0.5s', -0.5), nudge('−0.1s', -0.1), nudge('+0.1s', 0.1), nudge('+0.5s', 0.5)]),
                const SizedBox(height: 16),
                Text('Each caption  ·  ${subs.length}', style: const TextStyle(fontSize: 11.5, color: EdColors.inkMuted, fontWeight: FontWeight.w600)),
                const SizedBox(height: 7),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(children: [
                      for (final s in subs)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                          decoration: BoxDecoration(color: _kChip, borderRadius: BorderRadius.circular(12), border: Border.all(color: EdColors.line)),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                            Row(children: [
                              Expanded(
                                child: Text(s.text.isEmpty ? 'Text' : s.text,
                                    maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: EdColors.ink, fontSize: 13.5, fontWeight: FontWeight.w600)),
                              ),
                              GestureDetector(
                                onTap: () { _seek(s.start); setSheet(() {}); },
                                behavior: HitTestBehavior.opaque,
                                child: const Padding(
                                  padding: EdgeInsets.only(left: 8),
                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                    Icon(Icons.my_location_rounded, size: 14, color: _kAccent),
                                    SizedBox(width: 4),
                                    Text('Jump', style: TextStyle(color: _kAccent, fontSize: 12, fontWeight: FontWeight.w600)),
                                  ]),
                                ),
                              ),
                            ]),
                            const SizedBox(height: 9),
                            Row(children: [
                              Expanded(child: _NumFieldLight(
                                label: 'Start s', value: s.start, min: 0, max: dur, decimals: 1,
                                onChanged: (v) { _mutate(() => s.start = v.clamp(0.0, (s.end - 0.2).clamp(0.0, dur))); setSheet(() {}); },
                              )),
                              const SizedBox(width: 10),
                              Expanded(child: _NumFieldLight(
                                label: 'End s', value: s.end, min: 0, max: dur, decimals: 1,
                                onChanged: (v) { _mutate(() => s.end = v.clamp(s.start + 0.2, dur)); setSheet(() {}); },
                              )),
                            ]),
                          ]),
                        ),
                    ]),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(width: double.infinity, child: PrimaryButton(label: 'Done', icon: Icons.check, onPressed: () => Navigator.pop(context))),
              ]),
            ),
          );
        },
      ),
    );
  }

  String _layerDurLabel(Object it) {
    final dur = _duration;
    if (it == 'logo') return 'Full clip';
    double st, en;
    if (it is SubtitleSegment) { st = it.start; en = it.end; }
    else if (it is StickerOverlay) { st = it.start >= 9998 ? 0 : it.start; en = it.end >= 9998 ? dur : it.end; }
    else { return ''; }
    String f(double s) => _fmt(Duration(milliseconds: (s * 1000).round()));
    return '${f(st)} – ${f(en)}';
  }

  Widget _layerThumb(Object it, {double size = 36, bool selected = false}) {
    Widget fallback() => Icon(_layerIcon(it) ?? Icons.broken_image_rounded, color: _layerColor(it), size: size * 0.55);
    Widget inner;
    if (it == 'logo' && _project!.logoPath != null) {
      inner = Image.file(File(_project!.logoPath!), fit: BoxFit.contain, errorBuilder: (_, __, ___) => fallback());
    } else if (it is StickerOverlay && it.isBlur) {
      inner = fallback();
    } else if (it is StickerOverlay) {
      inner = it.emoji != null
          ? Center(child: Text(it.emoji!, style: TextStyle(fontSize: size * 0.55)))
          : Image.file(File(it.path), fit: BoxFit.contain, errorBuilder: (_, __, ___) => fallback());
    } else if (it is SubtitleSegment) {
      final ch = it.text.trim().isEmpty ? 'T' : it.text.trim()[0].toUpperCase();
      inner = Center(child: Text(ch, style: TextStyle(color: Color(it.color), fontWeight: FontWeight.w800, fontSize: size * 0.5)));
    } else {
      inner = const SizedBox();
    }
    return Container(
      width: size, height: size, clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: selected ? _kAccent : EdColors.surface, borderRadius: BorderRadius.circular(8), border: Border.all(color: selected ? _kAccent : EdColors.line)),
      child: inner,
    );
  }

  Widget _layerIconBtn(IconData icon, Color color, VoidCallback onTap) => IconButton(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 3),
        constraints: const BoxConstraints(minWidth: 30, minHeight: 34),
        icon: Icon(icon, color: color, size: 19),
        onPressed: onTap,
      );

  void _toggleLock(Object it) {
    _snapshot();
    setState(() {
      if (it is SubtitleSegment) it.locked = !it.locked;
      else if (it is StickerOverlay) it.locked = !it.locked;
      else _project!.logoLocked = !_project!.logoLocked;
    });
  }

  void _toggleVis(Object it) {
    _snapshot();
    setState(() {
      if (it is SubtitleSegment) it.hidden = !it.hidden;
      else if (it is StickerOverlay) it.hidden = !it.hidden;
      else _project!.logoHidden = !_project!.logoHidden;
    });
  }

  void _deleteLayer(Object it) {
    if (_layerLocked(it)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Layer is locked — unlock it first')));
      return;
    }
    _snapshot();
    setState(() {
      if (it is SubtitleSegment) _project!.subtitles.remove(it);
      else if (it is StickerOverlay) _project!.stickers.remove(it);
      else if (it == 'logo') _project!.logoPath = null;
      if (identical(_selected, it) || (it == 'logo' && _selected == 'logo')) _deselect();
    });
  }

  /// Duplicate any layer in place (generalised from [_duplicateSelected] so the
  /// Layers-panel row + timeline can duplicate without touching global selection).
  void _duplicateLayer(Object it) {
    _snapshot();
    if (it is SubtitleSegment) {
      final s = it.copy();
      s.dy = (s.dy + 0.06).clamp(0.05, 0.95);
      s.z = _topZ();
      setState(() { _project!.subtitles.add(s); _selected = s; });
    } else if (it is StickerOverlay) {
      final s = it.copy();
      s.dx = (s.dx + 0.05).clamp(0.05, 0.95);
      s.dy = (s.dy + 0.05).clamp(0.05, 0.95);
      s.z = _zFor(s);
      setState(() { _project!.stickers.add(s); _selected = s; });
    }
    // logo is a single instance in this model — not duplicable.
  }

  // Timeline drag/resize for one layer (shared by every per-layer track row).
  void _dragLayerTime(Object it, double d, double dur) {
    if (it is SubtitleSegment) {
      final len = it.end - it.start;
      it.start = (it.start + d).clamp(0.0, (dur - len).clamp(0.0, dur));
      it.end = it.start + len;
    } else if (it is StickerOverlay) {
      final end = it.end >= 9998 ? dur : it.end;
      final len = end - it.start;
      it.start = (it.start + d).clamp(0.0, (dur - len).clamp(0.0, dur));
      it.end = it.start + len;
    }
  }

  void _resizeLayerStart(Object it, double d, double dur) {
    if (it is SubtitleSegment) {
      final hi = it.end - 0.3;
      it.start = (it.start + d).clamp(0.0, hi < 0 ? 0.0 : hi);
    } else if (it is StickerOverlay) {
      final end = it.end >= 9998 ? dur : it.end;
      it.end = end; // pin a concrete end before trimming the start
      final hi = it.end - 0.3;
      it.start = (it.start + d).clamp(0.0, hi < 0 ? 0.0 : hi);
    }
  }

  void _resizeLayerEnd(Object it, double d, double dur) {
    if (it is SubtitleSegment) {
      final hi = dur <= 0 ? it.end + 5 : dur;
      final lo = it.start + 0.3;
      it.end = (it.end + d).clamp(lo > hi ? hi : lo, hi);
    } else if (it is StickerOverlay) {
      final end = it.end >= 9998 ? dur : it.end;
      final hi = dur <= 0 ? end + 5 : dur;
      final lo = it.start + 0.3;
      it.end = (end + d).clamp(lo > hi ? hi : lo, hi);
    }
  }

  /// Split (client §4): cut the SELECTED text/sticker at the playhead into two
  /// independent layers (left = start→t, right = t→end). With nothing selected,
  /// splits the single layer under the playhead; if that's ambiguous, guides the
  /// user. The base video is a single clip — use Trim to shorten it.
  void _splitAtPlayhead() {
    final t = _t;
    // Resolve a target: the selection, else the one overlay live at the playhead.
    Object? target = (_selected is SubtitleSegment || _selected is StickerOverlay) ? _selected : null;
    if (target == null) {
      final live = <Object>[
        ..._project!.subtitles.where((s) => !s.hidden && t > s.start + 0.05 && t < s.end - 0.05),
        ..._project!.stickers.where((s) => !s.hidden && t > (s.start >= 9998 ? 0 : s.start) + 0.05 && t < (s.end >= 9998 ? _duration : s.end) - 0.05),
      ];
      if (live.length == 1) target = live.first;
    }
    if (target == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Select a text or sticker layer, then move the playhead inside it to split. (Use Trim for the video.)'),
      ));
      return;
    }
    if (_layerLocked(target)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Layer is locked — unlock it first')));
      return;
    }
    if (target is SubtitleSegment) {
      final seg = target; // final promoted local so it stays typed inside setState
      if (t <= seg.start + 0.05 || t >= seg.end - 0.05) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Move the playhead inside the layer to split it')));
        return;
      }
      _snapshot();
      final right = seg.copy();
      setState(() {
        seg.end = t;
        right.start = t;
        right.z = _topZ();
        _project!.subtitles.add(right);
        _project!.subtitles.sort((a, b) => a.start.compareTo(b.start));
        _selected = right;
      });
    } else if (target is StickerOverlay) {
      final stk = target; // final promoted local
      final end = stk.end >= 9998 ? _duration : stk.end;
      if (t <= stk.start + 0.05 || t >= end - 0.05) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Move the playhead inside the layer to split it')));
        return;
      }
      _snapshot();
      final right = stk.copy();
      setState(() {
        stk.end = t;
        right.start = t;
        right.end = end;
        right.z = _zFor(right);
        _project!.stickers.add(right);
        _selected = right;
      });
    }
    HapticFeedback.selectionClick();
  }

  /// A headline across the top for the whole clip - what a page puts over a
  /// clip before the captions start.
  void _addTitle() {
    _snapshot();
    final dz = _duration;
    final seg = SubtitleSegment(
        text: '', start: 0, end: dz <= 0 ? 3 : dz, fontSize: 78, dx: 0.5, dy: 0.12, bold: true, z: _topZ(),
        kind: 'title');
    setState(() {
      _project!.subtitles.add(seg);
      _project!.subtitles.sort((a, b) => a.start.compareTo(b.start));
      _selected = seg;
    });
    _startTyping(seg);
  }


  // ---------- stickers / emoji ----------
  Future<void> _pickSticker() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image);
    if (res != null && res.files.single.path != null) {
      _addSticker(res.files.single.path!);
    }
  }

  void _addSticker(String path, {String? emoji}) {
    _snapshot();
    // Same near-end guard as text. Keep the 9999 sentinel when duration is unknown
    // (export maps it to outEnd); otherwise back-shift start for a >= 0.5s window.
    final dz = _duration;
    final s0 = dz <= 0 ? _t : _t.clamp(0.0, (dz - 0.5).clamp(0.0, dz));
    final st = StickerOverlay(
      path: path,
      emoji: emoji,
      start: s0,
      end: (dz <= 0 || dz - s0 < 0.5) ? 9999.0 : (s0 + 3).clamp(s0 + 0.5, dz),
      // A picture goes under the words: it is how a scene gets covered up,
      // and on top it covered the subtitles too (client, 2026-12-22). An
      // emoji is decoration and still lands on top.
      z: emoji == null ? _belowTextZ() : _topZ(),
    );
    setState(() {
      _project!.stickers.add(st);
      _selected = st;
    });
  }

  /// A box that blurs the video under it: for the scene that has to be
  /// hidden, with the subtitles left readable on top (client, 2026-12-22).
  /// The part of the clip that is exported, in clip seconds.
  (double, double) get _clipWindow {
    final p = _project!;
    final dz = _duration > 0 ? _duration : p.duration;
    final a = p.trimStart.clamp(0.0, dz).toDouble();
    final b = (p.trimEnd ?? dz).clamp(a, dz).toDouble();
    return (a, b);
  }

  bool _coversClip(StickerOverlay st) {
    final (a, b) = _clipWindow;
    return b > a && st.start <= a + 0.05 && st.end >= b - 0.05;
  }

  /// Sets when a layer shows. [full]: the whole clip. [fromHere]: from the
  /// playhead to the end, or for [seconds] from the playhead. Never shorter
  /// than half a second, never outside the clip.
  void _setLayerTime(StickerOverlay st, {bool full = false, bool fromHere = false, double? seconds}) {
    final (a, b) = _clipWindow;
    if (b - a < 0.5) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The clip is too short to time this.')));
      return;
    }
    double s0, e0;
    if (full) {
      s0 = a;
      e0 = b;
    } else {
      s0 = _t.clamp(a, b - 0.5).toDouble();
      e0 = seconds == null ? b : (s0 + seconds).clamp(s0 + 0.5, b).toDouble();
      if (seconds != null && e0 - s0 < seconds && s0 > a) {
        // near the end: keep the length asked for by starting earlier
        s0 = (e0 - seconds).clamp(a, e0 - 0.5).toDouble();
      }
    }
    if ((st.start - s0).abs() < 0.01 && (st.end - e0).abs() < 0.01) return;
    _mutate(() {
      st.start = s0;
      st.end = e0;
    });
  }

  String _clockOf(double sec) {
    final ds = (sec * 10).round();
    final m = ds ~/ 600, s = (ds % 600) / 10;
    return '$m:${s.toStringAsFixed(1).padLeft(4, '0')}';
  }

  /// When a blur box shows: one-touch choices, then exact start and end.
  Future<void> _openLayerTime(StickerOverlay st) async {
    var snapped = false;
    void snap() { if (!snapped) { _snapshot(); snapped = true; } }
    final (a, b) = _clipWindow;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(builder: (context, setSheet) {
        Widget chip(String label, VoidCallback onTap, {bool on = false}) => ChoiceChip(
              label: Text(label),
              selected: on,
              onSelected: (_) { onTap(); setSheet(() {}); },
              labelStyle: TextStyle(color: on ? EdColors.onBrand : EdColors.ink, fontSize: 13, fontWeight: FontWeight.w600),
              selectedColor: _kAccent,
              backgroundColor: EdColors.surface,
              showCheckmark: false,
              side: BorderSide.none,
            );
        final len = st.end.clamp(a, b) - st.start.clamp(a, b);
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + MediaQuery.of(context).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              const Text('Blur time', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
              const SizedBox(height: 4),
              Text('Shows ${_clockOf(st.start.clamp(a, b))} - ${_clockOf(st.end.clamp(a, b))} (${len.toStringAsFixed(1)} s)',
                  style: const TextStyle(color: EdColors.inkMuted, fontSize: 12.5, fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(height: 14),
              Wrap(spacing: 8, runSpacing: 8, children: [
                chip('Full clip', () => _setLayerTime(st, full: true), on: _coversClip(st)),
                chip('From here to end', () => _setLayerTime(st, fromHere: true)),
                for (final n in const [3, 5, 10]) chip('$n s from here', () => _setLayerTime(st, fromHere: true, seconds: n.toDouble())),
              ]),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: _NumField(key: ValueKey('ls${st.start}'), label: 'Start (s)', value: st.start.clamp(a, b), min: a, max: b, decimals: 1, onChanged: (v) {
                  snap();
                  setSheet(() { st.start = v.clamp(a, st.end - 0.5).toDouble(); setState(() {}); });
                })),
                const SizedBox(width: 10),
                Expanded(child: _NumField(key: ValueKey('le${st.end}'), label: 'End (s)', value: st.end.clamp(a, b), min: a, max: b, decimals: 1, onChanged: (v) {
                  snap();
                  setSheet(() { st.end = v.clamp(st.start + 0.5, b).toDouble(); setState(() {}); });
                })),
              ]),
              const SizedBox(height: 14),
              SizedBox(width: double.infinity, child: PrimaryButton(label: 'Done', icon: Icons.check, onPressed: () => Navigator.pop(context))),
            ]),
          ),
        );
      }),
    );
    if (mounted) setState(() {});
  }

  void _addBlur() {
    _snapshot();
    final dz = _duration;
    final s0 = dz <= 0 ? _t : _t.clamp(0.0, (dz - 0.5).clamp(0.0, dz));
    final st = StickerOverlay(
      path: '',
      start: s0,
      end: (dz <= 0 || dz - s0 < 0.5) ? 9999.0 : (s0 + 3).clamp(s0 + 0.5, dz),
      baseWidthFrac: 0.45,
      boxH: 0.22,
      blur: 0.6,
      z: _belowTextZ(),
    );
    setState(() {
      _project!.stickers.add(st);
      _selected = st;
    });
  }

  static const _emojiSet = [
    '😂','🤣','😭','😍','🥰','😎','🤔','😳','😱','🤯','🥶','🤨','😏','🙄','😤','🤡',
    '🔥','💯','✨','⭐','💥','🎉','🎊','❤️','💔','💀','👀','👍','👎','🙏','👏','🤝',
    '💪','🧠','👑','🚀','⚡','💰','💎','🏆','🎯','📈','🤑','😴','🥳','😇','😈','🤙',
  ];

  /// Rich emoji/sticker library picker — category tabs + grid loaded from R2
  /// (StickerService), with a local-emoji fallback if the catalog is unreachable.
  Future<void> _openEmojiPicker() async {
    final svc = context.read<StickerService>();
    svc.ensureLoaded();
    int tab = 0;
    await showModalBottomSheet(
      context: context,
      backgroundColor: EdColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) {
          return AnimatedBuilder(
            animation: svc,
            builder: (context, _) {
              final cats = svc.categories;
              final useR2 = cats.isNotEmpty;
              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
                  child: Padding(
                  padding: EdgeInsets.fromLTRB(14, 10, 14, 10 + MediaQuery.of(context).viewPadding.bottom),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Center(child: _Grabber()),
                    const Text('Stickers & emoji', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
                    const SizedBox(height: 10),
                    if (svc.loading && !useR2)
                      const SizedBox(height: 280, child: Center(child: CircularProgressIndicator(color: _kAccent)))
                    else if (useR2) ...[
                      // category tabs
                      SizedBox(
                        height: 34,
                        child: ListView(scrollDirection: Axis.horizontal, children: [
                          for (var i = 0; i < cats.length; i++)
                            GestureDetector(
                              onTap: () => setSheet(() => tab = i),
                              child: Container(
                                margin: const EdgeInsets.only(right: 8),
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                                decoration: BoxDecoration(color: tab == i ? _kAccent : _kChip, borderRadius: BorderRadius.circular(18), border: Border.all(color: tab == i ? _kAccent : EdColors.line)),
                                child: Text(cats[i].name, style: TextStyle(color: tab == i ? EdColors.onBrand : EdColors.ink, fontWeight: FontWeight.w600, fontSize: 12.5)),
                              ),
                            ),
                        ]),
                      ),
                      const SizedBox(height: 10),
                      Flexible(
                        child: GridView.count(
                          crossAxisCount: 6,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                          children: [
                            for (final it in cats[tab.clamp(0, cats.length - 1)].items)
                              InkWell(
                                onTap: () { Navigator.pop(context); _addR2Sticker(it); },
                                borderRadius: BorderRadius.circular(10),
                                child: Container(
                                  padding: const EdgeInsets.all(7),
                                  decoration: BoxDecoration(color: _kChip, borderRadius: BorderRadius.circular(10)),
                                  child: Image.network(it.url, fit: BoxFit.contain,
                                      errorBuilder: (_, __, ___) => Center(child: Text(it.emoji ?? '', style: const TextStyle(fontSize: 24)))),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ] else
                      // fallback: local platform emoji set (rendered to PNG)
                      Flexible(
                        child: GridView.count(
                          crossAxisCount: 6, mainAxisSpacing: 6, crossAxisSpacing: 6,
                          children: [
                            for (final e in _emojiSet)
                              InkWell(
                                onTap: () async { Navigator.pop(context); try { final p = await TextRenderService.renderEmojiToPng(e); if (mounted) _addSticker(p, emoji: e); } catch (_) {} },
                                borderRadius: BorderRadius.circular(10),
                                child: Container(decoration: BoxDecoration(color: _kChip, borderRadius: BorderRadius.circular(10)), child: Center(child: Text(e, style: const TextStyle(fontSize: 28)))),
                              ),
                          ],
                        ),
                      ),
                    if (svc.attribution != null)
                      Padding(padding: const EdgeInsets.only(top: 8), child: Text(svc.attribution!, style: const TextStyle(color: EdColors.inkFaint, fontSize: 9.5))),
                  ]),
                ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  /// Downloads the crisp R2 PNG for a picked sticker and adds it to the canvas.
  Future<void> _addR2Sticker(StickerItem it) async {
    try {
      final path = await context.read<StickerService>().download(it);
      if (mounted) _addSticker(path, emoji: it.emoji);
    } catch (_) {
      // fallback to platform-rendered emoji if download fails
      if (it.emoji != null) {
        try { final p = await TextRenderService.renderEmojiToPng(it.emoji!); if (mounted) _addSticker(p, emoji: it.emoji); } catch (_) {}
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not add sticker')));
      }
    }
  }

  /// Animation preset picker ("caption looks") + in/out fade timing for the
  /// selected text or sticker overlay. Tapping a preset previews it live.
  Future<void> _openFadeSheet() async {
    final sel = _selected;
    if (sel is! SubtitleSegment && sel is! StickerOverlay) return;
    double getFI() => sel is SubtitleSegment ? sel.fadeIn : (sel as StickerOverlay).fadeIn;
    double getFO() => sel is SubtitleSegment ? sel.fadeOut : (sel as StickerOverlay).fadeOut;
    void setFI(double v) => sel is SubtitleSegment ? sel.fadeIn = v : (sel as StickerOverlay).fadeIn = v;
    void setFO(double v) => sel is SubtitleSegment ? sel.fadeOut = v : (sel as StickerOverlay).fadeOut = v;
    OverlayAnim getAnim() => sel is SubtitleSegment ? sel.anim : (sel as StickerOverlay).anim;
    void setAnim(OverlayAnim a) => sel is SubtitleSegment ? sel.anim = a : (sel as StickerOverlay).anim = a;
    final segStart = sel is SubtitleSegment ? sel.start : ((sel as StickerOverlay).start >= 9998 ? 0.0 : sel.start);
    var snapped = false;
    void snap() { if (!snapped) { _snapshot(); snapped = true; } }
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: SingleChildScrollView(
            child: Padding(
            padding: EdgeInsets.fromLTRB(16, 10, 16, 18 + MediaQuery.of(context).viewPadding.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              const Text('Animation', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
              const SizedBox(height: 4),
              Text('Pick a caption look — tap to preview.', style: const TextStyle(color: EdColors.inkMuted, fontSize: 12)),
              const SizedBox(height: 12),
              SizedBox(
                height: 168,
                child: GridView.count(
                  crossAxisCount: 5,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.82,
                  children: [
                    for (final a in OverlayAnim.values)
                      GestureDetector(
                        onTap: () {
                          snap();
                          setSheet(() { setAnim(a); });
                          setState(() {});
                          _previewAnimFrom(segStart); // play the entry so the user sees it
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            color: getAnim() == a ? _kAccent : _kChip,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: getAnim() == a ? _kAccent : EdColors.line),
                          ),
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(a.icon, color: getAnim() == a ? EdColors.onBrand : EdColors.inkMuted, size: 22),
                            const SizedBox(height: 5),
                            Text(a.label, style: TextStyle(color: getAnim() == a ? EdColors.onBrand : EdColors.ink, fontSize: 10, fontWeight: FontWeight.w500)),
                          ]),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text('Fade', style: TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w600, fontSize: 12.5)),
              const SizedBox(height: 6),
              _fadeRow('Fade in', getFI(), (v) { snap(); setSheet(() { setFI(v); setState(() {}); }); }),
              _fadeRow('Fade out', getFO(), (v) { snap(); setSheet(() { setFO(v); setState(() {}); }); }),
              const SizedBox(height: 12),
              SizedBox(width: double.infinity, child: PrimaryButton(label: 'Done', icon: Icons.check, onPressed: () => Navigator.pop(context))),
            ]),
          ),
          ),
        ),
      ),
    );
  }

  /// Seeks to just before the overlay's start and plays ~1.2s so the entry
  /// animation is visible as a live preview.
  void _previewAnimFrom(double startSec) {
    final vc = _vc;
    if (vc == null) return;
    final to = (startSec - 0.05).clamp(0.0, _duration);
    vc.seekTo(Duration(milliseconds: (to * 1000).round()));
    vc.play();
    Future.delayed(const Duration(milliseconds: 1300), () { if (mounted && vc.value.isInitialized) vc.pause(); });
    setState(() {});
  }

  Widget _fadeRow(String label, double value, ValueChanged<double> onChanged) => Row(children: [
        SizedBox(width: 78, child: Text(label, style: const TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w500, fontSize: 13))),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(activeTrackColor: _kAccent, thumbColor: Colors.white, inactiveTrackColor: EdColors.line, trackHeight: 4, overlayColor: _kAccent.withOpacity(0.15), thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5, elevation: 1.5), overlayShape: const RoundSliderOverlayShape(overlayRadius: 16)),
            child: Slider(value: value.clamp(0, 2), min: 0, max: 2, divisions: 20, onChanged: onChanged),
          ),
        ),
        SizedBox(width: 44, child: Text('${value.toStringAsFixed(1)}s', textAlign: TextAlign.right, style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w500, fontSize: 12, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]))),
      ]);

  void _mutate(VoidCallback fn) {
    _snapshot();
    setState(fn);
  }

  /// Export settings sheet — resolution + fps (client-requested "export at
  /// 720p/1080p, 30/60fps"). Returns true if the user hit Export.
  Future<bool> _openExportSettings() async {
    final p = _project!;
    return await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: EdColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(builder: (context, setSheet) {
        Widget optRow<T>(String title, List<(String, T)> options, T current, ValueChanged<T> onPick) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 8),
                Row(children: [
                  for (final o in options)
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setSheet(() => onPick(o.$2)),
                        child: Container(
                          margin: const EdgeInsets.only(right: 10),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: current == o.$2 ? _kAccent : _kChip,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: current == o.$2 ? _kAccent : EdColors.line),
                          ),
                          child: Text(o.$1, style: TextStyle(color: current == o.$2 ? EdColors.onBrand : EdColors.ink, fontWeight: FontWeight.w700, fontSize: 14)),
                        ),
                      ),
                    ),
                ]),
                const SizedBox(height: 18),
              ],
            );
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(context).viewPadding.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              const Text('Export settings', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 17)),
              const SizedBox(height: 4),
              Text('Saves to your Gallery', style: const TextStyle(color: EdColors.inkMuted, fontSize: 12)),
              const SizedBox(height: 18),
              optRow<int>('Quality', const [('720p', 720), ('1080p', 1080)], p.resolution.shortEdge,
                  (v) => p.resolution = v == 720 ? ExportResolution.p720 : ExportResolution.p1080),
              optRow<int>('Frame rate', const [('30 fps', 30), ('60 fps', 60)], p.fps, (v) => p.fps = v),
              // Watermark (design places it in export settings)
              Row(children: [
                const Text('Watermark', style: TextStyle(color: EdColors.ink, fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(width: 6),
                Text(_hasPlan ? (p.watermarkOn ? 'On' : 'Off') : 'On — included in free exports',
                    style: const TextStyle(color: EdColors.inkMuted, fontSize: 12)),
                const Spacer(),
                Switch(
                  value: p.watermarkOn,
                  activeColor: _kAccent,
                  onChanged: _hasPlan ? (v) => setSheet(() => p.watermarkOn = v) : null,
                ),
              ]),
              const SizedBox(height: 14),
              // An export no longer closes the clip: it can be edited and
              // exported again (client, 2026-12-22).
              const Text('Your edit stays saved. You can change it and export again.',
                  style: TextStyle(color: EdColors.inkMuted, fontSize: 12.5, height: 1.4)),
              const SizedBox(height: 14),
              SizedBox(width: double.infinity, child: PrimaryButton(label: 'Export now', icon: Icons.ios_share, onPressed: () => Navigator.pop(context, true))),
              const SizedBox(height: 8),
            ]),
          ),
        );
      }),
    ) ?? false;
  }

  /// The text each preset ships with. A layer still carrying its default was
  /// never filled in, and that is the usual reason an exported clip looks
  /// unfinished — a "@yourpage" sitting in the corner of a finished video.
  static const Map<String, String> kPlaceholderText = {
    'logo': '@yourpage',
    'handle': '@yourpage',
    'cta': 'Follow for more',
    'outro': 'Thanks for watching',
  };

  /// Visible layers that would burn into the export still saying nothing, or
  /// still saying whatever the preset put there. Hidden layers are left out:
  /// hiding one is a decision, not an oversight.
  List<SubtitleSegment> _unfilledLayers() {
    final out = <SubtitleSegment>[];
    for (final s in _project!.subtitles) {
      if (s.hidden) continue;
      final t = s.text.trim();
      // drafts made before the logo took over the handle say @yourhandle
      if (t.isEmpty || t == kPlaceholderText[s.kind] || (s.kind == 'handle' && t == '@yourhandle')) out.add(s);
    }
    return out;
  }

  /// Checks the project over before the render starts, as the build contract
  /// asks. Returns true to go ahead — including when the user chooses to export
  /// anyway, because this warns rather than blocks: a placeholder is sometimes
  /// exactly what someone wants in a draft.
  /// What a free export must carry before it can start.
  ///
  /// A free clip goes out with the app's mark and the page's handle on it —
  /// that is what makes it free. Checked here rather than at render time so
  /// the author is told before they wait for an encode, and offered the one
  /// thing that fixes it.
  Future<bool> _confirmFreeRequirements() async {
    if (_hasPlan) return true;
    if (!_project!.watermarkOn) setState(() => _project!.watermarkOn = true);
    if (_handleLayer != null) return true;
    final add = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
            color: EdColors.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
        padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Center(child: _Grabber()),
          const SizedBox(height: 6),
          const Text('Add your logo to export',
              style: TextStyle(color: EdColors.ink, fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text(
              'Free exports carry the page they came from. Type your page name as your logo and it goes '
              'on the clip. You can place and style it like any other layer.',
              style: TextStyle(color: EdColors.inkMuted, fontSize: 12.5, height: 1.4)),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: PrimaryButton(
                label: 'Add logo',
                icon: Icons.alternate_email_rounded,
                onPressed: () => Navigator.pop(ctx, true)),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Not now', style: TextStyle(color: EdColors.inkMuted)),
            ),
          ),
        ]),
      ),
    );
    if (add == true && mounted) _addUsername();
    return false;
  }

  Future<bool> _confirmBeforeExport() async {
    final unfilled = _unfilledLayers();
    if (unfilled.isEmpty) return true;
    final go = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(color: EdColors.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
        padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Center(child: _Grabber()),
          const SizedBox(height: 6),
          Text(unfilled.length == 1
              ? 'One layer still has placeholder text'
              : '${unfilled.length} layers still have placeholder text',
              style: const TextStyle(color: EdColors.ink, fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(unfilled.length == 1
              ? 'It will appear in the finished video exactly as it is. Tap it to edit.'
              : 'They will appear in the finished video exactly as they are. Tap one to edit it.',
              style: const TextStyle(color: EdColors.inkMuted, fontSize: 12.5, height: 1.4)),
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.3),
            child: SingleChildScrollView(
              child: Column(children: [
                for (final s in unfilled)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: _kChip,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: EdColors.line),
                    ),
                    child: ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                      horizontalTitleGap: 10,
                      leading: Icon(_kindMeta(s.kind).$3, size: 20, color: _layerColor(s)),
                      title: Text(_kindMeta(s.kind).$2,
                          style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 14)),
                      subtitle: Text(s.text.trim().isEmpty ? 'Empty' : s.text.trim(),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: EdColors.inkFaint, fontSize: 11.5, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()])),
                      trailing: const Icon(Icons.chevron_right_rounded, color: EdColors.chevron, size: 22),
                      // jump straight to the offending layer instead of making
                      // the user hunt for it
                      onTap: () {
                        Navigator.pop(ctx, false);
                        setState(() => _selected = s);
                        _seek(s.start);
                        _startTyping(s);
                      },
                    ),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => Navigator.pop(ctx, false),
                style: OutlinedButton.styleFrom(
                    foregroundColor: EdColors.ink,
                    side: const BorderSide(color: EdColors.line),
                    padding: const EdgeInsets.symmetric(vertical: 14)),
                child: const Text('Go back'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: PrimaryButton(
                label: 'Export anyway',
                icon: Icons.ios_share,
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ),
          ]),
        ]),
      ),
    );
    return go ?? false;
  }

  /// What the user sees the moment a render finishes. Posting is the point of
  /// the whole flow, so it is the button under the thumb — not a line of text
  /// telling them where the file went and leaving them to find it.
  Future<void> _showExportDone(ExportResult res) async {
    EmojiFx.rain(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(color: EdColors.bg, borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
        padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Center(child: _Grabber()),
          const SizedBox(height: 8),
          Row(children: [
            Container(
              width: 38, height: 38,
              decoration: BoxDecoration(color: EdColors.okBg, borderRadius: BorderRadius.circular(10)),
              child: const Icon(Icons.check_rounded, color: EdColors.okText, size: 22),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text('Your video is ready',
                style: TextStyle(color: EdColors.ink, fontSize: 16, fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 10),
          Text(
            res.savedToGallery
                ? 'Saved to your Gallery and My Clips.'
                : 'Saved to My Clips.',
            style: const TextStyle(color: EdColors.inkMuted, fontSize: 12.5, height: 1.4),
          ),
          const SizedBox(height: 16),
          // watch it before sending it anywhere
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => ExportPlayer.open(ctx, res.path),
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Play video'),
              style: OutlinedButton.styleFrom(
                  foregroundColor: EdColors.ink,
                  side: const BorderSide(color: EdColors.lineStrong),
                  padding: const EdgeInsets.symmetric(vertical: 14)),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: PrimaryButton(
              label: 'Share',
              icon: Icons.ios_share,
              onPressed: () async {
                try {
                  await Share.shareXFiles([XFile(res.path)], text: 'Made with ClipCart');
                } catch (_) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(content: Text('Could not open sharing. The video is saved in My Clips.')),
                    );
                  }
                }
              },
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: () => Navigator.pop(ctx),
              style: OutlinedButton.styleFrom(
                  foregroundColor: EdColors.ink,
                  side: const BorderSide(color: EdColors.line),
                  padding: const EdgeInsets.symmetric(vertical: 14)),
              child: const Text('Done'),
            ),
          ),
        ]),
      ),
    );
  }

  /// Offer to send what went wrong, and send it to support if asked.
  ///
  /// A render runs on the phone and pulls its source straight from storage, so
  /// a failure leaves nothing on our side at all: the last time a client's
  /// export failed there was no record anywhere, and all they could tell us
  /// was that it failed. This puts the encoder's own reason, the settings it
  /// was given and the build it ran on into their support thread, where it can
  /// be read.
  void _offerFailureReport(String message, String diagnostic) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 8),
      action: diagnostic.isEmpty
          ? null
          : SnackBarAction(
              label: 'Send report',
              onPressed: () => _sendFailureReport(diagnostic),
            ),
    ));
  }

  Future<void> _sendFailureReport(String diagnostic) async {
    final messenger = ScaffoldMessenger.of(context);
    final support = context.read<SupportService>();
    var device = '';
    try {
      final info = await PackageInfo.fromPlatform();
      device = 'app ${info.version} (${info.buildNumber})';
      if (Platform.isAndroid) {
        final a = await DeviceInfoPlugin().androidInfo;
        device = '$device · ${a.manufacturer} ${a.model} · Android ${a.version.release}';
      }
    } catch (_) {/* the encoder's reason matters more than the handset */}
    final clip = widget.clip?.title ?? widget.title ?? 'clip';
    try {
      await support.send('Export failed on "$clip"\n$device\n\n$diagnostic');
      messenger.showSnackBar(const SnackBar(
        content: Text('Report sent. We can see what went wrong now.'),
        behavior: SnackBarBehavior.floating,
      ));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(
        content: Text("Couldn't send the report. Check your connection and try again."),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  Future<void> _export() async {
    // Quota/Pro gating only applies to catalog clips (there's a creator to pay
    // and a server-side monthly quota). A picked local file (widget.clip == null)
    // is the user's own content with no creator to pay, so it stays ungated.
    // Required-field validation before the render starts (build contract,
    // phase 6). It warns and lets the user through; it does not block.
    if (!await _confirmFreeRequirements()) return;
    if (!await _confirmBeforeExport()) return;
    if (!await _openExportSettings()) return;
    setState(() => _busy = true);
    // Progress dialog with a REAL bar driven by FFmpeg frame statistics (honest
    // progress — no fake loop). Capture the ROOT navigator so we always pop the
    // dialog itself (never the editor screen), and block the Android back button.
    final rootNav = Navigator.of(context, rootNavigator: true);
    final progress = ValueNotifier<double>(0.0);
    final phase = ValueNotifier<String>('Preparing…');
    var dialogOpen = true;
    // A full screen rather than a dialog: this is what the app is for the next
    // half-minute, and it has to say which clip, how far, how much longer and
    // how to stop — none of which fits behind a scrim.
    rootNav.push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      // pushed on the root navigator, so it does not inherit the editor's stage theme
      builder: (_) => Theme(data: buildStageTheme(), child: AnnotatedRegion<SystemUiOverlayStyle>(value: kStageOverlay, child: ExportProgressScreen(
        progress: progress,
        phase: phase,
        title: (widget.title ?? widget.clip?.title ?? widget.resume?.name ?? 'Your clip').trim(),
        // the clip's own thumbnail; the project's base path is an .mp4 and
        // decodes to nothing but an empty dark hole
        posterUrl: widget.clip?.thumb ?? widget.resume?.thumb,
        onCancel: ExportService.cancel,
      ))),
    )).then((_) => dialogOpen = false);
    void closeProgress() {
      if (dialogOpen) {
        dialogOpen = false;
        rootNav.pop();
      }
    }
    String? renderSrc; // full-res original, app-private, lives only for this render
    try {
      // One honest bar for the whole job: fetching the original for the render
      // fills the first 30% (never named as a download), the render the rest.
      const fetchShare = 0.3;
      if (widget.clip != null) {
        renderSrc = await context.read<CatalogService>().rawFileForExport(
          widget.clip!.id,
          onProgress: (r, t) { if (t > 0) progress.value = (fetchShare * r / t).clamp(0.01, fetchShare); },
        );
        phase.value = 'Export in progress';
      } else {
        phase.value = 'Export in progress';
      }
      final base = widget.clip != null ? fetchShare : 0.0;
      final res = await ExportService().export(_project!, sourcePath: renderSrc,
          onProgress: (v) => progress.value = base + (1 - base) * v);
      // My Clips shows the clip's name, not a timestamp: write it beside the file.
      final exportTitle = (widget.title ?? widget.clip?.title ?? widget.resume?.name ?? '').trim();
      if (exportTitle.isNotEmpty && res.path.endsWith('.mp4')) {
        try { await File('${res.path.substring(0, res.path.length - 4)}.txt').writeAsString(exportTitle); } catch (_) {}
      }
      // The credit was spent when the clip was opened. An export no longer
      // closes it (client, 2026-12-22): the draft stays, and the clip can be
      // edited and exported again without another credit. The server only
      // notes the first export; a failure there costs the customer nothing.
      final clipId = widget.clip?.id ?? widget.resume?.clipId;
      if (clipId != null) {
        try { await context.read<CatalogService>().finalizeExport(clipId); } catch (_) {}
      }
      if (await _saveProject() && mounted) setState(() => _lastSaved = DateTime.now());
      closeProgress();
      if (mounted) await _showExportDone(res);
    } on ExportCancelled {
      closeProgress();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Export stopped. Your edit is still here.')),
        );
      }
      return;
    } on DioException catch (e) {
      closeProgress();
      final d = e.response?.data;
      final detail = d is Map ? d['detail'] : null;
      final msg = e.response?.statusCode == 401
          ? 'You have been signed out. Sign in again and try the export.'
          : detail is Map && detail['message'] != null
              ? detail['message'].toString()
              : 'Could not load the clip. Check your connection and try again.';
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } on ExportFailure catch (e) {
      closeProgress();
      _offerFailureReport(e.message, e.diagnostic);
    } catch (e) {
      closeProgress();
      // whatever this was, it is not something to read: the detail belongs in
      // the report, which is where it can be acted on
      debugPrint('[export] $e');
      _offerFailureReport(
        'Export failed. Your edit is still here — try again.',
        'Export failed before the encoder finished\n\n$e\n\n${ExportService.lastFailure}',
      );
    } finally {
      // the original never outlives the render
      if (renderSrc != null) { try { File(renderSrc).deleteSync(); } catch (_) {} }
      context.read<CatalogService>().purgeRenderCache();
      progress.dispose();
      phase.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _project != null && _vc != null && _vc!.value.isInitialized;
    if (!ready) {
      return Scaffold(
        backgroundColor: _kBg,
        appBar: AppBar(backgroundColor: _kBg, foregroundColor: EdColors.ink, title: Text(widget.title ?? 'Editor')),
        body: Center(
          child: _defaultFont == null
              ? const CircularProgressIndicator(color: _kAccent)
              : Column(mainAxisSize: MainAxisSize.min, children: [
                  if (_error == null) ...[
                    // honest progress while the full-quality base clip downloads
                    // (these are 15-80 MB originals — a bare spinner read as "stuck")
                    SizedBox(
                      width: 56, height: 56,
                      child: CircularProgressIndicator(
                        value: _dlProgress,
                        strokeWidth: 4,
                        color: _kAccent,
                        backgroundColor: _dlProgress == null ? null : EdColors.line,
                      ),
                    ),
                    const SizedBox(height: 18),
                  ],
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Text(
                      _error ?? 'Preparing your clip…',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: EdColors.inkMuted, height: 1.45),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (_error != null && widget.clip != null)
                    SizedBox(width: 220, child: PrimaryButton(label: 'Retry', icon: Icons.refresh, onPressed: _retry)),
                  if (_error != null && widget.clip != null) const SizedBox(height: 10),
                  // "Choose video" only when there is nothing to load (no catalog clip,
                  // no author file) or loading failed — not while one is mid-load.
                  if ((widget.clip == null && !widget.isAuthoring) || _error != null)
                    SizedBox(width: 220, child: PrimaryButton(label: 'Choose video', icon: Icons.video_library, onPressed: _pickClip)),
                ]),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // Back peels one layer of UI first (typing → panel/selection) and only
        // leaves the editor when nothing is open — the standard editor expectation.
        if (_typing) { _doneTyping(); return; }
        if (_fullPreview) { _setFullPreview(false); return; }
        if (_selected != null) { setState(_deselect); return; }
        await _leave();
      },
      child: Scaffold(
      backgroundColor: _kBg,
      appBar: _fullPreview ? null : AppBar(
        backgroundColor: _kBg,
        foregroundColor: EdColors.ink,
        elevation: 0,
        titleSpacing: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: EdColors.ink),
          onPressed: _leave,
        ),
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(widget.title ?? 'Editor', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: EdColors.ink)),
          if (_savedLabel.isNotEmpty)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 5, height: 5, decoration: const BoxDecoration(color: EdColors.greenDot, shape: BoxShape.circle)),
              const SizedBox(width: 5),
              Text(_savedLabel, style: const TextStyle(fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()], fontSize: 10.5, color: EdColors.inkMuted, fontWeight: FontWeight.w500)),
            ]),
        ]),
        actions: [
          // The export quality, where it can be seen before exporting
          // (client design, 2026-12-22). The export sheet still offers it.
          if (!widget.isAuthoring)
            PopupMenuButton<int>(
              tooltip: 'Export quality',
              initialValue: _project!.resolution.shortEdge,
              color: EdColors.surface,
              onSelected: (v) => _mutate(() => _project!.resolution = v == 720 ? ExportResolution.p720 : ExportResolution.p1080),
              itemBuilder: (_) => [
                for (final r in ExportResolution.all)
                  PopupMenuItem<int>(value: r.shortEdge, child: Text(r.label, style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600))),
              ],
              child: Container(
                height: 36,
                padding: const EdgeInsets.only(left: 10, right: 4),
                decoration: BoxDecoration(color: _kChip, borderRadius: BorderRadius.circular(10), border: Border.all(color: EdColors.line)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(_project!.resolution.label, style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w700, fontSize: 12.5)),
                  const Icon(Icons.arrow_drop_down_rounded, color: EdColors.ink, size: 20),
                ]),
              ),
            ),
          // Undo/Redo/Select/Delete now live on the transport row (client §4).
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: SizedBox(
              width: widget.isAuthoring ? 124 : 104,
              child: widget.isAuthoring
                  // Author mode hands the layer set back to the upload form; there
                  // is nothing to render here — the customer exports, not the author.
                  ? PrimaryButton(label: 'Save layers', icon: Icons.layers_rounded, onPressed: _saveAuthorLayers)
                  : PrimaryButton(label: 'Export', icon: Icons.ios_share, loading: _busy, onPressed: _busy ? null : _export),
            ),
          ),
        ],
      ),
      // Don't use SafeArea here — the control-deck panel paints its own colour
      // behind the nav bar (bottom padding = viewPadding.bottom) so there is no
      // black gap, and _toolbar/_inlineTextEditor already add the bottom inset.
      body: Column(
        children: [
          // RepaintBoundary: dragging a layer on the canvas must not repaint the
          // deck, and scrubbing the timeline must not re-rasterize the canvas.
          Expanded(child: SafeArea(top: false, bottom: false, child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(child: _canvas()),
            if (_fullPreview) _skipBadge(),
          ]))),
          if (_typing)
            _inlineTextEditor()
          else if (_fullPreview)
            RepaintBoundary(child: _fullBar())
          else
            // Compact control deck — playbar + timeline + the property panel. The
            // panel handles its own bottom (gesture) inset, so no extra padding here.
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RepaintBoundary(child: _playbar()),
                RepaintBoundary(child: _timeline()),
                RepaintBoundary(child: _toolbar()),
              ],
            ),
        ],
      ),
      ),
    );
  }

  // ---------- canvas ----------
  Widget _canvas() {
    final nativeAr = _vc!.value.aspectRatio == 0 ? 9 / 16 : _vc!.value.aspectRatio;
    // When an aspect crop is chosen, the CANVAS itself becomes that ratio and the
    // video is cover-cropped to fill it — so the editor shows the REAL cropped
    // result live (client: "actual crop hoke editor mai dikhna chahiye"), and
    // overlays are positioned on the cropped frame = perfectly WYSIWYG with export.
    final canvasAr = _project!.aspect.ratio ?? nativeAr;
    return Center(
      child: AspectRatio(
        aspectRatio: canvasAr,
        child: LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth, h = box.maxHeight;
            // video→canvas px scale: the cropped frame height maps to the source
            // crop height. With a crop, the visible source height = min(ih, iw/ar).
            final srcW = _vc!.value.size.width == 0 ? 720.0 : _vc!.value.size.width;
            final srcH = _vc!.value.size.height == 0 ? 1280.0 : _vc!.value.size.height;
            // video px -> canvas px, measured on the output frame the export
            // renders (VideoGeometry.frameIn): the crop for Fill, the padded
            // box for Fit
            // screen px per text unit: the frame on screen stands for a
            // kRefFrameHeight-tall one (pixels = size x frame height / ref)
            final frame = VideoGeometry.frameIn(srcW, srcH, _project!.aspect.ratio, _project!.videoFitContain);
            final scale = _project!.textUnits == 1 ? h / kRefFrameHeight : h / frame.h;
            final geo = _geo();
            final look = VideoLook.byId(_project!.lookId);
            return ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: _vc!,
              builder: (context, v, _) {
                final t = v.position.inMilliseconds / 1000.0;
                // A selected layer stays on screen outside its time so it can be edited,
                // but only while paused: playing, it showed behind the layer whose
                // turn it was (client, 2026-12-22).
                final subs = _project!.subtitles.where((s) => !s.hidden && ((!v.isPlaying && identical(_selected, s)) || (t >= s.start && t <= s.end)));
                final stks = _project!.stickers.where((s) => !s.hidden && ((!v.isPlaying && identical(_selected, s)) || (t >= s.start && t <= s.end)));
                // blur boxes and pictures stay under the text whatever their z
                // (old drafts, a reordered layer); the export orders the same way
                final overlays = <(bool, double, Widget)>[
                  for (final s in subs) (false, s.z, _subOverlay(s, w, h, scale, t)),
                  for (final s in stks) (s.underText, s.z, _stickerOverlay(s, w, h, t)),
                  if (_project!.logoPath != null && !_project!.logoHidden) (false, _project!.logoZ, _logoOverlay(w, h)),
                ];
                sortLayers(overlays, (e) => e.$1, (e) => e.$2);
                return Stack(
                  key: _canvasKey,
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      onDoubleTapDown: _fullPreview ? (d) => _doubleTapX = d.localPosition.dx : null,
                      onDoubleTap: _fullPreview ? () => _skip(_doubleTapX < w / 2 ? -5 : 5) : null,
                      onTap: () {
                        // tap on empty canvas: if something is selected, just deselect
                        // (lets the user "finish" one edit and start another); else play/pause.
                        if (_selected != null) {
                          setState(_deselect);
                        } else {
                          _togglePlay();
                        }
                      },
                      // Pan/zoom the VIDEO inside the frame (client: "video ko scale +
                      // position karne ka option"). Active only when no overlay is
                      // selected so it never fights an overlay drag. Two-finger pinch
                      // zooms; one/two-finger drag pans. Baked into export identically.
                      onScaleStart: _selected == null ? (d) {
                        _gestureSnapped = false;
                        _gScale = _project!.videoScale;
                        _gDx = _project!.videoDx;
                        _gDy = _project!.videoDy;
                      } : null,
                      onScaleUpdate: _selected == null ? (d) => setState(() {
                        if (d.scale == 1.0 && d.focalPointDelta == Offset.zero) return;
                        if (!_gestureSnapped) { _snapshot(); _gestureSnapped = true; }
                        // Pinch scales the video 0.25×–4×: below 1 shrinks it and
                        // shows the background around it (client: "scale down").
                        final ns = (_gScale * d.scale).clamp(0.25, 4.0);
                        _project!.videoScale = ns;
                        // Pan range = croppable margin (zoomed in) OR the empty gap
                        // (scaled down) — either way clamp so it can't fly off-frame.
                        // focalPointDelta is since the last update, so the
                        // pan has to be added up: added to the starting
                        // position instead, it never got further than one
                        // frame's movement and the video would not move
                        final lim = _videoPanLimits(ns);
                        _gDx = (_gDx + d.focalPointDelta.dx / w).clamp(-lim.x, lim.x).toDouble();
                        _gDy = (_gDy + d.focalPointDelta.dy / h).clamp(-lim.y, lim.y).toDouble();
                        _project!.videoDx = _gDx;
                        _project!.videoDy = _gDy;
                        _hint = 'Video ${(ns * 100).round()}%';
                      }) : null,
                      onScaleEnd: _selected == null ? (_) => setState(() { _gestureSnapped = false; _hint = null; }) : null,
                      // Cover-crop the video into the (possibly cropped) canvas so the
                      // editor shows exactly what exports. ClipRect keeps overflow out.
                      // videoScale/videoDx/videoDy apply the user's pan+zoom on top.
                      // 'fit' letterboxes the whole video onto a bg fill; 'fill'
                      // cover-crops. Scale/reposition apply to both.
                      child: RepaintBoundary(
                        child: ClipRect(
                        child: ColoredBox(
                          // User-controllable frame background (fill gap / letterbox).
                          color: Color(_project!.videoBgColor),
                          child: Transform.translate(
                            // same resolver the exporter uses, so the pan is
                            // clamped identically on both sides
                            offset: Offset(geo.panPixelsX(w), geo.panPixelsY(h)),
                            child: Transform.scale(
                              scale: geo.effectiveScale,
                              child: FittedBox(
                                fit: _project!.videoFitContain ? BoxFit.contain : BoxFit.cover,
                                clipBehavior: Clip.hardEdge,
                                child: SizedBox(
                                  width: _vc!.value.size.width == 0 ? 720 : _vc!.value.size.width,
                                  height: _vc!.value.size.height == 0 ? 1280 : _vc!.value.size.height,
                                  // the look grades the video and nothing else:
                                  // not the letterbox fill, not the overlays -
                                  // the same place the export applies it
                                  // The scrub frame goes INSIDE this box, so it
                                  // inherits the same fit, pan and zoom as the
                                  // video and lands on exactly the same pixels.
                                  child: () {
                                    final painted = ValueListenableBuilder<File?>(
                                      valueListenable: _scrubFrame,
                                      child: VideoPlayer(_vc!),
                                      builder: (context, f, child) => f == null
                                          ? child!
                                          : Stack(fit: StackFit.expand, children: [
                                              child!,
                                              // gapless: hold the last thumbnail
                                              // until the next one has decoded,
                                              // or the scrub flickers white
                                              Image.file(f,
                                                  fit: BoxFit.fill,
                                                  gaplessPlayback: true,
                                                  filterQuality: FilterQuality.low),
                                            ]),
                                    );
                                    return look.isIdentity
                                        ? painted
                                        : ColorFiltered(
                                            colorFilter: ColorFilter.matrix(look.matrix),
                                            child: painted,
                                          );
                                  }(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      ),
                    ),
                    ...overlays.map((e) => e.$3),
                    if (_snapX) Positioned(left: w / 2 - 0.5, top: 0, bottom: 0, child: const IgnorePointer(child: SizedBox(width: 1, child: ColoredBox(color: Color(0x880E9E6E))))),
                    if (_snapY) Positioned(top: h / 2 - 0.5, left: 0, right: 0, child: const IgnorePointer(child: SizedBox(height: 1, child: ColoredBox(color: Color(0x880E9E6E))))),
                    if (_hint != null)
                      Positioned(
                        top: 12,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(color: Colors.black.withOpacity(0.72), borderRadius: BorderRadius.circular(20)),
                              child: Text(_hint!, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13, letterSpacing: 0.5)),
                            ),
                          ),
                        ),
                      ),
                    // App watermark (a plan turns it off via the 'Mark' tool).
                    // Inset a tenth of the PICTURE from the picture's own
                    // edge: eight pixels from the frame put it on a letterbox
                    // bar, off the video entirely, where it marks nothing.
                    if (_project!.watermarkOn)
                      () {
                        final r = geo.contentRect(nativeAr);
                        return Positioned(
                          right: w * (1 - r.left - r.width) + w * r.width * kWatermarkInset,
                          bottom: h * (1 - r.top - r.height) + h * r.height * kWatermarkInset,
                          child: IgnorePointer(child: Text('ClipCart',
                            style: TextStyle(color: Colors.white.withOpacity(0.55),
                              fontSize: (h * r.height * 0.030).clamp(9, 20),
                              fontWeight: FontWeight.w800, letterSpacing: 0.3,
                              shadows: const [Shadow(color: Colors.black54, blurRadius: 3)]))),
                        );
                      }(),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  /// The share of the frame a layer's centre can travel along one axis while
  /// the whole layer stays on the frame.
  static (double, double) _insideRange(double extent, double frame) {
    if (frame <= 0 || extent >= frame) return (0.5, 0.5);
    final half = extent / 2 / frame;
    return (math.max(0.03, half), math.min(0.97, 1 - half));
  }

  /// The size of the layer being dragged, read when the drag starts. The text
  /// stays on the frame, so its centre can only travel as far as its own
  /// width allows - and a drag has to know that to move the moment the
  /// finger does.
  Size _gBox = Size.zero;

  Widget _subOverlay(SubtitleSegment s, double w, double h, double scale, double t) {
    final selected = identical(_selected, s);
    final text = LayerTextBox(seg: s, scale: scale, frameWidth: w, outline: selected ? _kAccent : null);
    return CenterInside(
      dx: s.dx,
      dy: s.dy,
      child: HandleStack(frame: Size(w, h), centre: Offset(s.dx * w, s.dy * h), inside: true, children: [
        Builder(builder: (box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _selected = s),
          onScaleStart: (d) {
            setState(() => _selected = s);
            _gestureSnapped = false;
            _gBox = (box.findRenderObject() as RenderBox?)?.size ?? Size.zero;
            // start from where the layer is drawn, which for a layer pushed
            // against an edge is not where its stored centre says
            _gDx = keepInside(s.dx * w, _gBox.width, w) / w;
            _gDy = keepInside(s.dy * h, _gBox.height, h) / h;
            _gScale = s.scale;
            _gRot = s.rotation;
          },
          onScaleUpdate: (d) => setState(() {
            if (s.locked) return; // locked layer: no move/scale/rotate
            if (!_gestureSnapped) {
              _snapshot();
              _gestureSnapped = true;
            }
            final (x0, x1) = _insideRange(_gBox.width, w);
            final (y0, y1) = _insideRange(_gBox.height, h);
            _gDx = (_gDx + d.focalPointDelta.dx / w).clamp(x0, x1).toDouble();
            _gDy = (_gDy + d.focalPointDelta.dy / h).clamp(y0, y1).toDouble();
            s.dx = _snap(_gDx, 0.5).clamp(x0, x1).toDouble();
            s.dy = _snap(_gDy, 0.5).clamp(y0, y1).toDouble();
            _snapX = (s.dx - 0.5).abs() < 0.001;
            _snapY = (s.dy - 0.5).abs() < 0.001;
            _snapHaptic(_snapX, _snapY);
            if (d.scale != 1.0) s.scale = _clampTextScale(s, _gScale * d.scale);
            if (d.rotation != 0) s.rotation = _snapAngle(_gRot + d.rotation);
            _mirrorToMulti();
            _hint = '${(s.scale * 100).round()}%   ${_deg(s.rotation)}°';
          }),
          onScaleEnd: (_) => setState(() {
            _gestureSnapped = false;
            _snapX = _snapY = false;
            _hint = null;
          }),
          child: Builder(builder: (_) {
            final af = selected ? const AnimFrame() : s.animAt(t);
            final op = ((selected ? 1.0 : s.opacityAt(t) * af.opacity) * s.opacity).clamp(0.06, 1.0);
            return Opacity(
              opacity: op,
              child: Transform.translate(
                offset: Offset(af.ox * w, af.oy * h),
                child: Transform.scale(
                  scale: af.scale,
                  child: Transform.rotate(angle: s.rotation, child: text),
                ),
              ),
            );
          }),
        )),
        if (selected && !s.locked) ...[
          Positioned(left: 0, top: 0, child: _cornerBtn(Icons.close_rounded, _deleteSelected)),
          Positioned(right: 0, top: 0, child: _cornerBtn(Icons.edit_rounded, () => _startTyping(s))),
          Positioned(left: 0, bottom: 0, child: _cornerBtn(Icons.copy_rounded, _duplicateSelected)),
          Positioned(right: 0, bottom: 0, child: _resizeHandle(s, w, h, rotate: true)),
        ],
        if (selected && s.locked)
          Positioned(right: 0, top: 0, child: _cornerBtn(Icons.lock_rounded, () => _toggleLock(s))),
      ]),
    );
  }

  /// A CapCut-style round corner action button on a selected overlay.
  // Drawn at 24, but a fingertip needs about 40: the padding is part of the
  // target and not of the look.
  Widget _cornerBtn(IconData icon, VoidCallback onTap) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Container(
            width: 24, height: 24,
            decoration: BoxDecoration(color: Colors.black.withOpacity(0.72), shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.4)),
            child: Icon(icon, size: 13, color: Colors.white),
          ),
        ),
      );

  /// One-finger corner handle: drag to scale (text) or scale+rotate (logo).
  Widget _resizeHandle(Object target, double w, double h, {required bool rotate}) {
    Offset center() {
      if (target is SubtitleSegment) return Offset(target.dx * w, target.dy * h);
      if (target is StickerOverlay) return Offset(target.dx * w, target.dy * h);
      return Offset(_project!.logoDx * w, _project!.logoDy * h);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (d) {
        _gestureSnapped = false;
        final f = _toCanvas(d.globalPosition);
        final c = center();
        _gDist = f == null ? 1 : math.max(8, (f - c).distance);
        _gAngle = f == null ? 0 : math.atan2(f.dy - c.dy, f.dx - c.dx);
        _gScale = target is SubtitleSegment
            ? target.scale
            : target is StickerOverlay
                ? target.scale
                : _project!.logoScale;
        _gRot = target is SubtitleSegment
            ? target.rotation
            : target is StickerOverlay
                ? target.rotation
                : _project!.logoRotation;
      },
      onPanUpdate: (d) => setState(() {
        if (_layerLocked(target)) return; // locked layer: ignore resize/rotate
        if (!_gestureSnapped) {
          _snapshot();
          _gestureSnapped = true;
        }
        final f = _toCanvas(d.globalPosition);
        if (f == null) return;
        final c = center();
        final dist = math.max(8, (f - c).distance);
        final ns = (_gScale * dist / _gDist).clamp(0.3, 5.0);
        final nr = rotate ? _snapAngle(_gRot + (math.atan2(f.dy - c.dy, f.dx - c.dx) - _gAngle)) : _gRot;
        if (target is SubtitleSegment) {
          target.scale = _clampTextScale(target, _gScale * dist / _gDist);
          target.rotation = nr;
        } else if (target is StickerOverlay) {
          target.scale = ns;
          target.rotation = nr;
        } else {
          _project!.logoScale = ns;
          _project!.logoRotation = nr;
        }
        _hint = '${(ns * 100).round()}%   ${_deg(nr)}°';
      }),
      onPanEnd: (_) => setState(() { _gestureSnapped = false; _hint = null; }),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle, border: Border.all(color: Colors.black, width: 1.4)),
          child: Icon(rotate ? Icons.open_with : Icons.zoom_out_map, size: 13, color: Colors.black),
        ),
      ),
    );
  }

  Widget _logoOverlay(double w, double h) {
    final selected = _selected == 'logo';
    final p = _project!;
    // Place the logo's CENTER exactly at (logoDx*w, logoDy*h). The old
    // Align(dx*2-1,...) was size-aware (aligned edges), so an off-centre logo
    // lagged the finger while dragging and landed at a different spot than the
    // FFmpeg export (which centres on logoDx). Positioned + a -50%/-50% self
    // shift makes preview == drag == export.
    return Positioned(
      left: p.logoDx * w,
      top: p.logoDy * h,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: HandleStack(frame: Size(w, h), centre: Offset(p.logoDx * w, p.logoDy * h), children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _selected = 'logo'),
          onScaleStart: (d) {
            setState(() => _selected = 'logo');
            _gestureSnapped = false;
            _gDx = p.logoDx;
            _gDy = p.logoDy;
            _gScale = p.logoScale;
            _gRot = p.logoRotation;
          },
          onScaleUpdate: (d) => setState(() {
            if (p.logoLocked) return; // locked logo: no move/scale/rotate
            if (!_gestureSnapped) {
              _snapshot();
              _gestureSnapped = true;
            }
            _gDx = (_gDx + d.focalPointDelta.dx / w).clamp(0.0, 1.0).toDouble();
            _gDy = (_gDy + d.focalPointDelta.dy / h).clamp(0.0, 1.0).toDouble();
            p.logoDx = _snap(_gDx, 0.5).clamp(0.03, 0.97).toDouble();
            p.logoDy = _snap(_gDy, 0.5).clamp(0.03, 0.97).toDouble();
            _snapX = (p.logoDx - 0.5).abs() < 0.001;
            _snapY = (p.logoDy - 0.5).abs() < 0.001;
            _snapHaptic(_snapX, _snapY);
            if (d.scale != 1.0) p.logoScale = (_gScale * d.scale).clamp(0.3, 4.0);
            p.logoRotation = _snapAngle(_gRot + d.rotation);
            _hint = '${(p.logoScale * 100).round()}%   ${_deg(p.logoRotation)}°';
          }),
          onScaleEnd: (_) => setState(() {
            _gestureSnapped = false;
            _snapX = _snapY = false;
            _hint = null;
          }),
          child: Transform.rotate(
            angle: p.logoRotation,
            child: Container(
              decoration: BoxDecoration(border: selected ? Border.all(color: _kAccent, width: 1.5) : null),
              child: Image.file(File(p.logoPath!), width: w * 0.18 * p.logoScale),
            ),
          ),
        ),
        if (selected && !p.logoLocked) ...[
          Positioned(left: 0, top: 0, child: _cornerBtn(Icons.close_rounded, _deleteSelected)),
          Positioned(right: 0, bottom: 0, child: _resizeHandle('logo', w, h, rotate: true)),
        ],
        if (selected && p.logoLocked)
          Positioned(right: 0, top: 0, child: _cornerBtn(Icons.lock_rounded, () => _toggleLock('logo'))),
        ]),
      ),
    );
  }

  Widget _stickerOverlay(StickerOverlay st, double w, double h, double t) {
    if (st.isBlur) return _blurOverlay(st, w, h);
    final selected = identical(_selected, st);
    // Centred on (dx, dy), as the export centres it. Aligning by the edges put
    // an off-centre sticker somewhere else on screen than in the file.
    return Positioned(
      left: st.dx * w,
      top: st.dy * h,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: HandleStack(frame: Size(w, h), centre: Offset(st.dx * w, st.dy * h), children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _selected = st),
          onScaleStart: (d) {
            setState(() => _selected = st);
            _gestureSnapped = false;
            _gDx = st.dx;
            _gDy = st.dy;
            _gScale = st.scale;
            _gRot = st.rotation;
          },
          onScaleUpdate: (d) => setState(() {
            if (st.locked) return; // locked layer: no move/scale/rotate
            if (!_gestureSnapped) {
              _snapshot();
              _gestureSnapped = true;
            }
            _gDx = (_gDx + d.focalPointDelta.dx / w).clamp(0.0, 1.0).toDouble();
            _gDy = (_gDy + d.focalPointDelta.dy / h).clamp(0.0, 1.0).toDouble();
            st.dx = _snap(_gDx, 0.5).clamp(0.03, 0.97).toDouble();
            st.dy = _snap(_gDy, 0.5).clamp(0.03, 0.97).toDouble();
            _snapX = (st.dx - 0.5).abs() < 0.001;
            _snapY = (st.dy - 0.5).abs() < 0.001;
            _snapHaptic(_snapX, _snapY);
            if (d.scale != 1.0) st.scale = (_gScale * d.scale).clamp(0.3, 5.0);
            st.rotation = _snapAngle(_gRot + d.rotation);
            _hint = '${(st.scale * 100).round()}%   ${_deg(st.rotation)}°';
          }),
          onScaleEnd: (_) => setState(() {
            _gestureSnapped = false;
            _snapX = _snapY = false;
            _hint = null;
          }),
          child: Builder(builder: (_) {
            final af = selected ? const AnimFrame() : st.animAt(t);
            final op = (selected ? 1.0 : st.opacityAt(t) * af.opacity).clamp(0.15, 1.0);
            return Opacity(
              opacity: op,
              child: Transform.translate(
                offset: Offset(af.ox * w, af.oy * h),
                child: Transform.scale(
                  scale: af.scale,
                  child: Transform.rotate(
                    angle: st.rotation,
                    child: Container(
                      decoration: BoxDecoration(border: selected ? Border.all(color: _kAccent, width: 1.5) : null),
                      child: Image.file(File(st.path), width: w * st.baseWidthFrac * st.scale),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
        if (selected && !st.locked) ...[
          Positioned(left: 0, top: 0, child: _cornerBtn(Icons.close_rounded, _deleteSelected)),
          Positioned(left: 0, bottom: 0, child: _cornerBtn(Icons.copy_rounded, _duplicateSelected)),
          Positioned(right: 0, bottom: 0, child: _resizeHandle(st, w, h, rotate: true)),
        ],
        if (selected && st.locked)
          Positioned(right: 0, top: 0, child: _cornerBtn(Icons.lock_rounded, () => _toggleLock(st))),
        ]),
      ),
    );
  }

  /// Where a blur box sits on a [w] x [h] frame: centred on (dx, dy) but
  /// kept whole on the frame, as the export crops it.
  Rect _blurRect(StickerOverlay st, double w, double h) {
    final bw = st.boxW.clamp(0.04, 1.0) * w, bh = st.boxH.clamp(0.03, 1.0) * h;
    final left = (st.dx * w - bw / 2).clamp(0.0, w - bw).toDouble();
    final top = (st.dy * h - bh / 2).clamp(0.0, h - bh).toDouble();
    return Rect.fromLTWH(left, top, bw, bh);
  }

  Widget _blurOverlay(StickerOverlay st, double w, double h) {
    final selected = identical(_selected, st);
    final r = _blurRect(st, w, h);
    final sigma = r.width * StickerOverlay.blurSigmaFrac(st.blur);
    return Positioned(
      left: r.left,
      top: r.top,
      child: HandleStack(frame: Size(w, h), centre: r.center, children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _selected = st),
          onScaleStart: (d) {
            setState(() => _selected = st);
            _gestureSnapped = false;
            _gDx = st.dx;
            _gDy = st.dy;
            _gScale = st.scale;
            _gBoxH = st.boxH;
          },
          onScaleUpdate: (d) => setState(() {
            if (st.locked) return;
            if (!_gestureSnapped) {
              _snapshot();
              _gestureSnapped = true;
            }
            _gDx = (_gDx + d.focalPointDelta.dx / w).clamp(0.0, 1.0).toDouble();
            _gDy = (_gDy + d.focalPointDelta.dy / h).clamp(0.0, 1.0).toDouble();
            if (d.scale != 1.0) {
              st.scale = (_gScale * d.scale).clamp(0.04 / st.baseWidthFrac, 1.0 / st.baseWidthFrac);
              st.boxH = (_gBoxH * d.scale).clamp(0.03, 1.0);
            }
            // keep the centre where the box can actually be
            final hw = st.boxW.clamp(0.04, 1.0) / 2, hh = st.boxH / 2;
            st.dx = _gDx.clamp(hw, 1 - hw).toDouble();
            st.dy = _gDy.clamp(hh, 1 - hh).toDouble();
          }),
          onScaleEnd: (_) => setState(() => _gestureSnapped = false),
          child: SizedBox(
            width: r.width,
            height: r.height,
            child: ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.transparent,
                    border: Border.all(color: selected ? _kAccent : Colors.white24, width: selected ? 1.5 : 1),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (selected && !st.locked) ...[
          Positioned(left: 0, top: 0, child: _cornerBtn(Icons.close_rounded, _deleteSelected)),
          Positioned(left: 0, bottom: 0, child: _cornerBtn(Icons.copy_rounded, _duplicateSelected)),
          Positioned(right: 0, bottom: 0, child: _blurSizeHandle(st, w, h)),
        ],
        if (selected && st.locked)
          Positioned(right: 0, top: 0, child: _cornerBtn(Icons.lock_rounded, () => _toggleLock(st))),
      ]),
    );
  }

  /// The blur box's corner: drag to change width and height apart, about
  /// its centre.
  Widget _blurSizeHandle(StickerOverlay st, double w, double h) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) => _gestureSnapped = false,
        onPanUpdate: (d) => setState(() {
          if (st.locked) return;
          final f = _toCanvas(d.globalPosition);
          if (f == null) return;
          if (!_gestureSnapped) {
            _snapshot();
            _gestureSnapped = true;
          }
          final c = _blurRect(st, w, h).center;
          final bw = (2 * (f.dx - c.dx).abs() / w).clamp(0.04, 1.0);
          st.scale = bw / st.baseWidthFrac;
          st.boxH = (2 * (f.dy - c.dy).abs() / h).clamp(0.03, 1.0);
          final hw = bw / 2, hh = st.boxH / 2;
          st.dx = st.dx.clamp(hw, 1 - hw).toDouble();
          st.dy = st.dy.clamp(hh, 1 - hh).toDouble();
          _hint = '${(bw * 100).round()}% x ${(st.boxH * 100).round()}%';
        }),
        onPanEnd: (_) => setState(() {
          _gestureSnapped = false;
          _hint = null;
        }),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Container(
            width: 24, height: 24,
            decoration: BoxDecoration(color: _kAccent, shape: BoxShape.circle, border: Border.all(color: Colors.black54, width: 1.4)),
            child: const Icon(Icons.open_in_full_rounded, size: 13, color: EdColors.onBrand),
          ),
        ),
      );

  // ---------- transport row (play + timer, left) | action pills (right) ----------
  void _setFullPreview(bool on) {
    setState(() => _fullPreview = on);
    SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  String _playClock(VideoPlayerValue v) =>
      '${_fmt(Duration(milliseconds: (v.position.inMilliseconds - _startMs).clamp(0, _endMs - _startMs)))} / ${_fmt(Duration(milliseconds: _endMs - _startMs))}';

  /// Jump [by] seconds, inside the trim window.
  void _skip(double by) {
    final t = (_posSec.value + by).clamp(_startMs / 1000.0, _endMs / 1000.0);
    _seek(t);
    HapticFeedback.selectionClick();
    _skipFlash.value = by < 0 ? -1 : 1;
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(milliseconds: 650), () => _skipFlash.value = 0);
  }

  /// "5s" with arrows, on the side that was double tapped.
  Widget _skipBadge() {
    return IgnorePointer(
      child: ValueListenableBuilder<int>(
        valueListenable: _skipFlash,
        builder: (context, dir, _) => AnimatedOpacity(
          opacity: dir == 0 ? 0 : 1,
          duration: const Duration(milliseconds: 150),
          child: Align(
            alignment: dir < 0 ? const Alignment(-0.6, 0) : const Alignment(0.6, 0),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(40)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(dir < 0 ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded, color: Colors.white, size: 26),
                const SizedBox(width: 6),
                const Text('5s', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15, fontFamily: kSans)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fullIcon(IconData icon, String tip, VoidCallback onTap) => IconButton(
        tooltip: tip,
        onPressed: onTap,
        icon: Icon(icon, color: Colors.white, size: 26),
      );

  /// The controls under the full-screen preview: the seek bar, then play,
  /// 5 s back and forward, the clock, and the way back out (client, 2026-12-22).
  Widget _fullBar() {
    final p = _project!;
    final ar = _vc!.value.aspectRatio == 0 ? 9 / 16 : _vc!.value.aspectRatio;
    return Container(
      color: Colors.black,
      padding: EdgeInsets.fromLTRB(6, 2, 6, 6 + MediaQuery.of(context).viewPadding.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        FullSeekBar(
          position: _posSec,
          start: _startMs / 1000.0,
          end: _endMs / 1000.0,
          onSeek: _seek,
          // pause under the finger, and carry on afterwards if it was playing
          onScrubStart: () {
            _seekResume = _vc?.value.isPlaying ?? false;
            if (_seekResume) _vc!.pause();
          },
          onScrubEnd: () {
            if (_seekResume) _vc?.play();
            _seekResume = false;
          },
          frameAt: _strip.isReady ? _strip.frameAt : null,
          frameAspect: (p.aspect.ratio ?? ar),
          marks: [for (final s in p.subtitles) if (!s.hidden) s.start],
        ),
        ValueListenableBuilder<VideoPlayerValue>(
          valueListenable: _vc!,
          builder: (context, v, _) {
            final ended = v.position.inMilliseconds >= _endMs - 80 && !v.isPlaying;
            return Row(children: [
              const SizedBox(width: 4),
              GlassPlayButton(
                playing: v.isPlaying,
                size: 44,
                icon: ended ? Icons.replay_rounded : null,
                onTap: _togglePlay,
              ),
              const SizedBox(width: 4),
              _fullIcon(Icons.replay_5_rounded, 'Back 5 seconds', () => _skip(-5)),
              _fullIcon(Icons.forward_5_rounded, 'Forward 5 seconds', () => _skip(5)),
              const SizedBox(width: 6),
              Text(_playClock(v), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13.5, fontFamily: kSans, fontFeatures: [FontFeature.tabularFigures()])),
              const Spacer(),
              IconButton(
                tooltip: 'Exit full screen',
                icon: const Icon(Icons.fullscreen_exit_rounded, color: Colors.white, size: 28),
                onPressed: () => _setFullPreview(false),
              ),
            ]);
          },
        ),
      ]),
    );
  }

  Widget _playbar() {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: _vc!,
      builder: (context, v, _) {
        final ended = v.position.inMilliseconds >= _endMs - 80 && !v.isPlaying;
        return Container(
          color: _kBg,
          padding: const EdgeInsets.fromLTRB(6, 4, 10, 4),
          child: Row(children: [
            // The only play button: the one over the picture hid what was being
            // edited. Full screen sits beside it, and the clock is down with
            // the time it counts (client, 2026-12-16).
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: GlassPlayButton(
                playing: v.isPlaying,
                size: 36,
                icon: ended ? Icons.replay_rounded : null,
                onTap: _togglePlay,
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Full screen',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.fullscreen_rounded, color: EdColors.ink, size: 24),
              onPressed: () => _setFullPreview(true),
            ),
            const Spacer(),
            // Client §4: transport row carries Undo · Redo · Select · Delete.
            _actionIcon('Undo', Icons.undo_rounded, _undo.isEmpty ? null : _undoAction),
            const SizedBox(width: 2),
            _actionIcon('Redo', Icons.redo_rounded, _redo.isEmpty ? null : _redoAction),
            const SizedBox(width: 2),
            // With a caption in hand this is "pick more to style with it";
            // with nothing selected there is nothing to style with, so it
            // stays the way into the layers list.
            _actionIcon(
              _multiPick ? 'Done' : 'Select',
              _multiPick ? Icons.done_all_rounded : Icons.check_box_outlined,
              _selected is SubtitleSegment
                  ? () => setState(() {
                        _multiPick = !_multiPick;
                        if (!_multiPick) _multi.clear();
                      })
                  : () => _openLayers(startInSelect: true),
              on: _multiPick,
            ),
            const SizedBox(width: 2),
            _actionIcon('Delete', Icons.delete_outline_rounded, _selected == null ? null : _deleteSelected, danger: true),
          ]),
        );
      },
    );
  }

  /// Compact labelled icon button for the transport row (icon over a tiny label).
  /// A null [onTap] renders a disabled (greyed) state; [danger] tints red.
  Widget _actionIcon(String label, IconData icon, VoidCallback? onTap, {bool on = false, bool danger = false}) {
    final disabled = onTap == null;
    final fg = on
        ? EdColors.onBrand
        : disabled
            ? EdColors.inkGhost
            : danger
                ? EdColors.errText
                : EdColors.ink;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 46,
        padding: const EdgeInsets.symmetric(vertical: 5),
        decoration: BoxDecoration(color: on ? _kAccent : Colors.transparent, borderRadius: BorderRadius.circular(10)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 19, color: fg),
          const SizedBox(height: 2),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 9.5, fontWeight: FontWeight.w500)),
        ]),
      ),
    );
  }

  String _fmt(Duration d) => '${d.inMinutes.remainder(60)}:${(d.inSeconds.remainder(60)).toString().padLeft(2, '0')}';

  // ---------- timeline (scrub + trim + subtitle track) ----------
  Widget _timeline() {
    final dur = _duration;
    final groups = <TimelineGroup>[];
    for (final k in kLayerKinds) {
      final items = _layersOfKind(k.$1);
      if (items.isEmpty) continue;
      groups.add(TimelineGroup(
        id: k.$1,
        label: k.$2,
        icon: k.$3,
        colour: _layerColor(items.first),
        open: !_closedTimelineKinds.contains(k.$1),
        items: [
          for (final it in items)
            () {
              final (st, en) = _layerSpan(it, dur);
              return TimelineItem(
                ref: it,
                label: _layerName(it),
                start: st,
                end: en,
                icon: _layerIcon(it) ?? k.$3,
                colour: _layerColor(it),
                locked: _layerLocked(it),
                hidden: _layerHidden(it),
                line: _layerLine(it),
                lined: it is SubtitleSegment,
                // the logo has no window of its own: it is the whole clip
                movable: it != 'logo',
                resizable: it != 'logo',
              );
            }(),
        ],
      ));
    }
    return TimelinePanel(
      duration: dur,
      position: _posSec,
      playing: _playing,
      clock: ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: _vc!,
        builder: (context, v, _) => Text(_playClock(v), style: const TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w500, fontSize: 12, fontFamily: kSans, fontFeatures: [FontFeature.tabularFigures()])),
      ),
      // a swipe on the timeline is a scrub: stop, so the frame under the
      // playhead is the one being looked for
      onScrubStart: () {
        if (_vc?.value.isPlaying ?? false) {
          _vc!.pause();
          setState(() {});
        }
      },
      groups: groups,
      filmstrip: _strip,
      trimStart: _project!.trimStart,
      trimEnd: _project!.outEnd,
      selected: _selected,
      alsoSelected: _multi.cast<Object>().toSet(),
      onSeek: _seek,
      trimMode: _trimMode,
      // a layer's panel is open: the user is on one layer, not surveying the
      // whole clip, so the timeline gives its height back to the picture
      compact: _selected != null,
      onTrim: (isStart, t) => setState(() {
        final p = _project!;
        if (isStart) {
          p.trimStart = t.clamp(0, p.outEnd - 0.3);
          _vc?.seekTo(Duration(milliseconds: (p.trimStart * 1000).round()));
        } else {
          p.trimEnd = t.clamp(p.trimStart + 0.3, dur);
          _vc?.seekTo(Duration(milliseconds: (p.outEnd * 1000).round()));
        }
      }),
      onToggleGroup: (id) => setState(() {
        if (!_closedTimelineKinds.remove(id)) _closedTimelineKinds.add(id);
      }),
      onSelect: (ref) {
        // In multi-pick a tap adds or removes; the lead stays the lead so the
        // panel keeps showing the values the rest are being matched to.
        if (_multiPick && ref is SubtitleSegment && !identical(ref, _selected)) {
          setState(() { if (!_multi.remove(ref)) _multi.add(ref); });
          return;
        }
        setState(() {
          _selected = ref;
          _multi.clear();
          _multiPick = false;
        });
        // A layer picked on the timeline is shown where it plays: park the
        // playhead inside it, so it is not drawn on top of whichever caption is
        // on screen at the moment (captions share the same spot).
        if (ref != null && ref != 'logo' && !(_vc?.value.isPlaying ?? false)) {
          final (st, en) = _layerSpan(ref, dur);
          final t = _posSec.value;
          if (t < st || t > en) _seek(st + math.min(0.05, (en - st) / 2));
        }
      },
      onEditStart: _snapshot,
      // The panel reports where a layer should END UP; the mutators below have
      // always taken a delta and own the clamping, so the delta is handed back
      // to them rather than writing the model a second way.
      onMove: (ref, start) => setState(() {
        final (st, _) = _layerSpan(ref, dur);
        _dragLayerTime(ref, start - st, dur);
      }),
      onResize: (ref, start, end) => setState(() {
        final (st, en) = _layerSpan(ref, dur);
        if (start != st) _resizeLayerStart(ref, start - st, dur);
        if (end != en) _resizeLayerEnd(ref, end - en, dur);
      }),
      // dragged up or down: onto the line above or below, a new one past the
      // last, never above the first
      onLine: (ref, delta) {
        if (ref is! SubtitleSegment) return;
        var top = 0;
        for (final x in _project!.subtitles) {
          if (x.kind == ref.kind && !identical(x, ref) && x.line > top) top = x.line;
        }
        final n = (ref.line + delta).clamp(0, top + 1);
        if (n == ref.line) return;
        setState(() {
          ref.line = n;
          _nextLine = n;
        });
      },
    );
  }

  /// Where a layer sits on the timeline. The logo has no window of its own, so
  /// it reads as the whole clip; a sticker's open-ended 9999 end does too.
  (double, double) _layerSpan(Object it, double dur) {
    if (it == 'logo') return (0, dur);
    if (it is SubtitleSegment) return (it.start, it.end >= 9998 ? dur : it.end);
    final s = it as StickerOverlay;
    return (s.start, s.end >= 9998 ? dur : s.end);
  }


  String _fmtSec(double s) {
    final m = (s ~/ 60), sec = (s % 60);
    return '${m}:${sec.toStringAsFixed(1).padLeft(4, '0')}';
  }

  /// Scrubbing.
  ///
  /// A drag across the timeline fires on every pixel, and sending every one of
  /// those to the player was why the picture did not move: an exact seek has to
  /// decode from the preceding keyframe, so a flood of them leaves the decoder
  /// permanently behind and the same frame on screen the whole way across. The
  /// overlays updated because they are drawn from the position alone — which is
  /// what made it look like only the text was alive.
  ///
  /// So the position is published immediately, and the player is asked for a
  /// frame on a fixed cadence it can actually keep, with a tail seek so the
  /// frame under the finger is the one left on screen when the drag stops.
  static const _seekEveryMs = 70;

  /// Put the strip's frame for [t] on the canvas, and take it down again once
  /// the player has actually arrived there.
  void _showScrubFrame(double t) {
    if (!_strip.isReady) return;
    final f = _strip.frameAt(t);
    if (f != null) _scrubFrame.value = f;
    _scrubSettle?.cancel();
    _scrubSettle = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      final v = _vc?.value;
      if (!mounted || v == null) { timer.cancel(); return; }
      // The player reports the position it was asked for at once, but goes on
      // showing the old picture until the seek is decoded: up to a second on
      // a Xiaomi 24108PCE2I. Taken down on the report, the strip's frame gave
      // way to the old one before the right one came.
      final arrived = timer.tick >= 12 && !v.isBuffering;
      if (v.isPlaying || arrived || timer.tick > 30) {
        timer.cancel();
        _scrubFrame.value = null;
      }
    });
  }

  void _seek(double s) {
    // Clamp tap/drag seeks to the trim window so the preview stays inside the cut.
    final lo = _startMs / 1000.0, hi = _endMs / 1000.0;
    final t = s.clamp(lo, hi);

    // The playhead and every overlay follow the finger with no round trip.
    _posSec.value = t;
    _showScrubFrame(t);
    // and the tick must not drag them back to where the decoder has got to
    _seekHoldUntil = DateTime.now().add(const Duration(milliseconds: 400));

    final now = DateTime.now();
    final due = _lastSeekAt == null ||
        now.difference(_lastSeekAt!).inMilliseconds >= _seekEveryMs;
    if (due) {
      _lastSeekAt = now;
      _pendingSeek = null;
      _vc!.seekTo(Duration(milliseconds: (t * 1000).round()));
      return;
    }
    _pendingSeek = t;
    _seekTail?.cancel();
    _seekTail = Timer(const Duration(milliseconds: _seekEveryMs), () {
      final p = _pendingSeek;
      if (p == null || !mounted) return;
      _pendingSeek = null;
      _lastSeekAt = DateTime.now();
      _vc?.seekTo(Duration(milliseconds: (p * 1000).round()));
    });
  }

  /// "More" tools sheet — the less-frequent add options in a compact grid so the
  /// main toolbar stays short and easy to use (client: editor compact + easy).
  Future<void> _openMoreTools() async {
    await showModalBottomSheet(
      context: context,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 10, 16, 12 + MediaQuery.of(context).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Center(child: _Grabber()),
            const Text('Add more', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
            const SizedBox(height: 14),
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 4,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 0.92,
              children: [
                _moreTile(Icons.alternate_email_rounded, 'Username', () { Navigator.pop(context); _addUsername(); }),
                _moreTile(Icons.campaign_rounded, 'CTA', () { Navigator.pop(context); _addCta(); }),
                _moreTile(Icons.movie_filter_rounded, 'Outro', () { Navigator.pop(context); _addEndingScreen(); }),
                _moreTile(Icons.palette_rounded, 'Brand', () { Navigator.pop(context); _openBrandKit(); }),
                _moreTile(Icons.dashboard_customize_rounded, 'Template', () { Navigator.pop(context); _openLayoutTemplates(); }),
                _moreTile(_project!.watermarkOn ? Icons.branding_watermark : Icons.branding_watermark_outlined, _project!.watermarkOn ? 'Mark on' : 'Mark off', () { Navigator.pop(context); _toggleWatermark(); }, on: _project!.watermarkOn),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  Widget _moreTile(IconData icon, String label, VoidCallback onTap, {bool on = false}) => GestureDetector(
        onTap: onTap,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 52, height: 52,
            decoration: BoxDecoration(color: on ? _kAccent : _kChip, borderRadius: BorderRadius.circular(14), border: Border.all(color: on ? _kAccent : EdColors.line)),
            child: Icon(icon, color: on ? EdColors.onBrand : EdColors.ink, size: 24),
          ),
          const SizedBox(height: 6),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: EdColors.inkMuted, fontSize: 11, fontWeight: FontWeight.w500)),
        ]),
      );

  // ---------- toolbar (contextual) ----------
  Widget _toolbar() {
    final tools = <Widget>[];
    if (_selected is SubtitleSegment) {
      final s = _selected as SubtitleSegment;
      // Compact: the 6 core text actions. BG/Outline/Align live inside Adjust; the
      // inline bar (while typing) also carries color/size/toggles.
      tools.addAll([
        _tool(Icons.edit, 'Edit', _editSelectedSubtitle),
        _tool(Icons.font_download_rounded, 'Font', _openFontPicker),
        _tool(Icons.format_color_text, 'Color', () => _quickColor(s)),
        _tool(Icons.tune_rounded, 'Adjust', _openStyleSheet),
        _tool(Icons.style_outlined, 'Style', _openStyleGallery),
        _tool(Icons.animation, 'Animate', _openFadeSheet, active: s.anim != OverlayAnim.none || s.fadeIn > 0 || s.fadeOut > 0),
        _tool(Icons.copy, 'Copy', _duplicateSelected),
        _tool(Icons.delete_outline, 'Delete', _deleteSelected, danger: true),
      ]);
    } else if (_selected is StickerOverlay && (_selected as StickerOverlay).isBlur) {
      final st = _selected as StickerOverlay;
      tools.addAll([
        _tool(Icons.blur_linear_rounded, 'Soft', () => _mutate(() => st.blur = 0.3), active: st.blur < 0.45),
        _tool(Icons.blur_on_rounded, 'Medium', () => _mutate(() => st.blur = 0.6), active: st.blur >= 0.45 && st.blur < 0.8),
        _tool(Icons.blur_circular_rounded, 'Strong', () => _mutate(() => st.blur = 1.0), active: st.blur >= 0.8),
        // one touch: the blur over the whole clip, no dragging its timeline
        _tool(Icons.all_inclusive_rounded, 'Full clip', () => _setLayerTime(st, full: true), active: _coversClip(st)),
        _tool(Icons.schedule_rounded, 'Time', () => _openLayerTime(st)),
        _tool(Icons.copy, 'Copy', _duplicateSelected),
        _tool(Icons.delete_outline, 'Delete', _deleteSelected, danger: true),
      ]);
    } else if (_selected is StickerOverlay) {
      final st = _selected as StickerOverlay;
      tools.addAll([
        _tool(Icons.rotate_left, 'Left', () => _mutate(() => st.rotation -= math.pi / 12)),
        _tool(Icons.rotate_right, 'Right', () => _mutate(() => st.rotation += math.pi / 12)),
        _tool(Icons.flip, 'Reset', () => _mutate(() { st.rotation = 0; st.scale = 1; })),
        _tool(Icons.animation, 'Animate', _openFadeSheet, active: st.anim != OverlayAnim.none || st.fadeIn > 0 || st.fadeOut > 0),
        _tool(Icons.copy, 'Copy', _duplicateSelected),
        _tool(Icons.delete_outline, 'Delete', _deleteSelected, danger: true),
      ]);
    } else if (_selected == 'logo') {
      tools.addAll([
        _tool(Icons.tune_rounded, 'Adjust', _openLogoAdjust),
        _tool(Icons.rotate_left, 'Left', () => _mutate(() => _project!.logoRotation -= math.pi / 12)),
        _tool(Icons.rotate_right, 'Right', () => _mutate(() => _project!.logoRotation += math.pi / 12)),
        _tool(Icons.refresh, 'Reset', () => _mutate(() { _project!.logoRotation = 0; _project!.logoScale = 1; })),
        _tool(Icons.delete_outline, 'Delete', _deleteSelected, danger: true),
      ]);
    } else {
      final layerCount = _project!.subtitles.length + _project!.stickers.length + (_project!.logoPath != null ? 1 : 0);
      // COMPACT: only the 5 most-used tools stay in the always-visible row (no
      // horizontal scrolling). Everything else (Username/CTA/Outro/Watermark/
      // Brand) lives one tap deeper under "More".
      tools.addAll([
        _tool(Icons.text_fields, 'Text', _addSubtitle),
        _tool(Icons.emoji_emotions_outlined, 'Emoji', _openEmojiPicker),
        _tool(Icons.add_photo_alternate_outlined, 'Sticker', _pickSticker),
        _tool(Icons.layers_rounded, layerCount > 0 ? 'Layers ($layerCount)' : 'Layers', _openLayers, active: layerCount > 0),
        _tool(Icons.more_horiz_rounded, 'More', _openMoreTools),
      ]);
    }
    final hasSel = _selected != null;
    // Locked layer: hide EVERY editing surface (text panel, sticker/logo tools,
    // Adjust sheets) — offer only Unlock, matching the on-canvas lock badge. This
    // keeps the lock contract airtight (canvas + transport were already gated).
    if (hasSel && _layerLocked(_selected!)) {
      return Container(
        decoration: const BoxDecoration(
          color: _kPanel,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(top: BorderSide(color: EdColors.line)),
        ),
        padding: EdgeInsets.fromLTRB(14, 10, 10, 10 + MediaQuery.of(context).viewPadding.bottom),
        child: Row(children: [
          const Icon(Icons.lock_rounded, size: 18, color: EdColors.inkMuted),
          const SizedBox(width: 10),
          const Expanded(child: Text('Layer locked — unlock to edit', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 13.5))),
          TextButton.icon(
            onPressed: () => _toggleLock(_selected!),
            icon: const Icon(Icons.lock_open_rounded, size: 18),
            label: const Text('Unlock'),
            style: TextButton.styleFrom(foregroundColor: EdColors.brand),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: () => setState(_deselect),
            child: Container(
              width: 40, height: 40,
              decoration: const BoxDecoration(color: EdColors.brand, shape: BoxShape.circle),
              child: const Icon(Icons.check_rounded, size: 20, color: EdColors.onBrand),
            ),
          ),
        ]),
      );
    }
    // Light tool deck (warm-paper chrome). Selection ends by tapping the canvas or the check.
    return Container(
      decoration: const BoxDecoration(
        color: _kPanel,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(top: BorderSide(color: EdColors.line)),
      ),
      padding: EdgeInsets.fromLTRB(10, 6, 10, 6 + MediaQuery.of(context).viewPadding.bottom),
      child: !hasSel
          // PROJECT tools — ONE clean row (client §4): Text · Trim · Split ·
          // Aspect · Video · Layers. Add-tools (Logo/Stickers/Handle/CTA/
          // Outro/Brand) live under Layers → "Add".
          ? _mainMenu()
          : _selected is SubtitleSegment
              // its actions first; Style / Transform open the full panel
              ? ((_textPanelOpen || _multiPick || _multi.isNotEmpty)
                  ? _textPanel(_selected as SubtitleSegment)
                  : _textActions(_selected as SubtitleSegment))
              : Row(children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: tools),
                    ),
                  ),
                  // minimal round ✓ to finish editing this layer (deselect)
                  GestureDetector(
                    onTap: () => setState(_deselect),
                    child: Container(
                      margin: const EdgeInsets.only(left: 8),
                      width: 40, height: 40,
                      decoration: const BoxDecoration(color: EdColors.brand, shape: BoxShape.circle),
                      child: const Icon(Icons.check_rounded, size: 20, color: EdColors.onBrand),
                    ),
                  ),
                ]),
    );
  }

  // ================= §4.1 Text property panel (inline sub-tabs) =================
  Widget _textPanel(SubtitleSegment s) {
    const ink = EdColors.ink, mut = EdColors.inkMuted, line = EdColors.line, brand = _kAccent;
    const tile = _kChip;
    Widget subTab(String label, int i) {
      final on = _textTab.clamp(0, 2) == i;
      return GestureDetector(
        onTap: () => setState(() => _textTab = i),
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? brand : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: on ? null : Border.all(color: line),
          ),
          child: Text(label, style: TextStyle(fontSize: 12, color: on ? EdColors.onBrand : ink, fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
        ),
      );
    }

    /// An action on the selected layer. Icon only: these four are the ones a
    /// glyph says faster than a word, and they used to cost a whole row.
    Widget act(IconData icon, VoidCallback onTap, {bool danger = false}) => GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 30, height: 32, alignment: Alignment.center,
            decoration: BoxDecoration(
              color: danger ? EdColors.errBg : tile,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: danger ? EdColors.errBg : line),
            ),
            child: Icon(icon, size: 16, color: danger ? EdColors.err : ink),
          ),
        );

    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      // Who this panel is editing, when it is editing more than one. Without
      // it, a change that lands on four captions looks like a bug.
      if (_multiPick || _multi.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            Icon(Icons.done_all_rounded, size: 15, color: brand),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _multi.isEmpty
                    ? 'Tap more captions to style them together'
                    : 'Styling ${_multi.length + 1} captions together',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: brand, fontWeight: FontWeight.w600),
              ),
            ),
            if (_multi.isNotEmpty)
              GestureDetector(
                onTap: () => setState(() { _multi.clear(); _multiPick = false; }),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text('Clear', style: TextStyle(fontSize: 12, color: mut, fontWeight: FontWeight.w600)),
                ),
              ),
          ]),
        ),
      // One rail: which controls to show, what to do to the layer, and done.
      // It scrolls rather than wrapping, so a narrow phone loses nothing.
      Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              subTab('Font', 0), const SizedBox(width: 5),
              subTab('Style', 1), const SizedBox(width: 5),
              subTab('Place', 2),
              const SizedBox(width: 10),
              act(Icons.content_cut_rounded, _splitAtPlayhead), const SizedBox(width: 5),
              act(Icons.copy_rounded, _duplicateSelected), const SizedBox(width: 5),
              act(s.hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                  () => _mutate(() => s.hidden = !s.hidden)),
            ]),
          ),
        ),
        const SizedBox(width: 8),
        act(Icons.delete_outline_rounded, _deleteSelected, danger: true),
        const SizedBox(width: 8),
        GestureDetector(
          // done styling: back to this caption's actions
          onTap: () => setState(() {
            _textPanelOpen = false;
            _multi.clear();
            _multiPick = false;
          }),
          child: Container(width: 34, height: 34, decoration: const BoxDecoration(color: brand, shape: BoxShape.circle), child: const Icon(Icons.check_rounded, size: 18, color: EdColors.onBrand)),
        ),
      ]),
      const SizedBox(height: 8),
      // sub-tab content: a FIXED height so Font ↔ Styling ↔ Advance never move
      // the canvas, timeline or the footer buttons under the user's finger
      // (QA recording: the panel grew on Styling and a tap landed on Delete).
      SizedBox(
        height: 102,
        child: SingleChildScrollView(
          child: switch (_textTab.clamp(0, 2)) {
            0 => _textFont(s, ink, mut, tile, line, brand),
            1 => _textStyling(s, ink, mut, tile, line, brand),
            _ => _textAdvance(s, mut, tile, line, brand),
          },
        ),
      ),
    ]);
  }

  Widget _textFootBtn(String label, Color bg, Color border, Color fg, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          height: 34, alignment: Alignment.center,
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(9), border: Border.all(color: border)),
          child: Text(label, style: TextStyle(fontSize: 13, color: fg, fontWeight: FontWeight.w500)),
        ),
      );

  // light slider row (dark text on the white deck)
  Widget _lightSlider(String label, double value, double min, double max, ValueChanged<double> onChanged, {required String display, double labelW = 66, double? height}) => SizedBox(height: height, child: Row(children: [
        SizedBox(width: labelW, child: Text(label, style: const TextStyle(fontSize: 12, color: EdColors.inkMuted))),
        Expanded(
          child: SliderTheme(
            data: const SliderThemeData(activeTrackColor: _kAccent, thumbColor: Colors.white, inactiveTrackColor: EdColors.line, trackHeight: 4, overlayShape: RoundSliderOverlayShape(overlayRadius: 14), thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7.5, elevation: 1.5)),
            child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged, onChangeEnd: (_) => _gestureSnapped = false),
          ),
        ),
        SizedBox(width: 44, child: Text(display, textAlign: TextAlign.right, style: const TextStyle(fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()], fontSize: 11, color: EdColors.ink))),
      ]));

  // A horizontal row of colour swatches (shadow / stroke / background fill).
  Widget _swatchRow(int current, ValueChanged<int> onPick, Color brand, Color line, {bool bg = false}) {
    final swatches = bg
        ? const [0x80000000, 0xFF000000, 0xFFFFFFFF, 0xFF0E9E6E, 0xFFFFC400, 0xFF2D7FF9, 0xFFDC2626]
        : const [0xFF000000, 0xFFFFFFFF, 0xFF0E9E6E, 0xFFDC2626, 0xFF2D7FF9, 0xFFD89A3C, 0xFFFFC400];
    return SizedBox(
      height: 28,
      child: ListView(scrollDirection: Axis.horizontal, children: [
        for (final c in swatches)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: GestureDetector(
              onTap: () => onPick(c),
              child: Container(
                width: 28, height: 28,
                decoration: BoxDecoration(color: Color(c), borderRadius: BorderRadius.circular(7), border: Border.all(color: current == c ? brand : line, width: current == c ? 2.5 : 1)),
              ),
            ),
          ),
      ]),
    );
  }

  // A shadow preset chip (client §5 images 5 & 6): one tap turns the shadow on
  // with an exact opacity / blur / distance / angle set.
  Widget _shadowPresetBtn(SubtitleSegment s, String label, double op, double blur, double dist, double angle, Color tile, Color line, Color brand) {
    final on = s.shadow && (s.shadowOpacity - op).abs() < 0.02 && (s.shadowBlur - blur).abs() < 0.02 && (s.shadowDistance - dist).abs() < 0.5 && (s.shadowAngle - angle).abs() < 1;
    return GestureDetector(
      onTap: () => _mutate(() {
        s.shadow = true;
        s.shadowOpacity = op; s.shadowBlur = blur; s.shadowDistance = dist; s.shadowAngle = angle;
        s.shadowColor = 0xFF000000;
      }),
      child: Container(
        height: 38, alignment: Alignment.center,
        decoration: BoxDecoration(color: on ? brand : tile, borderRadius: BorderRadius.circular(9), border: Border.all(color: on ? brand : line)),
        child: Text(label, style: TextStyle(fontSize: 12.5, color: on ? EdColors.onBrand : EdColors.ink, fontWeight: FontWeight.w600)),
      ),
    );
  }

  // ---- FONT tab (client §3): family selection + size + alignment ----
  Widget _textFont(SubtitleSegment s, Color ink, Color mut, Color tile, Color line, Color brand) {
    Widget bi(String t, bool on, VoidCallback tap, {bool italic = false}) => GestureDetector(
          onTap: tap,
          child: Container(
            width: 34, height: 38, alignment: Alignment.center,
            decoration: BoxDecoration(color: on ? EdColors.brandSurface : tile, borderRadius: BorderRadius.circular(10), border: Border.all(color: on ? brand : line)),
            child: Text(t, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontStyle: italic ? FontStyle.italic : FontStyle.normal, color: on ? brand : ink)),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // One row: the font, its weight, and where the line sits. Three of these
      // used to be full-width buttons carrying a single icon each.
      Row(children: [
        Expanded(child: GestureDetector(onTap: _openFontPicker, child: Container(height: 38, padding: const EdgeInsets.symmetric(horizontal: 10), alignment: Alignment.centerLeft, decoration: BoxDecoration(color: tile, borderRadius: BorderRadius.circular(10), border: Border.all(color: line)), child: Row(children: [Text('Aa', style: TextStyle(fontFamily: s.fontFamily, fontSize: 16, color: ink, fontWeight: FontWeight.w700)), const SizedBox(width: 7), Expanded(child: Text(s.fontFamily ?? 'Default', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontFamily: s.fontFamily, fontSize: 13, color: ink))), const Icon(Icons.expand_more_rounded, size: 18, color: EdColors.mut)])))),
        const SizedBox(width: 6),
        bi('B', s.bold, () => _mutate(() => s.bold = !s.bold)),
        const SizedBox(width: 5),
        bi('I', s.italic, () => _mutate(() => s.italic = !s.italic), italic: true),
        const SizedBox(width: 6),
        for (final a in TextAlignH.values) ...[
          GestureDetector(
            onTap: () => _mutate(() => s.align = a),
            child: Container(
              width: 34, height: 38, alignment: Alignment.center,
              decoration: BoxDecoration(
                color: s.align == a ? EdColors.brandSurface : tile,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: s.align == a ? brand : line)),
              child: Icon(_alignIcon(a), size: 17, color: s.align == a ? brand : ink)),
          ),
          if (a != TextAlignH.right) const SizedBox(width: 4),
        ],
      ]),
      const SizedBox(height: 6),
      // Sizes run 1 to 400 on a square root, so one size at a time can be
      // picked where it shows, among the small ones.
      _lightSlider('Size', math.sqrt(s.effectiveSize), 1, math.sqrt(_kMaxText), (v) => setState(() {
        if (!_gestureSnapped) { _snapshot(); _gestureSnapped = true; }
        _setTextSize(s, v * v);
      }), display: '${s.effectiveSize.round()}', labelW: 58, height: 29),
      _lightSlider('Line gap', s.lineHeight, 0.6, 3.0, (v) => setState(() {
        if (!_gestureSnapped) { _snapshot(); _gestureSnapped = true; }
        s.lineHeight = v;
      }), display: s.lineHeight.toStringAsFixed(2), labelW: 58, height: 29),
    ]);
  }

  // ---- STYLING tab (client §3+§5): presets · colour · shadow · stroke · background ----
  Widget _textStyling(SubtitleSegment s, Color ink, Color mut, Color tile, Color line, Color brand) {
    void snap() { if (!_gestureSnapped) { _snapshot(); _gestureSnapped = true; } }
    const swatches = [0xFFFFFFFF, 0xFF000000, 0xFF0E9E6E, 0xFFD89A3C, 0xFFDC2626, 0xFF2D7FF9, 0xFFFFC400, 0xFF9B5DE5];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // One-tap looks: the business's, then this person's own saves.
      Row(children: [
        const Text('Presets', style: TextStyle(fontSize: 11.5, color: EdColors.mut, fontWeight: FontWeight.w600)),
        const Spacer(),
        GestureDetector(
          onTap: () => _saveCurrentAsPreset(s),
          behavior: HitTestBehavior.opaque,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.bookmark_add_outlined, size: 14, color: brand),
            const SizedBox(width: 4),
            Text('Save current', style: TextStyle(fontSize: 11.5, color: brand, fontWeight: FontWeight.w600)),
          ]),
        ),
      ]),
      const SizedBox(height: 7),
      SizedBox(height: 44, child: Consumer<CaptionPresetService>(
        builder: (context, svc, _) => ListView(scrollDirection: Axis.horizontal, children: [
          for (final p in svc.all)
            Padding(padding: const EdgeInsets.only(right: 8), child: GestureDetector(
              onTap: () => _applyStyle(s, p),
              // a save of your own is yours to remove; the rest are not
              onLongPress: p.custom ? () => _removeCustomPreset(p) : null,
              child: Container(
                width: 94, alignment: Alignment.center, padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: p.bgEnabled ? Color(p.bgColor) : EdColors.bgAlt,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                      color: s.fontFamily == p.font ? brand : line,
                      width: s.fontFamily == p.font ? 2 : 1),
                ),
                child: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontFamily: p.font, color: Color(p.color),
                        fontWeight: p.bold ? FontWeight.w700 : FontWeight.w500, fontSize: 13)),
              ),
            )),
        ]),
      )),
      const SizedBox(height: 12),
      // Colour
      Row(children: [
        const SizedBox(width: 62, child: Text('Colour', style: TextStyle(fontSize: 12, color: EdColors.mut))),
        Expanded(child: SizedBox(height: 30, child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final c in swatches) Padding(padding: const EdgeInsets.only(right: 8), child: GestureDetector(onTap: () => _mutate(() => s.color = c), child: Container(width: 30, height: 30, decoration: BoxDecoration(color: Color(c), borderRadius: BorderRadius.circular(8), border: Border.all(color: s.color == c ? brand : line, width: s.color == c ? 2 : 1))))),
          GestureDetector(onTap: () => _quickColor(s), child: Container(width: 30, height: 30, alignment: Alignment.center, decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: line)), child: const Icon(Icons.add_rounded, size: 16, color: EdColors.mut))),
        ]))),
      ]),
      const SizedBox(height: 14),
      // Shadow — enable + the two client presets
      Row(children: [
        Expanded(child: _textFootBtn(s.shadow ? 'Shadow ✓' : 'Shadow', s.shadow ? brand : tile, s.shadow ? brand : line, s.shadow ? EdColors.onBrand : EdColors.ink, () => _mutate(() => s.shadow = !s.shadow))),
        const SizedBox(width: 8),
        Expanded(child: _shadowPresetBtn(s, 'Soft', 1.0, 0.5, 0.0, 45, tile, line, brand)),
        const SizedBox(width: 8),
        Expanded(child: _shadowPresetBtn(s, 'Drop', 0.65, 0.0, 8.0, -45, tile, line, brand)),
      ]),
      if (s.shadow) ...[
        const SizedBox(height: 8),
        _lightSlider('Opacity', s.shadowOpacity, 0.0, 1.0, (v) => setState(() { snap(); s.shadowOpacity = v; }), display: '${(s.shadowOpacity * 100).round()}%'),
        _lightSlider('Blur', s.shadowBlur, 0.0, 1.0, (v) => setState(() { snap(); s.shadowBlur = v; }), display: '${(s.shadowBlur * 100).round()}%'),
        _lightSlider('Distance', s.shadowDistance, 0.0, 20.0, (v) => setState(() { snap(); s.shadowDistance = v; }), display: s.shadowDistance.toStringAsFixed(0)),
        _lightSlider('Angle', s.shadowAngle, -180.0, 180.0, (v) => setState(() { snap(); s.shadowAngle = v; }), display: '${s.shadowAngle.round()}°'),
        const SizedBox(height: 6),
        Row(children: [const SizedBox(width: 62, child: Text('Shadow', style: TextStyle(fontSize: 12, color: EdColors.mut))), Expanded(child: _swatchRow(s.shadowColor, (c) => _mutate(() => s.shadowColor = c), brand, line))]),
      ],
      const SizedBox(height: 14),
      // Stroke
      _lightSlider('Stroke', s.strokeWidth, 0, 12, (v) => setState(() { snap(); s.strokeWidth = v; }), display: s.strokeWidth.toStringAsFixed(0)),
      if (s.strokeWidth > 0) Padding(padding: const EdgeInsets.only(top: 6), child: Row(children: [const SizedBox(width: 62, child: Text('Stroke', style: TextStyle(fontSize: 12, color: EdColors.mut))), Expanded(child: _swatchRow(s.strokeColor, (c) => _mutate(() => s.strokeColor = c), brand, line))])),
      const SizedBox(height: 14),
      // Background (renamed from "Box" per client §5) + its fill colour
      Row(children: [
        Expanded(child: _textFootBtn(s.bgEnabled ? 'Background ✓' : 'Background', s.bgEnabled ? brand : tile, s.bgEnabled ? brand : line, s.bgEnabled ? EdColors.onBrand : EdColors.ink, () => _mutate(() => s.bgEnabled = !s.bgEnabled))),
      ]),
      if (s.bgEnabled) Padding(padding: const EdgeInsets.only(top: 8), child: Row(children: [const SizedBox(width: 62, child: Text('Fill', style: TextStyle(fontSize: 12, color: EdColors.mut))), Expanded(child: _swatchRow(s.bgColor, (c) => _mutate(() => s.bgColor = c), brand, line, bg: true))])),
      const SizedBox(height: 16),
      const Divider(height: 1, color: EdColors.line),
      const SizedBox(height: 12),
      // Fine tuning + Motion — moved here so the Advance tab stays position+scale ONLY (client §3).
      const Text('Fine tuning', style: TextStyle(fontSize: 11.5, color: EdColors.mut, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      _lightSlider('Rotate', s.rotation * 180 / math.pi, -180, 180, (v) => setState(() { snap(); s.rotation = v * math.pi / 180; }), display: '${(s.rotation * 180 / math.pi).round()}°'),
      _lightSlider('Opacity', s.opacity, 0.1, 1.0, (v) => setState(() { snap(); s.opacity = v; }), display: '${(s.opacity * 100).round()}%'),
      _lightSlider('Letter', s.letterSpacing, -3, 12, (v) => setState(() { snap(); s.letterSpacing = v; }), display: s.letterSpacing.toStringAsFixed(1)),
      _lightSlider('Line gap', s.lineHeight, 0.6, 3.0, (v) => setState(() { snap(); s.lineHeight = v; }), display: s.lineHeight.toStringAsFixed(2)),
    ]);
  }

  Widget _animChip(SubtitleSegment s, String label, OverlayAnim a, Color tile, Color line, Color brand) => Expanded(
        child: GestureDetector(
          onTap: () => _mutate(() => s.anim = a),
          child: Container(height: 36, alignment: Alignment.center, decoration: BoxDecoration(color: s.anim == a ? EdColors.brandSurface : tile, borderRadius: BorderRadius.circular(9), border: Border.all(color: s.anim == a ? brand : line)), child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: s.anim == a ? brand : EdColors.ink))),
        ),
      );

  // ---- ADVANCE tab (client §3): ONLY text position + scale ----
  Widget _textAdvance(SubtitleSegment s, Color mut, Color tile, Color line, Color brand) {
    void snap() { if (!_gestureSnapped) { _snapshot(); _gestureSnapped = true; } }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _lineRow(s, mut, tile, line, brand),
      const SizedBox(height: 12),
      // Screen coordinates on the frame the sizes are named for, measured from
      // its centre: 0, 0 puts the layer dead centre, x runs right and y down,
      // so the top left quarter is -x, -y (client, 2026-12-14). The numbers
      // are where the layer's own centre sits.
      Builder(builder: (_) {
        final (fw, fh, box) = _frameAndBox(s);
        final bw = box.width, bh = box.height;
        final x = keepInside(s.dx * fw, bw, fw) - fw / 2;
        final y = keepInside(s.dy * fh, bh, fh) - fh / 2;
        final maxX = math.max(0.0, fw - bw) / 2, maxY = math.max(0.0, fh - bh) / 2;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _NumFieldLight(label: 'X px', value: x, min: -maxX, max: maxX, signed: true,
                onChanged: (v) => _mutate(() => s.dx = ((v.clamp(-maxX, maxX) + fw / 2) / fw).clamp(0.0, 1.0)))),
            const SizedBox(width: 8),
            Expanded(child: _NumFieldLight(label: 'Y px', value: y, min: -maxY, max: maxY, signed: true,
                onChanged: (v) => _mutate(() => s.dy = ((v.clamp(-maxY, maxY) + fh / 2) / fh).clamp(0.0, 1.0)))),
          ]),
          const SizedBox(height: 4),
          Text('On a ${fw.round()} x ${fh.round()} frame. 0, 0 is the centre; right and down are plus.',
              style: TextStyle(fontSize: 11, color: mut)),
        ]);
      }),
      const SizedBox(height: 12),
      _lightSlider('Scale', s.scale, 0.01, 4.0, (v) => setState(() { snap(); s.scale = _clampTextScale(s, v); }), display: '${(s.scale * 100).round()}%'),
      const SizedBox(height: 8),
      const Text('Position and scale only. Colour, shadow, stroke, motion & fine typography live in the Styling tab.',
          style: TextStyle(fontSize: 11, color: EdColors.inkFaint, height: 1.3)),
    ]);
  }

  /// The frame in size units (kRefFrameHeight tall, this clip's shape wide)
  /// and [s]'s box on it.
  (double, double, Size) _frameAndBox(SubtitleSegment s) {
    final v = _vc?.value;
    final nativeAr = (v == null || v.aspectRatio == 0) ? 9 / 16 : v.aspectRatio;
    final ar = _project!.aspect.ratio ?? nativeAr;
    const fh = kRefFrameHeight;
    final fw = fh * ar;
    return (fw, fh, layerBoxSize(s, scale: 1, frameWidth: fw));
  }

  /// Which timeline line this caption sits on.
  ///
  /// Captions that do not coincide share a line by themselves, which is right
  /// for one person talking and wrong for two — a reply that lands in a gap
  /// would read as the first speaker's. Choosing a line separates them, and
  /// the next caption added starts on the same one.
  Widget _lineRow(SubtitleSegment s, Color mut, Color tile, Color line, Color brand) {
    final used = <int>{for (final x in _project!.subtitles) if (x.kind == s.kind) x.line, s.line}.toList()..sort();
    Widget chip(String label, bool on, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: on ? brand : tile,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: on ? brand : line),
              ),
              child: Text(label,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: on ? EdColors.onBrand : EdColors.ink)),
            ),
          ),
        );
    return Row(children: [
      SizedBox(width: 40, child: Text('Track', style: TextStyle(fontSize: 12, color: mut))),
      Expanded(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final l in used)
              chip('${l + 1}', l == s.line, () => _mutate(() { s.line = l; _nextLine = l; })),
            chip('+ New', false, () => _mutate(() {
                  final n = used.last + 1;
                  s.line = n;
                  _nextLine = n;
                })),
          ]),
        ),
      ),
    ]);
  }

  /// One cell of the single-row project toolbar (client §4). Expanded so the six
  /// tools split the width evenly; icon over a tiny label, brand-fill when active.
  // ---------- the tool rows (client design, 2026-12-22) ----------
  // One row of main tools. A tap opens that tool's options in a second row
  // right under it, in place, instead of a sheet over the picture.

  Widget _mainMenu() {
    final p = _project!;
    void open(String id) => setState(() => _menu = _menu == id ? null : id);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        height: 60,
        child: Row(children: [
          _barTile(Icons.content_cut_rounded, 'Edit', () => open('edit'), on: _menu == 'edit'),
          _barTile(Icons.title_rounded, 'Text', () => open('text'), on: _menu == 'text'),
          _barTile(Icons.auto_awesome_rounded, 'Filter', () => open('filter'), on: _menu == 'filter'),
          _barTile(Icons.crop_rounded, p.aspect.isOriginal ? 'Aspect Ratio' : p.aspect.label, () => open('aspect'), on: _menu == 'aspect'),
          _barTile(Icons.texture_rounded, 'Background', () => open('bg'), on: _menu == 'bg'),
          _barTile(Icons.layers_rounded, 'Layers', _openLayers),
        ]),
      ),
      if (_menu != null) ...[
        const SizedBox(height: 8),
        AnimatedSize(
          duration: const Duration(milliseconds: 160),
          child: _subMenu(_menu!),
        ),
      ],
    ]);
  }

  /// A rounded tray holding one tool's options.
  Widget _tray(Widget child) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(color: _kChip, borderRadius: BorderRadius.circular(14), border: Border.all(color: EdColors.line)),
        child: child,
      );

  /// An option in a tray: icon over a label.
  Widget _subTile(IconData icon, String label, VoidCallback onTap, {bool on = false}) => Expanded(
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            height: 56,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(color: on ? EdColors.brand : Colors.transparent, borderRadius: BorderRadius.circular(10)),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 20, color: on ? EdColors.onBrand : EdColors.ink),
              const SizedBox(height: 4),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: on ? EdColors.onBrand : EdColors.ink)),
            ]),
          ),
        ),
      );

  Widget _subMenu(String id) {
    final p = _project!;
    switch (id) {
      case 'edit':
        return _tray(Row(children: [
          _subTile(Icons.call_split_rounded, 'Split', _splitAtPlayhead),
          _subTile(Icons.content_cut_rounded, 'Trim', () => setState(() => _trimMode = !_trimMode), on: _trimMode),
          _subTile(Icons.open_with_rounded, 'Transform', _openTransform,
              on: p.videoScale != 1.0 || p.videoDx != 0 || p.videoDy != 0 || p.videoFitContain),
          _subTile(Icons.blur_on_rounded, 'Blur', _addBlur),
        ]));
      case 'text':
        return _tray(Row(children: [
          _subTile(Icons.text_fields_rounded, 'Add Text', _addSubtitle),
          _subTile(Icons.emoji_emotions_outlined, 'Emojis', _openEmojiPicker),
          _subTile(Icons.add_photo_alternate_outlined, 'Stickers', _pickSticker),
        ]));
      case 'filter':
        return _tray(_lookStrip((look) => _mutate(() => p.lookId = look)));
      case 'aspect':
        return _tray(SizedBox(
          height: 56,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final opt in AspectOption.all)
              GestureDetector(
                onTap: () => _mutate(() {
                  p.aspect = opt;
                  // Fit, not Fill: a new ratio shows the whole picture rather
                  // than cropping the sides off someone's clip.
                  if (!opt.isOriginal) p.videoFitContain = true;
                }),
                child: Container(
                  width: 66,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: opt == p.aspect ? EdColors.brand : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: opt == p.aspect ? EdColors.brand : EdColors.line),
                  ),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text(opt.label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: opt == p.aspect ? EdColors.onBrand : EdColors.ink)),
                    if (opt.social != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(opt.social!, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 9, color: opt == p.aspect ? EdColors.onBrand.withValues(alpha: 0.75) : EdColors.inkMuted)),
                      ),
                  ]),
                ),
              ),
            const SizedBox(width: 6),
            Center(child: _fitChip('Fill', !p.videoFitContain, () => _mutate(() => p.videoFitContain = false))),
            const SizedBox(width: 6),
            Center(child: _fitChip('Fit', p.videoFitContain, () => _mutate(() => p.videoFitContain = true))),
          ]),
        ));
      case 'bg':
        // The colour behind the picture, where the picture does not reach.
        final shows = p.videoFitContain || p.videoScale < 1.0;
        return _tray(SizedBox(
          height: 56,
          child: Row(children: [
            const SizedBox(width: 8),
            _bgSwatch(0xFF000000, p.videoBgColor == 0xFF000000, () => _mutate(() => p.videoBgColor = 0xFF000000)),
            const SizedBox(width: 10),
            _bgSwatch(0xFFFFFFFF, p.videoBgColor == 0xFFFFFFFF, () => _mutate(() => p.videoBgColor = 0xFFFFFFFF)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                shows ? 'Fills the space around the video.' : 'Shows when the video is fit or scaled down.',
                style: const TextStyle(fontSize: 11.5, color: EdColors.inkMuted),
              ),
            ),
          ]),
        ));
    }
    return const SizedBox.shrink();
  }

  /// A selected caption's actions, as one row: back, then what can be done
  /// to it. Style and Transform open the full panel.
  Widget _textActions(SubtitleSegment s) {
    return SizedBox(
      height: 60,
      child: Row(children: [
        GestureDetector(
          onTap: () => setState(_deselect),
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 40, height: 56,
            margin: const EdgeInsets.only(right: 4),
            decoration: BoxDecoration(color: EdColors.brand, borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.keyboard_double_arrow_left_rounded, color: EdColors.onBrand, size: 22),
          ),
        ),
        _subTile(Icons.call_split_rounded, 'Split', _splitAtPlayhead),
        _subTile(Icons.text_format_rounded, 'Style', () => setState(() { _textTab = 0; _textPanelOpen = true; })),
        _subTile(Icons.edit_note_rounded, 'Edit captions', _editSelectedSubtitle),
        _subTile(Icons.copy_rounded, 'Duplicate', _duplicateSelected),
        _subTile(Icons.delete_outline_rounded, 'Delete', _deleteSelected),
        _subTile(Icons.crop_rotate_rounded, 'Transform', () => setState(() { _textTab = 2; _textPanelOpen = true; })),
      ]),
    );
  }

  Widget _barTile(IconData icon, String label, VoidCallback onTap, {bool on = false}) => Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: Container(
              decoration: BoxDecoration(
                color: on ? EdColors.brand : _kChip,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: on ? EdColors.brand : EdColors.line),
              ),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, color: on ? EdColors.onBrand : EdColors.ink, size: 20),
                const SizedBox(height: 4),
                // scale-down instead of clipping: "Transform" must fit six-up on a 360dp phone
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(label, maxLines: 1, style: TextStyle(color: on ? EdColors.onBrand : EdColors.ink, fontSize: 10, fontWeight: FontWeight.w600)),
                  ),
                ),
              ]),
            ),
          ),
        ),
      );

  /// A tile for the Layers → Add grid (secondary add-tools that used to crowd the
  /// bottom toolbar). Fixed square so the grid stays tidy.
  Widget _addTile(IconData icon, String label, VoidCallback onTap, {bool on = false}) => GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 50, height: 50, alignment: Alignment.center,
            decoration: BoxDecoration(color: on ? EdColors.brand : _kChip, borderRadius: BorderRadius.circular(14), border: Border.all(color: on ? EdColors.brand : EdColors.line)),
            child: Icon(icon, color: on ? EdColors.onBrand : EdColors.ink, size: 22),
          ),
          const SizedBox(height: 5),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: EdColors.inkMuted, fontSize: 10.5, fontWeight: FontWeight.w500)),
        ]),
      );

  IconData _alignIcon(TextAlignH a) => switch (a) {
        TextAlignH.left => Icons.format_align_left,
        TextAlignH.center => Icons.format_align_center,
        TextAlignH.right => Icons.format_align_right,
      };

  void _quickColor(SubtitleSegment s) {
    const swatches = [0xFFFFFFFF, 0xFF000000, 0xFF0E9E6E, 0xFFFFC400, 0xFF12B76A, 0xFF3B9EFF, 0xFF12B886, 0xFF9B5DE5, 0xFF12B886, 0xFF0E9E6E, 0xFF00D1B2, 0xFF17131F];
    showModalBottomSheet(
      context: context,
      backgroundColor: EdColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(builder: (context, setSheet) {
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 10, 18, 18 + MediaQuery.of(context).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Center(child: _Grabber()),
              const Text('Text color', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 15)),
              const SizedBox(height: 14),
              Wrap(spacing: 12, runSpacing: 12, children: [
                for (final c in swatches)
                  GestureDetector(
                    onTap: () { _mutate(() => s.color = c); setSheet(() {}); },
                    child: Container(width: 40, height: 40, decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: c == s.color ? _kAccent : EdColors.line, width: c == s.color ? 3 : 1))),
                  ),
              ]),
              const SizedBox(height: 18),
              // Hex code entry (client: "color code daalne ka option ho to sahi rahega")
              _HexColorField(
                value: s.color,
                onChanged: (c) { _mutate(() => s.color = c); setSheet(() {}); },
              ),
            ]),
          ),
        );
      }),
    );
  }

  /// The looks, as live swatches of the clip's own frame rather than labels.
  ///
  /// A name like "Faded" means nothing until you see it on your footage, so
  /// each chip grades the project's own poster through the same matrix the
  /// canvas and the export use - what you tap is what you get.
  Widget _lookStrip(void Function(String id) onPick) {
    final current = _project!.lookId;
    return SizedBox(
      height: 86,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: VideoLook.all.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (_, i) {
          final look = VideoLook.all[i];
          final on = look.id == current;
          return GestureDetector(
            onTap: () => onPick(look.id),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 58, height: 58,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: on ? _kAccent : EdColors.line, width: on ? 2 : 1),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(on ? 10 : 11),
                  child: _lookSwatch(look),
                ),
              ),
              const SizedBox(height: 5),
              Text(look.label,
                  style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                      color: on ? _kAccent : EdColors.inkMuted)),
            ]),
          );
        },
      ),
    );
  }

  /// One chip's picture: the clip's thumbnail under the look, or - when there
  /// is no thumbnail to grade - a colour ramp, which still shows what the look
  /// does to warmth, contrast and saturation.
  Widget _lookSwatch(VideoLook look) {
    final url = widget.clip?.thumb ?? widget.resume?.thumb;
    final Widget base = url == null || url.isEmpty
        ? const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [Color(0xFFE8734A), Color(0xFF5B7A99), Color(0xFF1C2333)],
              ),
            ),
          )
        : Image.network(url, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const ColoredBox(color: EdColors.mediaPlaceholder));
    return look.isIdentity
        ? base
        : ColorFiltered(colorFilter: ColorFilter.matrix(look.matrix), child: base);
  }

  Widget _fitChip(String label, bool on, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
          decoration: BoxDecoration(
            color: on ? _kAccent : _kChip,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: on ? _kAccent : EdColors.line),
          ),
          child: Text(label, style: TextStyle(color: on ? EdColors.onBrand : EdColors.ink, fontWeight: FontWeight.w600, fontSize: 13)),
        ),
      );

  Widget _bgSwatch(int color, bool on, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 28, height: 28,
          decoration: BoxDecoration(color: Color(color), shape: BoxShape.circle, border: Border.all(color: on ? _kAccent : EdColors.line, width: on ? 2.5 : 1)),
        ),
      );

  /// Transform tool (client §1): explicit controls to SCALE (down or up) and
  /// POSITION the video inside the frame, plus the frame background for any gap.
  /// Mirrors the canvas pinch/drag but discoverable and precise. WYSIWYG on export.
  Future<void> _openTransform() async {
    final p = _project!;
    var snapped = false;
    void snap() { if (!snapped) { _snapshot(); snapped = true; } }
    Widget posSlider(String label, double value, double lim, ValueChanged<double> onChanged) {
      final enabled = lim > 0.0001;
      final l = enabled ? lim : 0.5;
      return Row(children: [
        SizedBox(width: 96, child: Text(label, style: const TextStyle(color: EdColors.inkMuted, fontWeight: FontWeight.w500, fontSize: 13))),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(activeTrackColor: _kAccent, thumbColor: Colors.white, inactiveTrackColor: EdColors.line, trackHeight: 4, overlayColor: _kAccent.withOpacity(0.15), thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5, elevation: 1.5), overlayShape: const RoundSliderOverlayShape(overlayRadius: 16)),
            child: Slider(value: value.clamp(-l, l), min: -l, max: l, onChanged: enabled ? onChanged : null),
          ),
        ),
        SizedBox(width: 52, child: Text('${(value * 100).round()}%', textAlign: TextAlign.right, style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 12, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]))),
      ]);
    }
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: EdColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(builder: (context, setSheet) {
        final lims = _videoPanLimits(p.videoScale);
        final changed = p.videoScale != 1.0 || p.videoDx != 0 || p.videoDy != 0 || p.videoFitContain;
        return SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, 10, 18, 16 + MediaQuery.of(context).viewPadding.bottom),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Center(child: _Grabber()),
                const Text('Transform', style: TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 16)),
                const SizedBox(height: 4),
                const Text('Scale and position the video in the frame.', style: TextStyle(color: EdColors.inkMuted, fontSize: 12)),
                const SizedBox(height: 16),
                // Scale — now goes BELOW 1× (client: scale the video down).
                _fadeRowPercent('Scale', p.videoScale, 0.25, 4.0, (v) {
                  snap();
                  setSheet(() {
                    p.videoScale = v;
                    final l = _videoPanLimits(v);
                    p.videoDx = p.videoDx.clamp(-l.x, l.x);
                    p.videoDy = p.videoDy.clamp(-l.y, l.y);
                    setState(() {});
                  });
                }),
                posSlider('Position X', p.videoDx, lims.x, (v) { snap(); setSheet(() { p.videoDx = v; setState(() {}); }); }),
                posSlider('Position Y', p.videoDy, lims.y, (v) { snap(); setSheet(() { p.videoDy = v; setState(() {}); }); }),
                if (lims.x > 0.0001 || lims.y > 0.0001) ...[
                  const SizedBox(height: 8),
                  // Typed as well as dragged: a slider cannot hit a round number,
                  // and lining two clips up by eye is not a thing anyone enjoys.
                  Row(children: [
                    Expanded(child: _NumField(
                      label: 'X %', value: p.videoDx * 100, min: -lims.x * 100, max: lims.x * 100,
                      onChanged: (v) { snap(); setSheet(() { p.videoDx = (v / 100).clamp(-lims.x, lims.x); setState(() {}); }); })),
                    const SizedBox(width: 10),
                    Expanded(child: _NumField(
                      label: 'Y %', value: p.videoDy * 100, min: -lims.y * 100, max: lims.y * 100,
                      onChanged: (v) { snap(); setSheet(() { p.videoDy = (v / 100).clamp(-lims.y, lims.y); setState(() {}); }); })),
                  ]),
                ],
                if (lims.x <= 0.0001 && lims.y <= 0.0001)
                  const Padding(padding: EdgeInsets.only(top: 2), child: Text('Zoom in or scale down to reposition.', style: TextStyle(color: EdColors.inkFaint, fontSize: 11, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]))),
                const SizedBox(height: 14),
                // Fit vs Fill + the background fill shown behind a scaled-down / letterboxed video.
                Row(children: [
                  _fitChip('Fill', !p.videoFitContain, () { _mutate(() => p.videoFitContain = false); setSheet(() {}); }),
                  const SizedBox(width: 10),
                  _fitChip('Fit', p.videoFitContain, () { _mutate(() => p.videoFitContain = true); setSheet(() {}); }),
                ]),
                if (changed) ...[
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () { _mutate(() { p.videoScale = 1.0; p.videoDx = 0; p.videoDy = 0; p.videoFitContain = false; }); setSheet(() {}); },
                      icon: const Icon(Icons.restart_alt_rounded, size: 18, color: _kAccent),
                      label: const Text('Reset', style: TextStyle(color: _kAccent, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                SizedBox(width: double.infinity, child: PrimaryButton(label: 'Done', icon: Icons.check, onPressed: () => Navigator.pop(context))),
              ]),
            ),
          ),
        );
      }),
    );
  }

  Widget _tool(IconData icon, String label, VoidCallback onTap, {bool danger = false, bool active = false}) {
    final c = danger ? EdColors.errText : (active ? EdColors.onBrand : EdColors.ink);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: InkWell(
        onTap: onTap,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(
              color: active ? EdColors.brand : _kChip,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: active ? EdColors.brand : EdColors.line),
            ),
            child: Icon(icon, color: c, size: 20),
          ),
          if (label.isNotEmpty) ...[
            const SizedBox(height: 4),
            // under the tile, on the panel: on-brand colour here was white on white
            Text(label, style: TextStyle(color: danger ? EdColors.errText : EdColors.ink, fontSize: 10, fontWeight: active ? FontWeight.w700 : FontWeight.w500)),
          ],
        ]),
      ),
    );
  }
}

/// Spec §4.6 sheet grabber — 38×4 lineStrong pill.
class _Grabber extends StatelessWidget {
  const _Grabber();
  @override
  Widget build(BuildContext context) => Container(
        width: 38, height: 4, margin: const EdgeInsets.only(bottom: 16),
        decoration: BoxDecoration(color: EdColors.lineStrong, borderRadius: BorderRadius.circular(999)),
      );
}

/// A hex color code input (e.g. `#0E9E6E`) with a live swatch. Lets the user
/// type any exact color — client asked for a "color code daalne ka option".
class _HexColorField extends StatefulWidget {
  const _HexColorField({required this.value, required this.onChanged});
  final int value; // ARGB
  final ValueChanged<int> onChanged;

  @override
  State<_HexColorField> createState() => _HexColorFieldState();
}

class _HexColorFieldState extends State<_HexColorField> {
  late final TextEditingController _ctl;

  @override
  void initState() {
    super.initState();
    _ctl = TextEditingController(text: _toHex(widget.value));
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  static String _toHex(int argb) => '#${(argb & 0xFFFFFF).toRadixString(16).toUpperCase().padLeft(6, '0')}';

  int? _parse(String raw) {
    var h = raw.trim().replaceAll('#', '').replaceAll('0x', '');
    if (h.length == 3) h = h.split('').map((c) => '$c$c').join(); // #abc → #aabbcc
    if (h.length == 6) {
      final v = int.tryParse(h, radix: 16);
      if (v != null) return 0xFF000000 | v;
    }
    if (h.length == 8) return int.tryParse(h, radix: 16);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final preview = _parse(_ctl.text) ?? widget.value;
    return Row(children: [
      Container(
        width: 40, height: 40,
        decoration: BoxDecoration(color: Color(preview), borderRadius: BorderRadius.circular(10), border: Border.all(color: EdColors.line)),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: TextField(
          controller: _ctl,
          style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()], letterSpacing: 1),
          cursorColor: _kAccent,
          textCapitalization: TextCapitalization.characters,
          onChanged: (v) {
            final c = _parse(v);
            setState(() {});
            if (c != null) widget.onChanged(c);
          },
          decoration: InputDecoration(
            prefixText: '',
            hintText: '#0E9E6E',
            hintStyle: const TextStyle(color: EdColors.inkFaint),
            filled: true, fillColor: EdColors.surface, isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: EdColors.line)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: EdColors.line)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: _kAccent, width: 1.5)),
          ),
        ),
      ),
    ]);
  }
}

/// Closing the keyboard with Back leaves a text field focused, so a typed
/// number used to sit there unapplied. This drops the focus when the keyboard
/// goes away, which is what applies it.
mixin _ApplyOnKeyboardClose<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  FocusNode get numFocus;
  double _keyboard = 0;

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final now = View.of(context).viewInsets.bottom;
    if (_keyboard > 0 && now == 0 && numFocus.hasFocus) numFocus.unfocus();
    _keyboard = now;
  }
}

/// A compact numeric entry field for the editor (exact size / X / Y / scale).
/// Holds its own controller so typing is stable; commits on submit or focus loss.
class _NumField extends StatefulWidget {
  const _NumField({super.key, required this.label, required this.value, required this.min, required this.max, required this.onChanged, this.decimals = 0});
  final String label;
  final double value, min, max;
  final int decimals;
  final ValueChanged<double> onChanged;

  @override
  State<_NumField> createState() => _NumFieldState();
}

class _NumFieldState extends State<_NumField> with WidgetsBindingObserver, _ApplyOnKeyboardClose {
  @override
  FocusNode get numFocus => _f;
  late final TextEditingController _c;
  late final FocusNode _f;

  @override
  void initState() {
    super.initState();
    _c = TextEditingController(text: _fmt(widget.value));
    _f = FocusNode()..addListener(() { if (!_f.hasFocus) _commit(); });
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant _NumField old) {
    super.didUpdateWidget(old);
    // reflect external changes (slider/drag) only while not being edited
    if (!_f.hasFocus && (widget.value - old.value).abs() > 0.001) _c.text = _fmt(widget.value);
  }

  String _fmt(double v) => widget.decimals == 0 ? v.round().toString() : v.toStringAsFixed(widget.decimals);

  // Show what the editor actually kept: it may hold the value tighter than
  // min/max (an end before its start), and the typed number must not stay.
  void _showKept() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _c.text = _fmt(widget.value);
      });

  void _commit() {
    // Nothing typed: no edit, and no undo step.
    if (_c.text.trim() == _fmt(widget.value)) return;
    final v = double.tryParse(_c.text.trim());
    if (v != null) {
      final clamped = v.clamp(widget.min, widget.max);
      widget.onChanged(clamped);
      _c.text = _fmt(clamped);
      _showKept();
    } else {
      _c.text = _fmt(widget.value);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(widget.label, style: const TextStyle(color: EdColors.inkMuted, fontSize: 11, fontWeight: FontWeight.w500)),
      const SizedBox(height: 4),
      TextField(
        controller: _c,
        focusNode: _f,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textAlign: TextAlign.center,
        style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 14, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]),
        cursorColor: _kAccent,
        onSubmitted: (_) => _commit(),
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 9),
          filled: true,
          fillColor: EdColors.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: const BorderSide(color: EdColors.line)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: const BorderSide(color: EdColors.line)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: const BorderSide(color: _kAccent, width: 1.5)),
        ),
      ),
    ]);
  }
}

/// Light-styled numeric field for the white text panel (dark text on light).
class _NumFieldLight extends StatefulWidget {
  const _NumFieldLight({required this.label, required this.value, required this.min, required this.max, required this.onChanged, this.decimals = 0, this.signed = false});
  final bool signed;
  final String label;
  final double value, min, max;
  final int decimals;
  final ValueChanged<double> onChanged;
  @override
  State<_NumFieldLight> createState() => _NumFieldLightState();
}

class _NumFieldLightState extends State<_NumFieldLight> with WidgetsBindingObserver, _ApplyOnKeyboardClose {
  @override
  FocusNode get numFocus => _f;
  late final TextEditingController _c;
  late final FocusNode _f;
  @override
  void initState() {
    super.initState();
    _c = TextEditingController(text: _fmt(widget.value));
    _f = FocusNode()..addListener(() { if (!_f.hasFocus) _commit(); });
    WidgetsBinding.instance.addObserver(this);
  }
  @override
  void didUpdateWidget(covariant _NumFieldLight old) {
    super.didUpdateWidget(old);
    if (!_f.hasFocus && (widget.value - old.value).abs() > 0.001) _c.text = _fmt(widget.value);
  }
  String _fmt(double v) => widget.decimals == 0 ? v.round().toString() : v.toStringAsFixed(widget.decimals);
  // Show what the editor actually kept: it may hold the value tighter than
  // min/max (an end before its start), and the typed number must not stay.
  void _showKept() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _c.text = _fmt(widget.value);
      });

  void _commit() {
    // Nothing typed: no edit, and no undo step.
    if (_c.text.trim() == _fmt(widget.value)) return;
    final v = double.tryParse(_c.text.trim());
    if (v != null) { final cl = v.clamp(widget.min, widget.max); widget.onChanged(cl); _c.text = _fmt(cl); _showKept(); }
    else { _c.text = _fmt(widget.value); }
  }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); _c.dispose(); _f.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(widget.label, style: const TextStyle(color: EdColors.inkMuted, fontSize: 11)),
      const SizedBox(height: 4),
      TextField(
        controller: _c, focusNode: _f,
        keyboardType: TextInputType.numberWithOptions(decimal: true, signed: widget.signed),
        textAlign: TextAlign.center,
        style: const TextStyle(color: EdColors.ink, fontWeight: FontWeight.w600, fontSize: 14, fontFamily: kSans, fontFeatures: const [FontFeature.tabularFigures()]),
        cursorColor: _kAccent,
        onSubmitted: (_) => _commit(),
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 9),
          filled: true, fillColor: EdColors.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: const BorderSide(color: EdColors.line)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: const BorderSide(color: EdColors.line)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: const BorderSide(color: _kAccent, width: 1.5)),
        ),
      ),
    ]);
  }
}

