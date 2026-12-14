import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../models/editor_state.dart';
import '../../services/creator_service.dart';
import '../../widgets/primary_button.dart';
import '../editor/editor_screen.dart';

// What a customer can change about this clip. The page's name is the 'handle'
// layer, which the app now calls the logo. Clips uploaded under older labels
// keep them; they are free text that only an admin reads.
const _allLayers = ['title', 'subtitle', 'handle', 'cta', 'ending', 'aspect'];

class UploadClipScreen extends StatefulWidget {
  const UploadClipScreen({super.key});
  @override
  State<UploadClipScreen> createState() => _UploadClipScreenState();
}

class _UploadClipScreenState extends State<UploadClipScreen> {
  final _title = TextEditingController();
  final _movie = TextEditingController();
  final _genre = TextEditingController();
  final _language = TextEditingController(text: 'English');
  final _category = TextEditingController();
  final _tags = TextEditingController();
  String _access = 'free';
  final Set<String> _layers = {'title', 'subtitle', 'handle'};
  /// The headline across the top of the video, and the page's name as its
  /// logo. Typed here, they become layers the creator can then place and
  /// style in Lay it out - the client's "title / caption" and "logo with text".
  final _headline = TextEditingController();
  final _logoText = TextEditingController();
  /// Whether the clip's name below was typed by hand. Until it is, it follows
  /// the headline, which is usually what the clip is called.
  bool _nameTyped = false;
  double _baseShort = 0; // short edge of the picked file, the frame text sizes are in
  bool _busy = false;
  bool _uploading = false;
  String? _baseKey;
  /// The picked file stays on hand after upload so the author can lay layers out
  /// on the real footage without re-downloading what they just sent.
  String? _baseLocalPath;
  /// The layer set that ships WITH this clip — the customer opens these in the
  /// same editor and restyles them (colour, font, wording) before exporting.
  Map<String, dynamic>? _overlays;
  double _baseDuration = 0;  // read from the picked file, for fitting captions
  String? _markKey;          // the creator's mark, as a storage key
  String? _markName;
  String? _markLocalPath;    // the same mark on this device, to place it on the footage
  int _srtCount = 0;         // captions brought in from a subtitle file
  bool _importing = false;
  bool _markUploading = false;
  String? _srtName;          // the subtitle file's name, to say where captions came from

