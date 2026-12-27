import 'dart:convert';
import 'dart:io';

import 'package:webhtv_pc/services/companion/playback.dart';
import 'package:webhtv_pc/services/companion/work_guard.dart';

CompanionPlayback work(
  String title, {
  int? id,
  int? year,
  bool tv = true,
  int season = 1,
  int episode = 1,
}) => CompanionPlayback(
  title: title,
  tmdbId: id,
  year: year,
  isTv: tv,
  season: season,
  episode: episode,
  episodeIndex: episode - 1,
  episodeLabel: '第 $episode 集',
  positionMs: 0,
  durationMs: 60000,
  isPlaying: true,
);

void main() {
  var checks = 0;
  void expect(bool ok, String label) {
    if (!ok) throw StateError(label);
    checks++;
  }

  final dir = Directory.systemTemp.createTempSync('work-guard-local-');
  final guard = WorkGuard(dir);
  final plain = work('雾岛');
  expect(!guard.read(plain), 'off by default');
  for (final title in [
    '', '当前影片', '未知名称', '未知', '未命名', ' Unknown ',
    'token=synthetic', 'folder/example.mkv',
  ]) {
    final p = work(title, id: 0, year: 2025);
    expect(!guard.save(p, true), 'no key for a placeholder title');
    expect(!guard.read(p), 'placeholder must not inherit a preference');
  }
  expect(dir.listSync().isEmpty, 'read and unknown titles leave no files');
  expect(guard.save(plain, true), 'yearless title is usable');
  expect(WorkGuard(dir).read(plain), 'yearless title survives reopening');

  final series = work('雾岛', id: 81, year: 2022);
  final later = work('另一译名', id: 81, season: 3, episode: 7);
  expect(!guard.read(series), 'ID does not inherit a title-only setting');
  expect(guard.save(series, true), 'enable series');
  final reopened = WorkGuard(dir);
  expect(reopened.read(later), 'same series across seasons and episodes');
  expect(reopened.read(work('', id: 81)), 'valid ID beats placeholder');
  expect(!reopened.read(work('雾岛', id: 81, tv: false)), 'movie isolation');
  expect(!reopened.read(work('雾岛', id: 82)), 'different series');

  final named = work('  North   SEA ', id: -5, year: 2020);
  expect(reopened.save(named, true), 'negative ID uses title fallback');
  expect(
    guard.read(work('north sea', id: 0, year: 2020, episode: 8)),
    'case, whitespace and invalid IDs normalize consistently',
  );
  expect(!guard.read(work('north sea', year: 2019)), 'different year');
  expect(!guard.read(work('south sea', year: 2020)), 'different title');
  expect(
    !guard.read(work('north sea', year: 2020, tv: false)),
    'title fallback also distinguishes movies',
  );
  expect(guard.save(later, false), 'disable through another episode');
  expect(!WorkGuard(dir).read(series), 'disabled flag survives reopening');
  expect(WorkGuard(dir).read(named), 'save preserves other preferences');

  final file = dir.listSync().single as File;
  final raw = file.readAsStringSync();
  final map = jsonDecode(raw) as Map<String, dynamic>;
  final hash = RegExp(r'^[0-9a-f]{64}$');
  expect(map.length == 3, 'one entry per work, no leftover temp file');
  expect(map.keys.every(hash.hasMatch), 'only opaque hashes as keys');
  expect(map.values.every((v) => v is bool), 'only boolean values');

  final blocked = WorkGuard(Directory(file.path));
  expect(!blocked.read(plain), 'invalid directory reads off');
  expect(!blocked.save(plain, false), 'invalid directory fails to save');
  expect(file.readAsStringSync() == raw, 'failed save did not clobber data');

  file.writeAsStringSync(jsonEncode({for (final k in map.keys) k: 'true'}));
  expect(!WorkGuard(dir).read(plain), 'string true is not a boolean');
  file.writeAsStringSync('{bad');
  expect(!WorkGuard(dir).read(named), 'malformed JSON reads off');
  file.writeAsBytesSync([0xff]);
  expect(!guard.read(plain), 'malformed UTF-8 reads off');
  expect(guard.save(plain, true), 'new save recovers corrupt data');
  expect(WorkGuard(dir).read(plain), 'repaired file persists');
  stdout.writeln('WorkGuard: $checks checks passed');
}
