import 'dart:io';

import 'package:clipcart/core/theme.dart';
import 'package:clipcart/models/editor_state.dart';
import 'package:clipcart/services/text_render.dart';
import 'package:clipcart/widgets/layer_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// The text in the file is the text on screen: the same face, size and box.
void main() {
  testWidgets('a layer exports at the size the editor shows it', (t) async {
    final dir = Directory.systemTemp.createTempSync('txt');
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    await t.runAsync(() async {
      final f = FontLoader(kSans)
        ..addFont(Future.value(ByteData.sublistView(File('assets/fonts/Figtree-Variable.ttf').readAsBytesSync())));
      await f.load();
    });
    await t.binding.setSurfaceSize(const Size(1080, 1920));
    for (final size in [3.0, 17.0, 66.0]) {
      final s = SubtitleSegment(
          text: 'Can you believe my wife actually made up a holiday', start: 0, end: 5, fontSize: size);
      await t.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Other'),
        home: Scaffold(body: Center(child: LayerTextBox(seg: s, scale: 1, frameWidth: 1080))),
      ));
      final shown = t.getSize(find.byType(LayerTextBox));
      final r = await t.runAsync(() => TextRenderService.renderToPng(s, 0, frameWidth: 1080));
      expect(r!.boxW, closeTo(shown.width, 2), reason: 'size $size');
      expect(r.boxH, closeTo(shown.height, 2), reason: 'size $size');
      expect(layerBoxSize(s, scale: 1, frameWidth: 1080).width, closeTo(shown.width, 2));
    }
  });
}
