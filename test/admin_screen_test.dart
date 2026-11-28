import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:salahulddin_azkar/screens/admin_screen.dart';
import 'package:salahulddin_azkar/services/section_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

SectionSetting _s(String key, String title, int order, {String? parent}) =>
    SectionSetting(
      key: key,
      title: title,
      enabled: true,
      sortOrder: order,
      parentKey: parent,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SectionConfig.debugOffline = true;
    // Cards deliberately share low sort numbers with the sections, as in the
    // real table, which is what used to jumble the flat list.
    SectionConfig.settings.value = {
      for (final s in [
        _s('quran', 'القرآن الكريم', 1),
        _s('adhkar', 'الأذكار', 2),
        _s('stories', 'القصص', 3),
        _s('q_mushaf', 'المصحف', 1, parent: 'quran'),
        _s('q_trans', 'الترجمات', 2, parent: 'quran'),
        _s('a_sahih', 'صحيح الأذكار', 1, parent: 'adhkar'),
      ])
        s.key: s,
    };
  });

  tearDown(() => SectionConfig.debugOffline = false);

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: AdminScreen()));
    // The loading spinner never settles; wait for the list instead.
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    }
  }

  testWidgets('sections come in the home screen order, cards under theirs', (
    tester,
  ) async {
    await pump(tester);
    final titles = [
      for (final t in ['القرآن الكريم', 'الأذكار', 'القصص'])
        tester.getTopLeft(find.text(t)).dy,
    ];
    expect(titles, orderedEquals([...titles]..sort()));
    expect(find.text('الترجمات'), findsNothing, reason: 'cards start folded');
    await tester.tap(find.text('القرآن الكريم'));
    await tester.pumpAndSettle();
    expect(find.text('المصحف'), findsOneWidget);
    expect(find.text('الترجمات'), findsOneWidget);
    expect(find.text('صحيح الأذكار'), findsNothing);
  });

  testWidgets('hiding a card marks it and can be undone with show-all', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('القرآن الكريم'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).at(1));
    await tester.pumpAndSettle();
    expect(find.text('مخفي'), findsOneWidget);
    expect(find.text('إظهار الكل'), findsOneWidget);
    await tester.tap(find.text('إظهار الكل'));
    await tester.pumpAndSettle();
    expect(find.text('مخفي'), findsNothing);
  });

  testWidgets('a card drags inside its own section', (tester) async {
    await pump(tester);
    await tester.tap(find.text('القرآن الكريم'));
    await tester.pumpAndSettle();
    final y0 = tester.getTopLeft(find.text('المصحف')).dy;
    await tester.drag(
      find.byIcon(Icons.drag_indicator).first,
      const Offset(0, 120),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('المصحف')).dy, greaterThan(y0));
    expect(find.text('حفظ'), findsWidgets);
  });
}
