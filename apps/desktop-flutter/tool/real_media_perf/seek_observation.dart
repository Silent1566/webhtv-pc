class SeekObservation {
  SeekObservation({
    required this.preMs,
    required this.targetMs,
    required this.startUs,
  });
  static const timeoutUs = 8000000;
  final int preMs, targetMs, startUs;
  int? firstMs, firstUs, nextMs, nextUs;
  bool get recovered => nextUs != null;

  void observe(int ms, int timestampUs) {
    if (recovered ||
        timestampUs < startUs ||
        timestampUs - startUs > timeoutUs) {
      return;
    }
    if ((ms - targetMs).abs() > 3000 || ms - preMs < 20000) return;
    if (firstMs == null) {
      firstMs = ms;
      firstUs = timestampUs;
    } else if (ms > firstMs! && timestampUs > firstUs!) {
      nextMs = ms;
      nextUs = timestampUs;
    }
  }
}
