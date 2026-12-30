import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'api_providers.dart';
import 'request_limits.dart';
import 'silence_limit_client.dart';

/// Whether the app can reach Argosy, as far as ordinary requests can tell.
enum LinkState { ok, degraded }

/// How long [LinkHealth] waits between probes. A provider so tests can scale it.
class LinkWaits {
  const LinkWaits({
    this.initial = const Duration(seconds: 1),
    this.max = const Duration(minutes: 5),
    this.okReset = const Duration(seconds: 60),
  });

  /// The first wait, and the one the cycle returns to after [okReset].
  final Duration initial;

  /// The longest wait between probes.
  final Duration max;

  /// How long the link must stay [LinkState.ok] before the wait is [initial]
  /// again.
  final Duration okReset;

  static const production = LinkWaits();
}

final linkWaitsProvider = Provider<LinkWaits>((ref) => LinkWaits.production);

/// Answers "is Argosy there?": true only for a 2xx answer that decodes as the
/// contract's `PingResponse`. Anything else, an error status, no answer, or a
/// 200 that is not Argosy (a captive portal's login page), is false.
typedef LinkProbe = Future<bool> Function();

/// Two states, one way in and one way out (ARGY-349).
///
/// **In** ([report]): an ordinary request ended without an HTTP answer, or was
/// answered 502, 503 or 504. Probe, subtitle and no-limit requests never count,
/// a caller's own abort never counts, and neither does any status answered to
/// `startTranscode` (Argosy answers that 503 itself when every transcode slot
/// is in use). Any other answer, 500, 404 and 401 included, means Argosy was
/// reached.
///
/// **Out**: only a probe answered with a 2xx. Ordinary requests succeeding do
/// not change the state, so a healthy path next to a hung one cannot end
/// [LinkState.degraded] on its own.
///
/// **Probing** runs only while degraded, attached (signed in) and in the
/// foreground, one probe at a time. The wait starts at [LinkWaits.initial] and
/// doubles after every probe, answered or not, up to [LinkWaits.max]; it
/// returns to the start only after [LinkWaits.okReset] of [LinkState.ok]. A
/// probe also runs at once on [probeNow] and on resume. The timer stops in the
/// background and on [detach] (sign-out, and the engine outliving its activity
/// reports `detached`; the Android engine is cached by audio_service, so
/// timers would otherwise keep firing).
class LinkHealth {
  LinkHealth({
    required this.probe,
    this.waits = LinkWaits.production,
  }) : _wait = waits.initial;

  final LinkProbe probe;
  final LinkWaits waits;

  final StreamController<LinkState> _changes = StreamController.broadcast(
    sync: true,
  );
  LinkState _state = LinkState.ok;
  Duration _wait;
  Timer? _timer;
  Timer? _okTimer;
  bool _probing = false;
  bool _attached = false;
  bool _foreground = true;
  bool _disposed = false;

  /// Bumped by [reset] so a probe still in flight cannot answer for the old
  /// server address.
  int _epoch = 0;

  LinkState get state => _state;

  /// Every change of [state]. A [LinkState.ok] here is always a recovery. A
  /// [reset] is silent: starting fresh is not a recovery.
  Stream<LinkState> get changes => _changes.stream;

  /// Feeds a finished request in (the wrapper's `onOutcome`).
  void report(RequestOutcome outcome) {
    if (_disposed) return;
    switch (outcome.requestClass) {
      case RequestClass.probe:
      case RequestClass.subtitleFetch:
      case RequestClass.subtitleList:
      case RequestClass.unlimited:
        return;
      case RequestClass.sessionStart:
        // A status is an answer from Argosy; only no answer at all counts.
        if (outcome.statusCode != null) return;
      case RequestClass.write:
      case RequestClass.catalog:
        break;
    }
    final error = outcome.error;
    if (error != null) {
      // The caller gave up on its own request. That says nothing about the
      // link. A limit running out is a RequestAbortedException too, so that
      // case is told apart by its own type.
      if (error is http.RequestAbortedException &&
          error is! RequestSilenceException) {
        return;
      }
      _degrade('${outcome.method} ${outcome.url.path}: $error');
      return;
    }
    final status = outcome.statusCode;
    if (status == 502 || status == 503 || status == 504) {
      _degrade('${outcome.method} ${outcome.url.path}: answered $status');
    }
  }

