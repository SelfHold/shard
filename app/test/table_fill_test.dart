import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shard/core/theme/app_theme.dart';
import 'package:shard/presentation/common/table.dart';

void main() {
  Future<ScrollController> pump(WidgetTester t, int n) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 500);
    addTearDown(t.view.reset);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: HmTable<int>(
                  items: [for (var i = 0; i < n; i++) i],
                  columns: [HmColumn<int>(label: 'Name', cell: (i) => Text('row $i'))],
                  fill: true,
                  scrollController: scroll,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return scroll;
  }

  testWidgets('fill: only the rows scroll, headers and pages stay in view', (t) async {
    final scroll = await pump(t, 120);
    expect(t.takeException(), isNull);
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pump();
    expect(find.text('NAME'), findsOneWidget);
    expect(find.text('1–50 of 120'), findsOneWidget);
    expect(t.getRect(find.text('1–50 of 120')).bottom, lessThanOrEqualTo(500));

    // Another page starts at its top.
    await t.tap(find.text('2'));
    await t.pump();
    expect(scroll.offset, 0);
  });

  testWidgets('fill with few rows: no taller than its content', (t) async {
    await pump(t, 2);
    expect(t.takeException(), isNull);
    expect(t.getRect(find.text('row 1')).bottom, lessThan(250));
  });
}
