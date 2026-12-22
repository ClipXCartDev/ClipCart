import 'package:clipcart/features/editor/export_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a deleted export says so instead of spinning', (t) async {
    await t.pumpWidget(const MaterialApp(home: ExportPlayer(path: '/no/such/clip.mp4')));
    await t.pump();
    expect(find.text('This video is no longer on the phone.'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await t.tap(find.byTooltip('Close'));
    await t.pumpAndSettle();
  });
}