  /// Probing may start: the user is signed in. [foreground] is the app's state
  /// at that moment.
  void attach({required bool foreground}) {
    if (_disposed) return;
    _attached = true;
    _foreground = foreground;
    _schedule();
  }

  /// Signed out (or the glue was rebuilt): no timer may keep running.
  void detach() {
    _attached = false;
    _timer?.cancel();
    _timer = null;
  }

  /// The app's lifecycle moved. Going to the background stops the timer;
  /// resuming probes at once if degraded. `inactive` is a pause the user
  /// barely notices (a dialog, PiP), so it changes nothing.
  void onLifecycle(AppLifecycleState state) {
    if (_disposed) return;
    switch (state) {
      case AppLifecycleState.resumed:
        _foreground = true;
        probeNow();
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _foreground = false;
        _timer?.cancel();
        _timer = null;
      case AppLifecycleState.inactive:
        break;
    }
  }

  /// One probe now, if degraded, signed in, in the foreground and none is
  /// running. For app resume, a tap on the panel's Retry and a Beacon open:
  /// things that happen outside the app's own reloading, so a reload can never
  /// cause the next probe.
  void probeNow() {
    if (_disposed || !_attached || !_foreground) return;
    if (_state != LinkState.degraded || _probing) return;
    unawaited(_runProbe());
  }

  /// The server address changed: forget the state, stop the timers, and start
  /// from the first wait. Silent: this is not a recovery.
  void reset() {
    if (_disposed) return;
    _epoch++;
    _timer?.cancel();
    _timer = null;
    _okTimer?.cancel();
    _okTimer = null;
    _wait = waits.initial;
    if (_state != LinkState.ok) _log('reset to ok');
    _state = LinkState.ok;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _okTimer?.cancel();
    unawaited(_changes.close());
  }

  void _degrade(String why) {
    if (_state == LinkState.degraded) return;
    _state = LinkState.degraded;
    _okTimer?.cancel();
    _okTimer = null;
    _log('degraded ($why)');
    _schedule();
    _changes.add(_state);
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (_disposed || !_attached || !_foreground || _probing) return;
    if (_state != LinkState.degraded) return;
    _timer = Timer(_wait, () {
      _timer = null;
      unawaited(_runProbe());
    });
  }

  Future<void> _runProbe() async {
    if (_probing || _disposed) return;
    _timer?.cancel();
    _timer = null;
    _probing = true;
    final epoch = _epoch;
    var answered = false;
    try {
      answered = await probe();
    } catch (_) {}
    _probing = false;
    if (_disposed) return;
    if (epoch != _epoch) {
      // The address changed while this probe was out, and the link may have
      // degraded at the new one meanwhile, when no probe could be scheduled
      // because this one was still running.
      _schedule();
      return;
    }
    // Doubles after every probe, whatever came of it.
    _wait = Duration(
      microseconds: math.min(_wait.inMicroseconds * 2, waits.max.inMicroseconds),
    );
    _log('probe ${answered ? 'answered' : 'failed'}; next wait $_wait');
    if (answered && _state == LinkState.degraded) {
      _state = LinkState.ok;
      _timer?.cancel();
      _timer = null;
      _okTimer?.cancel();
      _okTimer = Timer(waits.okReset, () {
        _okTimer = null;
        _wait = waits.initial;
      });
      _log('ok');
      _changes.add(_state);
    } else {
      _schedule();
    }
  }

  void _log(String message) {
    if (kDebugMode) debugPrint('[link] $message');
  }
}

/// The one [LinkHealth] for the app. Never rebuilt: the API client reports to
/// it and it probes through the API client, but each reaches the other only
/// when something happens, not while building, so the two providers are not a
/// cycle and a rebuilt client keeps the link state and the one timer. A change
/// of server address starts it fresh.
final Provider<LinkHealth> linkHealthProvider = Provider<LinkHealth>((ref) {
  final health = LinkHealth(
    waits: ref.read(linkWaitsProvider),
    probe: () async => await ref.read(systemApiProvider).ping() != null,
  );
  ref.listen(baseUrlProvider, (prev, next) {
    if (prev != next) health.reset();
  });
  ref.onDispose(health.dispose);
  return health;
});
