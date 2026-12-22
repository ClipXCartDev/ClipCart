import 'package:clipcart/features/editor/full_seek_bar.dart';
import 'package:clipcart/models/editor_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(ValueNotifier<double> pos, List<double> seeks, {VoidCallback? start, VoidCallback? end}) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: 400,
            child: FullSeekBar(
              position: pos,
              start: 10,
              end: 30,
              onSeek: (t) {
                seeks.add(t);
                pos.value = t;
              },
              onScrubStart: start,
              onScrubEnd: end,
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('a tap on the bar jumps there', (tester) async {
    final pos = ValueNotifier<double>(10);
    final seeks = <double>[];
    var started = 0, ended = 0;
    await tester.pumpWidget(_host(pos, seeks, start: () => started++, end: () => ended++));
    final bar = tester.getRect(find.byType(FullSeekBar));
    // the middle of the track is the middle of the window
    await tester.tapAt(bar.center);
    await tester.pump();
    expect(seeks.last, closeTo(20, 0.2));
    expect(started, 1);
    expect(ended, 1);
  });

  testWidgets('a drag scrubs, and slides slower with the finger raised', (tester) async {
    final pos = ValueNotifier<double>(10);
    final seeks = <double>[];
    await tester.pumpWidget(_host(pos, seeks));
    final bar = tester.getRect(find.byType(FullSeekBar));
    final g = await tester.startGesture(Offset(bar.left + 14, bar.center.dy));
    await g.moveBy(const Offset(40, 0));
    await g.moveBy(const Offset(40, 0));
    await tester.pump();
    final onBar = seeks.last - 10;
    expect(onBar, greaterThan(3));
    // the bubble with the time is up while held
    expect(find.textContaining(':'), findsWidgets);
    // up off the bar: the same 80 px moves a quarter as far
    await g.moveBy(const Offset(0, -120));
    final before = seeks.last;
    await g.moveBy(const Offset(40, -120));
    await g.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(seeks.last - before, closeTo(onBar / 4, 0.6));
    expect(find.textContaining('fine'), findsOneWidget);
    await g.up();
    await tester.pump();
    expect(seeks.every((t) => t >= 10 && t <= 30), isTrue);
  });

  test('a blur box keeps its shape and strength through save and load', () {
    final b = StickerOverlay(path: '', blur: 0.6, boxH: 0.25, baseWidthFrac: 0.45, scale: 1.2, dx: 0.3, dy: 0.7);
    final back = StickerOverlay.fromJson(b.toJson());
    expect(back.isBlur, isTrue);
    expect(back.blur, 0.6);
    expect(back.boxH, 0.25);
    expect(back.boxW, closeTo(0.54, 1e-9));
    expect(back.copy().isBlur, isTrue);
    // a picture stays a picture
    final pic = StickerOverlay.fromJson(StickerOverlay(path: 'a.png').toJson());
    expect(pic.isBlur, isFalse);
  });
}
