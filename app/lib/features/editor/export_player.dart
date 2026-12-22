import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// Plays a finished export full screen, so the customer can watch what they
/// made before sharing it (client, 2026-12-22: the done sheet had no Play).
class ExportPlayer extends StatefulWidget {
  const ExportPlayer({super.key, required this.path});
  final String path;

  static Future<void> open(BuildContext context, String path) => Navigator.of(context).push(
        MaterialPageRoute(fullscreenDialog: true, builder: (_) => ExportPlayer(path: path)),
      );

  @override
  State<ExportPlayer> createState() => _ExportPlayerState();
}

class _ExportPlayerState extends State<ExportPlayer> {
  VideoPlayerController? _c;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final f = File(widget.path);
    if (!f.existsSync()) {
      setState(() => _error = 'This video is no longer on the phone.');
      return;
    }
    final c = VideoPlayerController.file(f);
    try {
      await c.initialize();
    } catch (_) {
      await c.dispose();
      if (mounted) setState(() => _error = 'This video could not be played.');
      return;
    }
    if (!mounted) {
      await c.dispose();
      return;
    }
    c.addListener(() { if (mounted) setState(() {}); });
    setState(() => _c = c);
    await c.play();
  }

  void _toggle() {
    final c = _c;
    if (c == null) return;
    final v = c.value;
    if (v.isPlaying) {
      c.pause();
    } else {
      // at the end, play again from the start
      if (v.position >= v.duration - const Duration(milliseconds: 200)) c.seekTo(Duration.zero);
      c.play();
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  String _clock(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final v = c?.value;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggle,
              child: Center(
                child: _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 15)),
                      )
                    : (c == null || !v!.isInitialized)
                        ? const CircularProgressIndicator(color: Colors.white)
                        : AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(c)),
              ),
            ),
          ),
          if (c != null && v != null && v.isInitialized && !v.isPlaying)
            const IgnorePointer(
              child: Center(child: Icon(Icons.play_circle_fill_rounded, size: 76, color: Colors.white70)),
            ),
          Positioned(
            top: 4,
            left: 4,
            child: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close_rounded, color: Colors.white, size: 28),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
          if (c != null && v != null && v.isInitialized)
            Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              child: Row(children: [
                Text(_clock(v.position), style: const TextStyle(color: Colors.white, fontSize: 12)),
                const SizedBox(width: 10),
                Expanded(
                  child: VideoProgressIndicator(
                    c,
                    allowScrubbing: true,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    colors: const VideoProgressColors(playedColor: Colors.white, bufferedColor: Colors.white24, backgroundColor: Colors.white12),
                  ),
                ),
                const SizedBox(width: 10),
                Text(_clock(v.duration), style: const TextStyle(color: Colors.white, fontSize: 12)),
              ]),
            ),
        ]),
      ),
    );
  }
}
