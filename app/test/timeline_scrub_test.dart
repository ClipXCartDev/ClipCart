import 'package:clipcart/features/editor/filmstrip.dart';
import 'package:clipcart/features/editor/timeline_geometry.dart';
import 'package:clipcart/features/editor/timeline_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// The timeline works the way the client showed from another editor
// (2026-12-14): the playhead stays in the middle and the time moves under it.
void main() {
  late ValueNotifier<double> pos;
  late ValueNotifier<bool> playing;
  late List<double> seeks;
  late int scrubStarts;

  Future<void> pump(WidgetTester t) async {
    pos = ValueNotifier(0);
    playing = ValueNotifier(false);
    seeks = [];
    scrubStarts = 0;
    await t.binding.setSurfaceSize(const Size(400, 800));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: TimelinePanel(
            duration: 60,
            position: pos,
            playing: playing,
            groups: const [],
            filmstrip: Filmstrip.empty,
            onSeek: (s) {
              seeks.add(s);
              pos.value = s;
            },
            onScrubStart: () => scrubStarts++,
            onToggleGroup: (_) {},
            onSelect: (_) {},
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
  }

  ScrollPosition scroll(WidgetTester t) =>
      t.state<ScrollableState>(find.byType(Scrollable)).position;

  testWidgets('a paused seek brings that moment under the playhead', (t) async {
    await pump(t);
    expect(scroll(t).pixels, 0);
    pos.value = 10;
    await t.pump();
    // with half the view as lead-in, the offset is the time's own x
    expect(scroll(t).pixels, closeTo(TimelineScale(0.6).xOf(10), 1));
  });

  testWidgets('swiping the timeline scrubs the video and stops playback', (t) async {
    await pump(t);
    final g = await t.startGesture(t.getCenter(find.byType(Scrollable)));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(-30, 0));
      await t.pump();
    }
    await g.up();
    await t.pumpAndSettle();
    expect(scrubStarts, 1);
    expect(seeks, isNotEmpty);
    // what is under the playhead is what was sought
    expect(TimelineScale(0.6).xOf(seeks.last), closeTo(scroll(t).pixels, 1));
    expect(seeks.last, greaterThan(5));
  });

  testWidgets('while playing the timeline runs under the playhead', (t) async {
    await pump(t);
    playing.value = true;
    pos.value = 4;
    await t.pump(const Duration(milliseconds: 16));
    await t.pump(const Duration(milliseconds: 50));
    final px = scroll(t).pixels;
    expect(px, greaterThan(TimelineScale(0.6).xOf(4) - 1));
    // carried on between position reports, but never far past the last one
    expect(px, lessThan(TimelineScale(0.6).xOf(4.2)));
    playing.value = false;
    await t.pump();
    expect(scroll(t).pixels, closeTo(TimelineScale(0.6).xOf(4), 1));
  });

  testWidgets('two fingers zoom the timeline', (t) async {
    await pump(t);
    final c = t.getCenter(find.byType(Scrollable));
    final a = await t.startGesture(c - const Offset(40, 0), pointer: 1);
    final b = await t.startGesture(c + const Offset(40, 0), pointer: 2);
    await t.pump();
    for (var i = 0; i < 4; i++) {
      await a.moveBy(const Offset(-20, 0));
      await b.moveBy(const Offset(20, 0));
      await t.pump();
    }
    await a.up();
    await b.up();
    await t.pumpAndSettle();
    // fingers 80 apart spread to 240: three times the zoom, so the minute
    // of clip is three times as wide
    final w = t.getSize(find.descendant(of: find.byType(Scrollable), matching: find.byType(SizedBox)).first).width;
    expect(w - 400, closeTo(TimelineScale(1.8).contentWidth(60), 2));
    expect(seeks, isEmpty, reason: 'a pinch is not a scrub');
  });

  testWidgets('the lane icons move with the layers', (t) async {
    await pump(t);
    final icon = find.byIcon(Icons.movie_outlined);
    final x0 = t.getCenter(icon).dx;
    expect(x0, lessThan(200), reason: 'just before the start of the clip');
    expect(x0, greaterThan(150));
    pos.value = 2;
    await t.pump();
    expect(x0 - t.getCenter(icon).dx, closeTo(TimelineScale(0.6).xOf(2), 1));
  });
}
