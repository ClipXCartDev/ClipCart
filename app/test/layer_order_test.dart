import 'package:clipcart/models/editor_state.dart';
import 'package:flutter_test/flutter_test.dart';

/// The client (2026-12-22): a second blur box hid the subtitles. Blur boxes
/// and pictures must paint under every text layer, whatever their z says.
void main() {
  StickerOverlay blur(double z) => StickerOverlay(path: '', blur: 0.6, z: z);
  StickerOverlay picture(double z) => StickerOverlay(path: '/x.png', z: z);
  StickerOverlay emoji(double z) => StickerOverlay(path: '/e.png', emoji: '😂', z: z);

  test('which stickers go under the text', () {
    expect(blur(0).underText, isTrue);
    expect(picture(0).underText, isTrue);
    expect(emoji(0).underText, isFalse);
  });

  // (name, under text, z)
  List<String> order(List<(String, bool, double)> items) {
    final l = [...items];
    sortLayers(l, (e) => e.$2, (e) => e.$3);
    return [for (final e in l) e.$1];
  }

  test('a blur above the text in z still paints under it', () {
    expect(
      order([('sub', false, 1), ('blur copy', true, 5), ('blur', true, 0), ('logo', false, 2)]),
      ['blur', 'blur copy', 'sub', 'logo'],
    );
  });

  test('an emoji stays over the text', () {
    expect(order([('emoji', false, 0), ('sub', false, 3), ('pic', true, 9)]), ['pic', 'emoji', 'sub']);
  });

  test('equal z keeps the list order', () {
    expect(order([('b1', true, 0), ('b2', true, 0), ('b3', true, 0)]), ['b1', 'b2', 'b3']);
    expect(order([('s1', false, 2), ('s2', false, 2)]), ['s1', 's2']);
  });

  test('empty and single lists', () {
    expect(order([]), isEmpty);
    expect(order([('only', true, 4)]), ['only']);
  });

  test('a blur box keeps its timing and z through copy and JSON', () {
    final b = StickerOverlay(path: '', blur: 1.0, boxH: 0.3, start: 2, end: 9, z: -1.5);
    final c = b.copy();
    expect([c.blur, c.boxH, c.start, c.end, c.z], [1.0, 0.3, 2.0, 9.0, -1.5]);
    final j = StickerOverlay.fromJson(b.toJson());
    expect([j.blur, j.boxH, j.start, j.end, j.underText], [1.0, 0.3, 2.0, 9.0, true]);
  });
}
