import 'package:clipcart/features/editor/handle_stack.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> hits;

  Future<void> pump(WidgetTester t, Size layer, Offset centre) async {
    hits = [];
    Widget b(String n) => GestureDetector(
        behavior: HitTestBehavior.opaque, onTap: () => hits.add(n), child: SizedBox(key: Key(n), width: 40, height: 40));
    await t.pumpWidget(MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 300,
          child: Stack(children: [
            Positioned(
              left: centre.dx - layer.width / 2,
              top: centre.dy - layer.height / 2,
              child: HandleStack(frame: const Size(300, 300), centre: centre, children: [
                GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => hits.add('layer'),
                    child: SizedBox(width: layer.width, height: layer.height)),
                Positioned(left: 0, top: 0, child: b('close')),
                Positioned(right: 0, top: 0, child: b('edit')),
                Positioned(left: 0, bottom: 0, child: b('copy')),
                Positioned(right: 0, bottom: 0, child: b('resize')),
              ]),
            ),
          ]),
        ),
      ),
    ));
  }

  const names = ['close', 'edit', 'copy', 'resize'];

  for (final (what, size, at) in [
    ('a tiny layer', const Size(2, 1), const Offset(150, 150)),
    ('a tiny layer in the corner', const Size(2, 1), const Offset(2, 2)),
    ('a tiny layer in the far corner', const Size(2, 1), const Offset(298, 298)),
    ('a short wide layer', const Size(280, 12), const Offset(150, 294)),
    ('a big layer', const Size(200, 120), const Offset(150, 150)),
  ]) {
    testWidgets('$what has four separate buttons, all of them pressable', (t) async {
      await pump(t, size, at);
      final r = [for (final n in names) t.getRect(find.byKey(Key(n)))];
      for (var i = 0; i < 4; i++) {
        for (var j = i + 1; j < 4; j++) {
          expect(r[i].deflate(0.01).overlaps(r[j]), isFalse, reason: '${names[i]} over ${names[j]}');
        }
        expect(const Rect.fromLTWH(0, 0, 300, 300).inflate(8.01).contains(r[i].topLeft), isTrue);
        await t.tapAt(r[i].center);
      }
      expect(hits, names);
    });
  }

  testWidgets('the middle of the buttons takes hold of a tiny layer', (t) async {
    await pump(t, const Size(2, 1), const Offset(150, 150));
    await t.tapAt(const Offset(156, 155));
    expect(hits, ['layer']);
  });
}
