enum PlayerCore {
  mpv('mpv', 'MPV'),
  mdk('mdk', 'MDK');

  const PlayerCore(this.id, this.label);

  final String id;
  final String label;

  static PlayerCore fromId(Object? value) {
    if (value is! String) return mpv;
    final id = value.trim().toLowerCase();
    return values.firstWhere((core) => core.id == id, orElse: () => mpv);
  }
}
