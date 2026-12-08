import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bcn_restaurant_mobile/features/cashier/presentation/report_date_range_filter.dart';

void main() {
  test('default report date range is today', () {
    final range = ReportDateRangeFilter.today();
    expect(range.start, DateUtils.dateOnly(DateTime.now()));
    expect(range.end, range.start);
  });

  testWidgets('date fields and Today reset are visible on mobile', (tester) async {
    DateTimeRange? selected;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 340,
      child: ReportDateRangeFilter(
        range: DateTimeRange(start: DateTime(2026, 12, 1), end: DateTime(2026, 12, 7)),
        onChanged: (range) => selected = range,
        onRefresh: () {},
      ),
    ))));
    expect(find.text('From Date'), findsOneWidget);
    expect(find.text('To Date'), findsOneWidget);
    await tester.tap(find.text('Today'));
    expect(selected?.start, ReportDateRangeFilter.today().start);
    expect(selected?.end, selected?.start);
  });
}
