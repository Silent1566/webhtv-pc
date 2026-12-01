import '../core/protocol.dart';
import '../core/request_cancellation.dart';

/// Optional request-local cancellation for active home/category probes.
abstract interface class CancellableProbeRuntime {
  Future<SiteResult> homeCancellable(
    Site site, {
    required RequestCancellation cancellation,
  });

  Future<SiteResult> categoryCancellable(
    Site site, {
    required String typeId,
    required int page,
    Map<String, String> filters = const {},
    required RequestCancellation cancellation,
  });
}

/// Request-local detail cancellation, independent from legacy probe fakes.
abstract interface class CancellableDetailProbeRuntime {
  Future<SiteResult> detailCancellable(
    Site site,
    String vodId, {
    VodIdentityHint? identity,
    required RequestCancellation cancellation,
  });
}

/// Only implementations guaranteeing playback-owner isolation may opt in.
abstract interface class DiagnosticPlayRuntime {
  Future<SiteResult> playDiagnostic(
    Site site, {
    required String episodeTarget,
    String? flag,
    String? vodId,
    required RequestCancellation cancellation,
    required bool Function() isCurrent,
  });
}
