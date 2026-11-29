import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/ai_content/home_ai_recommendation_section.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'homepage AI remains safely unready before bootstrap initializes configuration',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('home-ai-early-');
      final state = AppState(
        paths: AppPaths.resolve(
          overrides: {
            'config': dir.path,
            'data': dir.path,
            'cache': dir.path,
            'state': dir.path,
          },
        ),
        warmAutoRoutes: false,
        externalPlayerDetector: () => [],
      );
      addTearDown(() {
        state.dispose();
        dir.deleteSync(recursive: true);
      });
      expect(state.aiReady, isFalse);
      await tester.pumpWidget(
        MaterialApp(home: HomeAiRecommendationSection(state: state)),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('recommendation-section-ai')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
