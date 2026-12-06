import 'seek_observation.dart';

void check(bool condition, String name) {
  if (!condition) throw StateError(name);
}

void main() {
  SeekObservation make() =>
      SeekObservation(preMs: 10000, targetMs: 40000, startUs: 1000);
  final natural = make();
  for (var p = 10000; p <= 18000; p += 100) {
    natural.observe(p, 1000 + (p - 10000) * 1000);
  }
  check(!natural.recovered, 'natural progression');
  final duplicate = make()
    ..observe(40100, 2000)
    ..observe(40100, 3000);
  check(!duplicate.recovered, 'repeated positions');
  final jump = make()
    ..observe(40100, 2000)
    ..observe(40200, 3000);
  check(
    jump.recovered && jump.firstUs == 2000 && jump.nextUs == 3000,
    'jump and advance',
  );
  final timed = make()
    ..observe(40100, 8001001)
    ..observe(40200, 8001002);
  check(!timed.recovered && timed.firstUs == null, 'timeout');
}
