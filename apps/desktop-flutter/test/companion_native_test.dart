import 'package:flutter_test/flutter_test.dart';

import 'companion_v1_checks.dart' as v1;

void main() {
  for (final scenario in v1.scenarios.entries) {
    test(scenario.key, scenario.value);
  }
}
