import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> settleViewingReport(WidgetTester tester) async {
  final loading = find.byKey(
    const ValueKey('viewing-report-loading'),
    skipOffstage: false,
  );
  await tester.pump();
  for (
    var attempt = 0;
    attempt < 1000 &&
        (loading.evaluate().isNotEmpty || tester.binding.hasScheduledFrame);
    attempt++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(
    loading,
    findsNothing,
    reason: 'The real report isolate did not finish',
  );
  await tester.pumpAndSettle();
}
