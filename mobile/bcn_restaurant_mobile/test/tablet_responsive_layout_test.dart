import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bcn_restaurant_mobile/core/layout/adaptive_orientation.dart';

void main() {
  Future<(bool, bool)> layout(WidgetTester tester, Size size,
      TargetPlatform platform) async {
    late (bool, bool) result;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: platform),
      themeAnimationDuration: Duration.zero,
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: Builder(builder: (context) {
          result = (usesWideRestaurantLayout(context),
              usesCompactTabletLayout(context));
          return const SizedBox();
        }),
      ),
    ));
    return result;
  }

  testWidgets('phone and portrait tablet retain mobile layout', (tester) async {
    expect(await layout(tester, const Size(390, 844), TargetPlatform.android),
        (false, false));
    expect(await layout(tester, const Size(800, 1280), TargetPlatform.android),
        (false, false));
  });
  testWidgets('7 and 10 inch landscape use compact desktop layout', (tester) async {
    expect(await layout(tester, const Size(800, 600), TargetPlatform.android),
        (true, true));
    expect(await layout(tester, const Size(1024, 600), TargetPlatform.android),
        (true, true));
  });
  testWidgets('large tablet and Windows use full desktop layout', (tester) async {
    expect(await layout(tester, const Size(1280, 800), TargetPlatform.android),
        (true, false));
    expect(await layout(tester, const Size(1366, 768), TargetPlatform.windows),
        (true, false));
    expect(await layout(tester, const Size(899, 768), TargetPlatform.windows),
        (false, false));
  });
}
