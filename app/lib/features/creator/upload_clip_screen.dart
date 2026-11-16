import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../services/creator_service.dart';
import '../../widgets/primary_button.dart';
import '../editor/editor_screen.dart';

// What a customer can change about this clip. 'logo' and 'username' were two
// labels for the page's one name, matching two editor tools that are now one,
// so they are one here too. Clips uploaded under the old labels keep them;
// they are free text that only an admin reads.
const _allLayers = ['subtitle', 'handle', 'cta', 'ending', 'aspect'];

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
  final Set<String> _layers = {'subtitle', 'logo'};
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
      final dur = await _durationOf(res.files.single.path!);
      setState(() {
        _baseKey = key;
        _baseLocalPath = res.files.single.path;
        _baseDuration = dur;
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
  Future<double> _durationOf(String path) async {
    try {
      final info = await FFprobeKit.getMediaInformation(path);
      final d = info.getMediaInformation()?.getDuration();
      return d == null ? 0 : (double.tryParse(d) ?? 0);
    } catch (_) {
      return 0;
    }
  }

  /// Keep imported captions inside the footage, and say how many went.
  void _fitCaptionsToClip() {
    final d = _baseDuration;
    final subs = (_overlays?['subs'] as List?) ?? const [];
    if (d <= 0 || subs.isEmpty) return;
    final kept = <dynamic>[];
    for (final raw in subs) {
      if (raw is! Map) continue;
      final s = (raw['s'] as num?)?.toDouble() ?? 0;
      final e = (raw['e'] as num?)?.toDouble() ?? 0;
      if (s >= d) continue;
      kept.add({...raw, 'e': e > d ? d : e});
    }
    final dropped = subs.length - kept.length;
    if (dropped <= 0 && kept.length == subs.length) return;
    setState(() {
      _overlays = {...?_overlays, 'subs': kept};
      _srtCount = kept.length;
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
        _overlays = {...?_overlays, 'subs': [...existing, ...caps]};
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

  /// The creator's own mark, drawn on every customer's copy of this clip.
  Future<void> _pickMark() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'webp'],
    );
    final file = res?.files.single;
    if (file?.path == null) return;
    setState(() => _markUploading = true);
    try {
      final key = await context.read<CreatorService>().uploadMark(file!.path!, file.name);
      setState(() {
        _markKey = key;
        _markName = file.name;
        _markLocalPath = file.path;
      });
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Mark added')));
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

  /// Opens the editor in AUTHOR mode on the file just picked. What comes back
  /// is the clip's shipped layer set — captions positioned and styled on the
  /// real footage, which every customer then edits rather than starting blank.
  Future<void> _designLayers() async {
    final path = _baseLocalPath;
    if (path == null) return;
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
      final markKept = result.remove(EditorScreen.authorMarkPathKey) != null;
      setState(() {
        _overlays = result;
        // A mark deleted while laying out must not go out on every
        // customer's copy anyway.
        if (!markKept) {
          _markKey = null;
          _markName = null;
          _markLocalPath = null;
        }
      });
      final n = (result['subs'] as List?)?.length ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$n layer${n == 1 ? '' : 's'} attached to this clip')));
    }
  }

  int get _overlayCount => (_overlays?['subs'] as List?)?.length ?? 0;

  /// The authored layers as the server stores them: the mark as a KEY, never a
  /// URL — the server signs a fresh one for each customer who opens the clip.
  Map<String, dynamic>? get _overlaysPayload {
    if (_overlays == null && _markKey == null) return null;
    return {...?_overlays, if (_markKey != null) 'logoKey': _markKey};
  }

  @override
  void dispose() {
    for (final c in [_title, _movie, _genre, _language, _category, _tags]) {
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
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Add a title')));
      return;
    }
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
  bool get _hasWork => _baseKey != null || _markKey != null || _overlays != null;

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard this upload?', style: TextStyle(fontWeight: FontWeight.w700)),
        content: const Text('The clip, subtitles, mark and layers added here will be lost.'),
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
    'subtitle': 'Subtitles',
    'handle': 'Handle',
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
              done: _markKey != null,
              title: 'Your mark',
              optional: true,
              action: _markKey == null ? 'Choose' : 'Replace',
              busy: _markUploading,
              onTap: _markUploading ? null : _pickMark,
              body: _markKey == null
                  ? const Text('A PNG that goes on every copy customers make.', style: _note)
                  : Row(children: [
                      if (_markLocalPath != null)
                        Container(
                          width: 36,
                          height: 36,
                          margin: const EdgeInsets.only(right: 10),
                          decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(8)),
                          clipBehavior: Clip.antiAlias,
                          child: Image.file(File(_markLocalPath!), fit: BoxFit.contain, errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                        ),
                      Expanded(child: Text('${_markName ?? 'Your mark'}, on every copy', maxLines: 2, overflow: TextOverflow.ellipsis, style: _note)),
                    ]),
            ),
            const SizedBox(height: 10),
            _step(
              n: 4,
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
                        : 'Place the captions, your mark, a handle and a call to action on the footage.',
                style: _note,
              ),
            ),
            const SizedBox(height: 10),
            _step(
              n: 5,
              done: _title.text.trim().isNotEmpty,
              title: 'Details',
              body: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  TextField(
                    controller: _title,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'Title'),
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