  Future<void> _pickBase() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.video);
    if (res == null || res.files.single.path == null) return;
    setState(() => _uploading = true);
    try {
      final key = await context.read<CreatorService>().uploadBaseClip(res.files.single.path!, res.files.single.name);
      final (dur, short) = await _probe(res.files.single.path!);
      setState(() {
        _baseKey = key;
        _baseLocalPath = res.files.single.path;
        _baseDuration = dur;
        _baseShort = short;
      });
      // Subtitles may have been chosen first, with nothing to measure them
      // against. A caption that starts past the end renders nowhere, which
      // reads as the file having failed.
      _fitCaptionsToClip();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Video uploaded')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('Upload failed. Please try again.')));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// How long the picked file actually is.
  ///
  /// The creator's own number is not evidence — the field is free text and the
  /// server corrects it from the file later anyway. Captions have to be cut to
  /// the real length or they land outside the footage.
  ///
  /// The frame's short edge comes too: text sizes are in the video's pixels,
  /// so the layers written here have to say which frame they mean.
  Future<(double, double)> _probe(String path) async {
    try {
      final info = (await FFprobeKit.getMediaInformation(path)).getMediaInformation();
      final d = info?.getDuration();
      var short = 0.0;
      for (final st in info?.getStreams() ?? const []) {
        if (st.getType() == 'video') {
          final w = st.getWidth(), h = st.getHeight();
          if (w != null && h != null && w > 0 && h > 0) short = ((w < h ? w : h) as num).toDouble();
          break;
        }
      }
      return (d == null ? 0.0 : (double.tryParse(d) ?? 0.0), short);
    } catch (_) {
      return (0.0, 0.0);
    }
  }

  /// Keep imported captions inside the footage, and say how many went.
  void _fitCaptionsToClip() {
    final d = _baseDuration;
    final subs = (_overlays?['subs'] as List?) ?? const [];
    if (d <= 0 || subs.isEmpty) return;
    final kept = <dynamic>[];
    var cut = false;
    for (final raw in subs) {
      if (raw is! Map) continue;
      final s = (raw['s'] as num?)?.toDouble() ?? 0;
      final e = (raw['e'] as num?)?.toDouble() ?? 0;
      if (s >= d) continue;
      if (e > d) cut = true;
      kept.add({...raw, 'e': e > d ? d : e});
    }
    final dropped = subs.length - kept.length;
    // a title or logo typed before the video ran "to the end", whatever that was
    if (dropped <= 0 && !cut) return;
    setState(() {
      _overlays = {...?_overlays, 'subs': kept};
      // the subtitle count is captions only, not the title or logo
      if (_srtCount > 0) {
        _srtCount = kept.where((r) => r is Map && r['k'] != 'title' && r['k'] != 'handle').length;
      }
    });
    if (dropped > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('$dropped caption${dropped == 1 ? '' : 's'} fell outside the clip and '
            '${dropped == 1 ? 'was' : 'were'} removed'),
      ));
    }
  }

  /// Captions from a subtitle file, laid onto the clip.
  ///
  /// This is how subtitles arrive from every transcription tool there is, and
  /// without it the only way in was to type each caption and both its
  /// timestamps by hand — which nobody does for a forty-caption file. Parsed
  /// on the server so the web creator gets the same layers from the same file.
  Future<void> _importSubtitles() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['srt', 'vtt', 'txt'],
    );
    final path = res?.files.single.path;
    if (path == null) return;
    setState(() => _importing = true);
    try {
      final text = await File(path).readAsString();
      final caps = await context.read<CreatorService>()
          .parseSubtitles(text, duration: _baseDuration > 0 ? _baseDuration : null);
      setState(() {
        // Captions join whatever the author already laid out rather than
        // replacing it: a creator who styled a handle and a CTA first should
        // not lose them by importing their subtitles second.
        final existing = [...((_overlays?['subs'] as List?) ?? const [])];
        // the server sends sizes as 720p-preview pixels; the layer set is in
        // frame units
        final inFrameUnits = [
          for (final c in caps)
              {
                ...c,
                'fs': ((c['fs'] as num?)?.toDouble() ?? 44) * kLegacyPresetToRef,
                'sw': ((c['sw'] as num?)?.toDouble() ?? 0) * kLegacyPresetToRef,
                'ls': ((c['ls'] as num?)?.toDouble() ?? 0) * kLegacyPresetToRef,
              },
        ];
        _overlays = {...?_overlays, 'tu': 1, 'subs': [...existing, ...inFrameUnits]};
        _srtCount = caps.length;
        _srtName = res!.files.single.name;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${caps.length} caption${caps.length == 1 ? '' : 's'} added. '
              'Style and place them in Lay it out.'),
        ));
      }
    } on SubtitleImportError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("Couldn't read that file. Try an .srt or .vtt.")));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  /// The creator's image logo, drawn on every customer's copy of this clip.
  Future<void> _pickMark() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'webp'],
    );
    final file = res?.files.single;
    if (file?.path == null) return;
    await _uploadMark(file!.path!, file.name);
  }

  /// Send an image logo up and keep its key. Also used for one added inside
  /// Lay it out: that one lived only on this phone, so no customer ever saw it.
  Future<void> _uploadMark(String path, String name) async {
    setState(() => _markUploading = true);
    try {
      final key = await context.read<CreatorService>().uploadMark(path, name);
      setState(() {
        _markKey = key;
        _markName = name;
        _markLocalPath = path;
      });
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Logo added')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('That upload did not go through. Please try again.')));
      }
    } finally {
      if (mounted) setState(() => _markUploading = false);
    }
  }

  /// The first layer of [kind] in the layer set, if there is one.
  Map<String, dynamic>? _layerOf(String kind) {
    for (final raw in (_overlays?['subs'] as List?) ?? const []) {
      if (raw is Map && raw['k'] == kind) return Map<String, dynamic>.from(raw);
    }
    return null;
  }

  /// Put the typed headline and logo into the layer set.
  ///
  /// A layer that is already there keeps its place and look and takes the
  /// new words; a field left empty takes its layer out. Called before Lay it
  /// out opens and before the clip is sent, so what was typed is what ships.
  void _syncTextLayers() {
    final subs = [...((_overlays?['subs'] as List?) ?? const [])];
    final end = _baseDuration > 0 ? _baseDuration : 600.0;
    var z = 0.0;
    for (final raw in subs) {
      if (raw is Map && raw['z'] is num && (raw['z'] as num) >= z) z = (raw['z'] as num).toDouble() + 1;
    }
    void put(String kind, String text, SubtitleSegment Function() fresh) {
      final i = subs.indexWhere((raw) => raw is Map && raw['k'] == kind);
      if (text.isEmpty) {
        if (i >= 0) subs.removeAt(i);
        return;
      }
      if (i >= 0) {
        final layer = Map<String, dynamic>.from(subs[i] as Map);
        if (layer['t'] != text) {
          // coloured words belong to the words they were on
          layer.remove('rs');
          layer['t'] = text;
        }
        subs[i] = layer;
      } else {
        subs.add(fresh().toJson());
      }
    }

    // the same looks the editor's Title and Logo give a new layer
    put('title', _headline.text.trim(), () => SubtitleSegment(
        text: _headline.text.trim(), start: 0, end: end, fontSize: 78, dx: 0.5, dy: 0.12,
        bold: true, z: z++, kind: 'title'));
    put('handle', _logoText.text.trim(), () => SubtitleSegment(
        text: _logoText.text.trim(), start: 0, end: end, fontSize: 44, dx: 0.82, dy: 0.20,
        bold: true, shadow: true, shadowOpacity: 0.8, z: z++, kind: 'handle'));
    if (subs.isEmpty && _overlays == null) return;
    _overlays = {...?_overlays, 'tu': 1, 'subs': subs};
  }

  /// Opens the editor in AUTHOR mode on the file just picked. What comes back
  /// is the clip's shipped layer set — captions positioned and styled on the
  /// real footage, which every customer then edits rather than starting blank.
  Future<void> _designLayers() async {
    final path = _baseLocalPath;
    if (path == null) return;
    _syncTextLayers();
    // The mark goes in with the layers. Without it the author was told to
    // place a mark the editor had never been given.
    final initial = _overlays == null && _markLocalPath == null
        ? null
        : {...?_overlays, if (_markLocalPath != null) 'logoPath': _markLocalPath};
    final result = await context.push<Object?>('/editor', extra: {
      'authorFile': path,
      'authorInitial': initial,
      'title': _title.text.trim().isEmpty ? 'Design layers' : _title.text.trim(),
    });
    if (result is Map<String, dynamic> && mounted) {
      final markPath = result.remove(EditorScreen.authorMarkPathKey) as String?;
      setState(() {
        _overlays = result;
        // A mark deleted while laying out must not go out on every
        // customer's copy anyway.
        if (markPath == null) {
          _markKey = null;
          _markName = null;
          _markLocalPath = null;
        }
        // the words as they were left in Lay it out, which is free to change them
        _headline.text = (_layerOf('title')?['t'] as String?) ?? '';
        _logoText.text = (_layerOf('handle')?['t'] as String?) ?? '';
      });
      // An image logo picked inside Lay it out exists only on this phone
      // until it is sent up.
      if (markPath != null && markPath != _markLocalPath) {
        await _uploadMark(markPath, _fileName(markPath));
      }
      if (!mounted) return;
      final n = (result['subs'] as List?)?.length ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$n layer${n == 1 ? '' : 's'} attached to this clip')));
    }
  }

  int get _overlayCount => (_overlays?['subs'] as List?)?.length ?? 0;

  /// The authored layers as the server stores them: the mark as a KEY, never a
  /// URL — the server signs a fresh one for each customer who opens the clip.
  Map<String, dynamic>? get _overlaysPayload {
    if (_overlays == null && _markKey == null) return null;
    return {
      // Text sizes mean pixels of the frame they were set on. Lay it out
      // records its own; layers made only here were set against this file.
      if (_baseShort > 0) 'authoredShort': _baseShort,
      ...?_overlays,
      if (_markKey != null) 'logoKey': _markKey,
    };
  }

  @override
  void dispose() {
    for (final c in [_title, _movie, _genre, _language, _category, _tags, _headline, _logoText]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_baseKey == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Add the video first')));
      return;
    }
    if (_title.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Add a clip name')));
      return;
    }
    _syncTextLayers();
    setState(() => _busy = true);
    try {
      await context.read<CreatorService>().createClip({
        'title': _title.text.trim(),
        'movie_name': _movie.text.trim().isEmpty ? null : _movie.text.trim(),
        'genre': _genre.text.trim().isEmpty ? null : _genre.text.trim(),
        'language': _language.text.trim(),
        'tags': _tags.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
        'layers': _layers.toList(),
        'access': _access,
        'base_clip_path': _baseKey,
        'overlays': _overlaysPayload,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Clip submitted')));
        context.pop();
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That did not go through. Please try again.')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _choice(String label, bool selected, VoidCallback onTap) {
    return Semantics(
      selected: selected,
      button: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? AppColors.ink : AppColors.surface,
            borderRadius: BorderRadius.circular(R.pill),
            border: Border.all(color: selected ? AppColors.ink : AppColors.line),
          ),
          child: Text(label,
              style: TextStyle(
                  fontFamily: kSans,
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? AppColors.bg : AppColors.inkMuted)),
        ),
      ),
    );
  }

  /// Uploads and layout that Back would throw away. The base clip alone can
  /// take minutes on a phone connection.
  bool get _hasWork =>
      _baseKey != null || _markKey != null || _overlays != null ||
      _headline.text.trim().isNotEmpty || _logoText.text.trim().isNotEmpty;

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard this upload?', style: TextStyle(fontWeight: FontWeight.w700)),
        content: const Text('The clip, subtitles, title, logo and layers added here will be lost.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep editing')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Discard', style: TextStyle(color: AppColors.errText, fontWeight: FontWeight.w700))),
        ],
      ),
    );
    if (leave == true && mounted) context.pop();
  }

  static String _mmss(double sec) {
    final s = sec.round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  static String _fileName(String path) => path.split(RegExp(r'[\\/]')).last;

  /// One step of the upload. The number is the order the work happens in;
  /// a finished step swaps it for a tick.
  Widget _step({
    required int n,
    required bool done,
    required String title,
    bool optional = false,
    bool enabled = true,
    String? action,
    bool busy = false,
    VoidCallback? onTap,
    required Widget body,
  }) {
    final tappable = enabled && !busy && onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(R.large),
        child: InkWell(
          borderRadius: BorderRadius.circular(R.large),
          onTap: tappable ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Semantics(
                label: done ? 'Step $n, done' : 'Step $n',
                child: Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: done ? AppColors.ink : AppColors.surface,
                    shape: BoxShape.circle,
                    border: done ? null : Border.all(color: AppColors.lineStrong, width: 1.5),
                  ),
                  child: done
                      ? const Icon(Icons.check_rounded, size: 18, color: AppColors.bg)
                      : ExcludeSemantics(
                          child: Text('$n', style: const TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.ink))),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    height: 30,
                    child: Row(children: [
                      Text(title, style: const TextStyle(fontFamily: kSans, fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.ink)),
                      if (optional) ...[
                        const SizedBox(width: 8),
                        const Text('Optional', style: TextStyle(fontFamily: kSans, fontSize: 13, color: AppColors.inkFaint)),
                      ],
                      const Spacer(),
                      if (busy)
                        const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.ink))
                      else if (action != null && enabled)
                        Text(action, style: const TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.ink, decoration: TextDecoration.underline)),
                    ]),
                  ),
                  const SizedBox(height: 2),
                  body,
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  static const _note = TextStyle(fontFamily: kSans, fontSize: 14, height: 1.4, color: AppColors.inkMuted);

  Widget _tag(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(R.pill)),
        child: Text(t, style: const TextStyle(fontFamily: kSans, fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.ink)),
      );

  static const _layerNames = {
    'title': 'Title',
    'subtitle': 'Subtitles',
    'handle': 'Logo',
    'cta': 'Call to action',
    'ending': 'Ending',
    'aspect': 'Aspect ratio',
  };

  @override
  Widget build(BuildContext context) {
    final hasVideo = _baseKey != null;
    return PopScope(
      canPop: !_hasWork,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(
          backgroundColor: AppColors.bg,
          leading: IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          titleSpacing: 0,
          title: const Text('New clip', style: TextStyle(fontFamily: kSans, fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.ink)),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            _step(
              n: 1,
              done: hasVideo,
              title: 'Video',
              action: hasVideo ? 'Replace' : 'Choose',
              busy: _uploading,
              onTap: _uploading ? null : _pickBase,
              body: hasVideo && _baseLocalPath != null
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_fileName(_baseLocalPath!), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: kSans, fontSize: 14, color: AppColors.ink)),
                      if (_baseDuration > 0) ...[const SizedBox(height: 6), _tag(_mmss(_baseDuration))],
                    ])
                  : Text(_uploading ? 'Uploading the video…' : 'The clip customers will edit and export.', style: _note),
            ),
            const SizedBox(height: 10),
            _step(
              n: 2,
              done: _srtCount > 0,
              title: 'Subtitles',
              optional: true,
              action: _srtCount > 0 ? 'Replace' : 'Choose',
              busy: _importing,
              onTap: _importing ? null : _importSubtitles,
              body: Text(
                _srtCount > 0
                    ? '$_srtCount caption${_srtCount == 1 ? '' : 's'}${_srtName == null ? '' : ' from $_srtName'}${_baseDuration > 0 ? ', cut to the clip' : ''}'
                    : 'An .srt or .vtt file. The timings come with it.',
                style: _note,
              ),
            ),
            const SizedBox(height: 10),
            _step(
              n: 3,
              done: _headline.text.trim().isNotEmpty,
              title: 'Title',
              optional: true,
              body: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  controller: _headline,
                  textCapitalization: TextCapitalization.sentences,
                  maxLines: 2,
                  minLines: 1,
                  onChanged: (v) => setState(() {
                    if (!_nameTyped) _title.text = v.trim();
                  }),
                  decoration: const InputDecoration(
                    labelText: 'Across the top of the video',
                    hintText: 'Some people are worth melting for',
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            _step(
              n: 4,
              done: _logoText.text.trim().isNotEmpty || _markKey != null,
              title: 'Logo',
              optional: true,
              body: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextField(
                    controller: _logoText,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Logo text',
                      hintText: '@yourpage',
                    ),
                  ),
                  const SizedBox(height: 10),
                  // an image logo as well, or instead
                  Row(children: [
                    if (_markKey != null && _markLocalPath != null)
                      Container(
                        width: 36,
                        height: 36,
                        margin: const EdgeInsets.only(right: 10),
                        decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(8)),
                        clipBehavior: Clip.antiAlias,
                        child: Image.file(File(_markLocalPath!), fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                      ),
                    Expanded(
                      child: Text(
                        _markKey == null ? 'Or an image logo, a PNG' : (_markName ?? 'Image logo'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _note,
                      ),
                    ),
                    if (_markUploading)
                      const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.ink))
                    else ...[
                      if (_markKey != null)
                        TextButton(
                          onPressed: () => setState(() {
                            _markKey = null;
                            _markName = null;
                            _markLocalPath = null;
                          }),
                          child: const Text('Remove', style: TextStyle(fontFamily: kSans, fontWeight: FontWeight.w700, color: AppColors.inkMuted)),
                        ),
                      TextButton(
                        onPressed: _pickMark,
                        child: Text(_markKey == null ? 'Choose' : 'Replace',
                            style: const TextStyle(fontFamily: kSans, fontWeight: FontWeight.w700, color: AppColors.ink, decoration: TextDecoration.underline)),
                      ),
                    ],
                  ]),
                ]),
              ),
            ),
            const SizedBox(height: 10),
            _step(
              n: 5,
              done: _overlayCount > 0,
              title: 'Lay it out',
              enabled: _baseLocalPath != null,
              action: _overlayCount > 0 ? 'Edit' : 'Open',
              onTap: _designLayers,
              body: Text(
                _baseLocalPath == null
                    ? 'Add the video first.'
                    : _overlayCount > 0
                        ? '$_overlayCount layer${_overlayCount == 1 ? '' : 's'} placed. Customers open the clip with them and restyle them.'
                        : 'Place and style the title, logo and captions on the footage.',
                style: _note,
              ),
            ),
            const SizedBox(height: 10),
            _step(
              n: 6,
              done: _title.text.trim().isNotEmpty,
              title: 'Details',
              body: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextField(
                    controller: _title,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => setState(() => _nameTyped = true),
                    // the name in the app's lists, not the words on the video
                    decoration: const InputDecoration(labelText: 'Clip name'),
                  ),
                  const SizedBox(height: 10),
                  TextField(controller: _movie, decoration: const InputDecoration(labelText: 'Movie or show')),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: TextField(controller: _genre, decoration: const InputDecoration(labelText: 'Genre'))),
                    const SizedBox(width: 10),
                    Expanded(child: TextField(controller: _language, decoration: const InputDecoration(labelText: 'Language'))),
                  ]),
                  const SizedBox(height: 10),
                  TextField(controller: _tags, decoration: const InputDecoration(labelText: 'Tags, separated by commas')),
                  const SizedBox(height: 16),
                  const Text('Who can edit it', style: TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.ink)),
                  const SizedBox(height: 8),
                  Row(children: [
                    _choice('Everyone', _access == 'free', () => setState(() => _access = 'free')),
                    const SizedBox(width: 8),
                    _choice('Pro members', _access == 'pro', () => setState(() => _access = 'pro')),
                  ]),
                  const SizedBox(height: 16),
                  const Text('What customers can change', style: TextStyle(fontFamily: kSans, fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.ink)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final l in _allLayers)
                        _choice(_layerNames[l] ?? l, _layers.contains(l),
                            () => setState(() => _layers.contains(l) ? _layers.remove(l) : _layers.add(l))),
                    ],
                  ),
                ]),
              ),
            ),
          ],
        ),
        bottomNavigationBar: Container(
          decoration: const BoxDecoration(color: AppColors.surface, border: Border(top: BorderSide(color: AppColors.line))),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                PrimaryButton(label: 'Submit clip', loading: _busy, onPressed: _busy || _uploading || _markUploading ? null : _submit),
                const SizedBox(height: 8),
                const Text('It goes live once it is checked', style: TextStyle(fontFamily: kSans, fontSize: 13, color: AppColors.inkMuted)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
