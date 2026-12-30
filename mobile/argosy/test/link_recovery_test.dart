// What the app does when the connection comes back (ARGY-349): reload what
// failed at once, only what failed, send what was queued, and never in a
// storm. Runs the real `beaconSyncProvider` glue, `LiveRefresh` and
// `LinkHealth` on a fake clock, with the screens' providers replaced by
// counted fakes.

import 'dart:async';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/link_health.dart';
import 'package:argosy/api/request_limits.dart';
import 'package:argosy/api/silence_limit_client.dart';
import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy/features/beacon/beacon_client.dart';
import 'package:argosy/features/beacon/beacon_event.dart';
import 'package:argosy/features/beacon/beacon_providers.dart';
import 'package:argosy/features/browse/media_card.dart';
import 'package:argosy/features/home/home_providers.dart';
import 'package:argosy/features/library/library_controller.dart';
import 'package:argosy/features/player/playback_event_queue.dart';
import 'package:argosy/features/player/player_providers.dart';
import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy_api/api.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Authed extends AuthController {
  @override
  AuthStatus build() => AuthStatus.authenticated;

  @override
  Future<void> signOut() async => state = AuthStatus.unauthenticated;
}

class _FakeBeacon implements BeaconClient {
  final opens = StreamController<void>.broadcast();
  final evs = StreamController<BeaconEvent>.broadcast();
  @override
  Stream<void> get opened => opens.stream;
  @override
  Stream<BeaconEvent> get events => evs.stream;
  @override
  void start() {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Queue extends OfflineProgressQueue {
  int flushes = 0;
  @override
  Future<int> flush(LibraryApi api) async => flushes++;
}

class _Events extends PlaybackEventQueue {
  int flushes = 0;
  @override
  Future<int> flush(PlaybackEventSender send) async => flushes++;
}

class _Ping extends SystemApi {
  _Ping(this.rig) : super(ApiClient());
  final _Rig rig;
  @override
  Future<PingResponse?> ping({Future<void>? abortTrigger}) async {
    rig.probes.add(rig.async.elapsed);
    if (!rig.up) throw ApiException(502, 'bad gateway');
    return PingResponse(service: 'argosy', status: 'ok', version: '1');
  }
}

RequestOutcome _refused() => RequestOutcome(
  method: 'GET',
  url: Uri.parse('http://h/api/v1/continue'),
  requestClass: RequestClass.catalog,
  error: const _Refused('refused'),
);

class _Refused implements Exception {
  const _Refused(this.m);
  final String m;
}

HomeData _homeData() => HomeData();

class _Rig {
  _Rig(this.async) {
    container = ProviderContainer(
      retry: (_, _) => null, // only recovery can supply the data
      overrides: [
        authControllerProvider.overrideWith(_Authed.new),
        beaconClientProvider.overrideWithValue(beacon),
        libraryApiProvider.overrideWithValue(LibraryApi(ApiClient())),
        systemApiProvider.overrideWith((ref) => _Ping(this)),
        offlineProgressQueueProvider.overrideWithValue(queue),
        playbackEventQueueProvider.overrideWithValue(events),
        selfDeviceIdProvider.overrideWith((ref) async {
          selfReads++;
          return selfId;
        }),
        homeDataProvider.overrideWith((ref) async {
          homeLoads.add(async.elapsed);
          if (hang) {
            await Future<void>.delayed(const Duration(seconds: 8));
            health.report(_refused());
            throw const _Refused('timeout');
          }
          if (!up || failNext > 0) {
            if (failNext > 0) failNext--;
            health.report(_refused());
            throw const _Refused('refused');
          }
          return _homeData();
        }),
        libraryResultsProvider.overrideWith((ref) async {
          libraryLoads++;
          if (libraryHangs) return Completer<List<MediaCard>>().future;
          if (libraryFails) throw const _Refused('refused');
          return const <MediaCard>[];
        }),
      ],
    );
    health = container.read(linkHealthProvider);
    container.listen(beaconSyncProvider, (_, _) {});
    container.listen(homeDataProvider, (_, _) {});
    async.flushMicrotasks();
  }

  final FakeAsync async;
  late final ProviderContainer container;
  late final LinkHealth health;
  final beacon = _FakeBeacon();
  final queue = _Queue();
  final events = _Events();
  final probes = <Duration>[];
  final homeLoads = <Duration>[];
  bool up = true;
  bool hang = false;
  int failNext = 0;
  int selfReads = 0;
  String? selfId = 'me';
  int libraryLoads = 0;
  bool libraryHangs = false;
  bool libraryFails = false;

  AsyncValue<HomeData> get home => container.read(homeDataProvider);

  /// Lets the invalidations and loads the last call started run.
  void settle() {
    async.flushMicrotasks();
    async.elapse(Duration.zero);
    async.flushMicrotasks();
  }

  void elapse(Duration d) {
    async.elapse(d);
    async.flushMicrotasks();
  }

  /// A request failed on a link that is down, as the wrapper would report it.
  void linkFails() => health.report(_refused());

  void lifecycle(AppLifecycleState s) {
    WidgetsBinding.instance.handleAppLifecycleStateChanged(s);
    settle();
  }

  void toBackground() {
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
  }

  void toForeground() {
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
  }

  void dispose() {
    container.dispose();
    beacon.opens.close();
    beacon.evs.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void rigTest(String name, void Function(_Rig r) body) {
    test(name, () {
      fakeAsync((async) {
        final r = _Rig(async);
        body(r);
        r.dispose();
      });
    });
  }

  group('on every change from degraded to ok', () {
    rigTest('reloads once and drains both queues, even inside the 5 s window', (
      r,
    ) {
      final base = r.homeLoads.length; // the first load
      // A resume starts a refresh; the link is down, so it fails and degrades.
      r.up = false;
      r.toBackground();
      r.toForeground();
      expect(r.homeLoads.length, base + 1);
      expect(r.health.state, LinkState.degraded);
      expect(r.queue.flushes, 0);

      r.up = true;
      r.elapse(const Duration(seconds: 2)); // the 1 s probe answers
      expect(r.health.state, LinkState.ok);
      expect(r.homeLoads.length, base + 2, reason: 'not dropped by the throttle');
      expect(r.queue.flushes, 1);
      expect(r.events.flushes, 1);
      expect(r.home.hasValue, isTrue);

      // A resume or a reconnect straight after is a duplicate.
      r.toBackground();
      r.toForeground();
      r.beacon.opens.add(null);
      r.beacon.opens.add(null);
      r.elapse(const Duration(seconds: 1));
      expect(r.homeLoads.length, base + 2);
    });

    rigTest('the first Beacon open with the link never degraded reloads nothing',
        (r) {
      final base = r.homeLoads.length;
      r.beacon.opens.add(null);
      r.elapse(const Duration(seconds: 10));
      expect(r.homeLoads.length, base);
      expect(r.queue.flushes, 0);
      expect(r.events.flushes, 0);
    });

    rigTest('a Beacon open probes at once while degraded', (r) {
      r.up = false;
      r.linkFails();
      r.beacon.opens.add(null);
      r.settle();
      expect(r.probes, [Duration.zero]);
    });

    rigTest('Library: a grid on screen is not reloaded, loading or failing',
        (r) {
      r.container.listen(libraryResultsProvider, (_, _) {});
      r.settle();
      expect(r.container.read(libraryResultsProvider).hasValue, isTrue);
      expect(r.libraryLoads, 1);

      for (final mode in ['hang', 'fail']) {
        r.libraryHangs = mode == 'hang';
        r.libraryFails = mode == 'fail';
        r.linkFails();
        r.elapse(const Duration(minutes: 1));
        expect(r.health.state, LinkState.ok);
        expect(r.libraryLoads, 1, reason: 'no load while the grid is up ($mode)');
        expect(r.container.read(libraryResultsProvider).hasValue, isTrue);
      }
    });

    rigTest('Library: a panel is reloaded, and so is a failed filter change',
        (r) {
      r.libraryFails = true;
      r.container.listen(libraryResultsProvider, (_, _) {});
      r.settle();
      expect(r.container.read(libraryResultsProvider).hasError, isTrue);
      expect(r.libraryLoads, 1);

      r.libraryFails = false;
      r.linkFails();
      r.elapse(const Duration(seconds: 2));
      expect(r.libraryLoads, 2);
      expect(r.container.read(libraryResultsProvider).hasValue, isTrue);

      // A failed load for a new filter: an error that still holds the old grid.
      r.libraryFails = true;
      r.container.invalidate(libraryResultsProvider);
      r.settle();
      final s = r.container.read(libraryResultsProvider);
      expect(s.hasError, isTrue);
      r.libraryFails = false;
      r.linkFails();
      r.elapse(const Duration(seconds: 3));
      expect(r.container.read(libraryResultsProvider).hasValue, isTrue);
      expect(r.container.read(libraryResultsProvider).hasError, isFalse);
    });

    test('Library that is not alive is not created', () {
      fakeAsync((async) {
        final r = _Rig(async);
        r.linkFails();
        r.elapse(const Duration(seconds: 2));
        expect(r.libraryLoads, 0);
        r.dispose();
      });
    });

    rigTest('this device\'s own id is fetched again when launch could not', (r) {
      r.selfId = null;
      r.container.invalidate(selfDeviceIdProvider);
      r.settle();
      final reads = r.selfReads;
      r.selfId = 'me';
      r.linkFails();
      r.elapse(const Duration(seconds: 2));
      expect(r.selfReads, reads + 1);
      expect(r.container.read(selfDeviceIdProvider).value, 'me');

      // Known: left alone.
      r.linkFails();
      r.elapse(const Duration(seconds: 5));
      expect(r.selfReads, reads + 1);
    });
  });

  group('a recovery just after a failed refresh is not lost', () {
    rigTest('(a) resume while the server refuses', (r) {
      r.up = false;
      r.toBackground();
      r.toForeground(); // refresh fails at once
      expect(r.home.hasError, isTrue);
      r.elapse(const Duration(milliseconds: 500));
      r.up = true; // answers inside the 5 s window
      r.elapse(const Duration(seconds: 1));
      expect(r.home.hasValue, isTrue);
      expect(r.health.state, LinkState.ok);
    });

    rigTest('(b) flapping: a recovery reload is refused, the next probe wins',
        (r) {
      r.up = false;
      r.linkFails();
      r.settle();
      r.up = true;
      r.failNext = 1; // the reload after the first recovery is refused at once
      r.elapse(const Duration(seconds: 1));
      expect(r.home.hasError, isTrue);
      expect(r.health.state, LinkState.degraded);
      r.elapse(const Duration(seconds: 3)); // the next probe is 2 s later
      expect(r.home.hasValue, isTrue);
      expect(r.health.state, LinkState.ok);
    });
  });

  group('reload counts stay bounded', () {
    void bounded(_Rig r) {
      r.homeLoads.clear();
      r.linkFails();
      r.elapse(const Duration(minutes: 20));
      expect(r.homeLoads.length, lessThanOrEqualTo(11));
      expect(r.homeLoads.length, greaterThan(5));
      for (var i = 10; i < r.homeLoads.length; i++) {
        expect(
          (r.homeLoads[i] - r.homeLoads[i - 1]).inSeconds,
          greaterThanOrEqualTo(300),
        );
      }
    }

    rigTest('Home\'s load always ends at its limit (one hung path)', (r) {
      r.hang = true;
      bounded(r);
    });

    rigTest('Home\'s load always fails at once (flapping, or a 503)', (r) {
      r.failNext = 1 << 30;
      bounded(r);
    });
  });

  group('nothing runs when it should not', () {
    rigTest('in the background', (r) {
      r.up = false;
      r.toBackground();
      r.linkFails();
      r.elapse(const Duration(minutes: 30));
      expect(r.probes, isEmpty);
      r.up = true;
      r.toForeground();
      expect(r.probes, hasLength(1));
      expect(r.health.state, LinkState.ok);
    });

    test('after sign-out, and once the container is gone', () {
      fakeAsync((async) {
        final r = _Rig(async);
        r.up = false;
        r.linkFails();
        (r.container.read(authControllerProvider.notifier) as _Authed).signOut();
        r.settle();
        r.elapse(const Duration(minutes: 30));
        expect(r.probes, isEmpty);
        r.dispose();
        expect(async.pendingTimers, isEmpty);
      });
    });
  });
}
