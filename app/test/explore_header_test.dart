import 'package:clipcart/features/search/search_screen.dart';
import 'package:clipcart/models/clip.dart';
import 'package:clipcart/services/billing_service.dart';
import 'package:clipcart/services/catalog_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Catalog extends Fake implements CatalogService {
  @override
  Future<List<Map<String, dynamic>>> categories({bool force = false}) async => [
        {'name': 'Comedy', 'slug': 'comedy'},
      ];

  @override
  Future<Map<String, List<String>>> facets({bool force = false}) async => const {};

  @override
  Future<List<Clip>> listClips({
    String? q, String? category, String sort = 'trending', String? access,
    bool? featured, String? genre, String? language, String? movie,
    int? maxDuration, int limit = 20, int offset = 0, bool force = false,
  }) async => [
        for (var i = offset; i < offset + limit; i++)
          Clip(id: '$i', title: 'Clip $i', slug: 'clip-$i', language: 'en', access: 'free', durationSec: 10, downloads: 0, layers: const []),
      ];
}

class _Billing extends Fake implements BillingService {
  @override
  Future<Map<String, dynamic>?> subscription({bool force = false}) async => null;
}

void main() {
  testWidgets('the search field and chips stay put while the clips scroll', (tester) async {
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<CatalogService>(create: (_) => _Catalog()),
        Provider<BillingService>(create: (_) => _Billing()),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchScreen())),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));

    final field = tester.getRect(find.byType(TextField));
    final chip = tester.getRect(find.text('Trending'));
    final grid = find.byWidgetPredicate((w) => w is ScrollView && w.scrollDirection == Axis.vertical).first;
    final position = tester.state<ScrollableState>(
        find.descendant(of: grid, matching: find.byType(Scrollable)).first).position;

    final g = await tester.startGesture(tester.getCenter(grid));
    for (var i = 0; i < 12; i++) {
      await g.moveBy(Offset(0, i < 8 ? -60 : 30));
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getRect(find.byType(TextField)), field);
      expect(tester.getRect(find.text('Trending')), chip);
    }
    expect(position.pixels, greaterThan(100));
    await g.up();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(find.byType(TextField)), field);
    }
  });
}
