// The retry policy over real sockets (ARGY-351), no `retry:` override anywhere:
// the four providers behind a Retry button make one pass and stop, whether the
// server never answers or answers 500, while Search keeps Riverpod's retry. And
// end to end, with nobody touching anything: a hung server (or one answering
// 502), Home in error after one pass, the server answering again, Home loaded
// and both queues drained.
//
// A plain test(): testWidgets replaces dart:io HTTP with a stub.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/link_health.dart';
import 'package:argosy/api/request_limits.dart';
import 'package:argosy/api/token_store.dart';
import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy/features/auth/profile_sync.dart';
import 'package:argosy/features/beacon/beacon_client.dart';
import 'package:argosy/features/beacon/beacon_event.dart';
import 'package:argosy/features/beacon/beacon_providers.dart';
import 'package:argosy/features/detail/detail_providers.dart';
import 'package:argosy/features/home/home_providers.dart';
import 'package:argosy/features/library/library_controller.dart';
import 'package:argosy/features/player/playback_event_queue.dart';
import 'package:argosy/features/player/player_providers.dart';
import 'package:argosy/features/search/search_providers.dart';
import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends TokenStore {
  _Store() : super(const FlutterSecureStorage());
  String? _p = 'alice';
  @override
  String? get token => 't1';
  @override
  String? get profileId => _p;
  @override
  String? get baseUrl => null;
  @override
  bool get hasToken => true;
  @override
  Future<void> load() async {}
  @override
  Future<void> setProfileId(String? id) async {
    if (id == _p) return;
    _p = id;
    profileGeneration++;
  }
}

class _Beacon implements BeaconClient {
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

class _BaseUrl extends BaseUrlController {
  _BaseUrl(this.url);
  final String url;
  @override
  String build() => url;
}

enum _Mode {
  /// Accepts and never answers.
  hang,

  /// Answers every request 500.
  error500,

  /// Answers every request 502, the ping included, as a gateway does.
  gateway502,

  /// Answers normally.
  up,
}

class _Server {
  _Mode mode = _Mode.hang;

  /// Every request that reached the server, as `METHOD path`.
  final requests = <String>[];
  final puts = <String>[];
  final events = <String>[];
  late final HttpServer http;

  Future<void> start() async {
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http.listen((req) async {
      final path = req.uri.path;
      requests.add('${req.method} $path');
      switch (mode) {
        case _Mode.hang:
          return; // hold the request open
        case _Mode.error500:
          req.response.statusCode = 500;
          await req.response.close();
          return;
        case _Mode.gateway502:
          req.response.statusCode = 502;
          await req.response.close();
          return;
        case _Mode.up:
          break;
      }
      final res = req.response..headers.contentType = ContentType.json;
      if (path == '/api/v1/auth/me') {
        res.write(
          jsonEncode(
            Session(
              accountId: 'acc',
              userId: 'alice',
              deviceId: 'dev',
              role: Role.viewer,
              isOwner: false,
            ).toJson(),
          ),
        );
      } else if (path == '/api/v1/ping') {
        res.write(
          jsonEncode(
            PingResponse(service: 'argosy', status: 'ok', version: '1').toJson(),
          ),
        );
      } else if (req.method == 'PUT' && path.endsWith('/progress')) {
        puts.add(path.split('/')[4]);
        res.write(
          jsonEncode(
            PlayState(
              positionSeconds: 1,
              durationSeconds: 2,
              watched: false,
            ).toJson(),
          ),
        );
      } else if (req.method == 'POST' && path.endsWith('/playback-events')) {
        events.add(path.split('/')[4]);
        res.statusCode = 204;
      } else if (path == '/api/v1/user/preferences') {
        res.statusCode = 404;
      } else {
        res.write('[]'); // continue, ondeck, recent, vaults, facets, libraries
      }
      await res.close();
    });
  }
}

Future<void> _until(bool Function() cond, {int seconds = 8}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

PlaybackEvent _stall() => PlaybackEvent(
  kind: PlaybackEventKindEnum.stall,
  positionSeconds: 10,
  durationMs: 1500,
  cause: PlaybackEventCauseEnum.play,
  eventId: 'e1',
);

void main() {
  // The glue listens to the app's lifecycle, which needs a binding; the test
  // binding stubs dart:io HTTP, so real sockets need that stub removed.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);

  late _Server server;
  late _Store store;
  late _Beacon beacon;
  late Directory dir;
  late ProviderContainer c;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('argosy-retry');
    server = _Server();
    await server.start();
    store = _Store();
    beacon = _Beacon();
    // No `retry:` on the container: each provider carries the app's own policy.
    c = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(store),
        baseUrlProvider.overrideWith(
          () => _BaseUrl('http://127.0.0.1:${server.http.port}'),
        ),
        requestLimitsProvider.overrideWithValue(
          const RequestLimits(
            probe: Duration(milliseconds: 300),
            sessionStart: Duration(milliseconds: 300),
            subtitleFetch: Duration(milliseconds: 300),
            subtitleList: Duration(milliseconds: 300),
            write: Duration(milliseconds: 300),
            catalog: Duration(milliseconds: 300),
          ),
        ),
        linkWaitsProvider.overrideWithValue(
          const LinkWaits(
            initial: Duration(milliseconds: 50),
            max: Duration(milliseconds: 200),
            okReset: Duration(seconds: 1),
          ),
        ),
        beaconClientProvider.overrideWithValue(beacon),
        offlineProgressQueueProvider.overrideWith(
          (ref) => OfflineProgressQueue(
            file: File('${dir.path}/offline.json'),
            ownerOf: () => ref.read(tokenStoreProvider).profileId,
            activeProfile: () => fetchAndStoreProfile(ref),
          ),
        ),
        playbackEventQueueProvider.overrideWithValue(
          PlaybackEventQueue(
            file: File('${dir.path}/events.json'),
            minGap: Duration.zero,
          ),
        ),
      ],
    );
  });

  tearDown(() async {
    c.dispose();
    await beacon.opens.close();
    await beacon.evs.close();
    await server.http.close(force: true);
    await dir.delete(recursive: true);
  });

  /// Listens to [provider] until it is in error, then waits long enough for
  /// Riverpod's first retry (200 ms) and the ones after it to have happened, and
  /// returns how many requests reached the server in all.
  Future<int> requestsAfterSettling(ProviderListenable<AsyncValue<Object?>> p) async {
    c.listen(p, (_, _) {});
    await _until(() => c.read(p).hasError);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    return server.requests.length;
  }

  final providers = <String, ProviderListenable<AsyncValue<Object?>>>{
    'homeDataProvider': homeDataProvider,
    'movieDetailProvider': movieDetailProvider('m1'),
    'seriesDetailProvider': seriesDetailProvider('s1'),
    'libraryResultsProvider': libraryResultsProvider,
  };
  // One pass: Home asks four things at once; the others ask one thing first.
  const onePass = {
    'homeDataProvider': 4,
    'movieDetailProvider': 1,
    'seriesDetailProvider': 1,
    'libraryResultsProvider': 1,
  };

  for (final mode in [_Mode.hang, _Mode.error500]) {
    for (final entry in providers.entries) {
      test('${entry.key} makes one pass against a server that is ${mode.name}',
          () async {
        server.mode = mode;
        final after = await requestsAfterSettling(entry.value);
        expect(after, onePass[entry.key], reason: server.requests.join(', '));
      });
    }

    test('searchResultsProvider still has Riverpod\'s retry (${mode.name})',
        () async {
      server.mode = mode;
      c.read(searchQueryProvider.notifier).set('bleach');
      final after = await requestsAfterSettling(searchResultsProvider);
      expect(after, greaterThan(1), reason: server.requests.join(', '));
    });
  }

  Future<void> queueWhileOffline() async {
    await c
        .read(offlineProgressQueueProvider)
        .enqueue(itemId: 'item-a', positionSeconds: 600);
    await c.read(playbackEventQueueProvider).enqueue('item-a', _stall());
  }

  for (final mode in [_Mode.hang, _Mode.gateway502]) {
    test('end to end with a server that is ${mode.name}: it heals by itself',
        () async {
      server.mode = mode;
      await queueWhileOffline();
      c.listen(authControllerProvider, (_, _) {});
      c.listen(beaconSyncProvider, (_, _) {});
      c.listen(homeDataProvider, (_, _) {});
      c.listen(selfDeviceIdProvider, (_, _) {});

      await _until(
        () => c.read(authControllerProvider) == AuthStatus.authenticated,
      );
      // Home is in error at the limit (or at once, for 502) after one pass.
      await _until(() => c.read(homeDataProvider).hasError);
      expect(c.read(linkHealthProvider).state, LinkState.degraded);
      bool homeCall(String r) =>
          r.endsWith('/continue') ||
          r.endsWith('/ondeck') ||
          r.endsWith('/recent') ||
          r.endsWith('/user/preferences');
      final firstPass = server.requests.where(homeCall).length;
      expect(firstPass, 4);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(
        server.requests.where(homeCall).length,
        4,
        reason: 'no hidden re-send while the link is down',
      );
      expect(c.read(homeDataProvider).hasError, isTrue);
      expect(server.puts, isEmpty);

      // The server answers again. Nobody taps anything.
      server.mode = _Mode.up;
      await _until(() => c.read(homeDataProvider).hasValue);
      await _until(() => server.puts.isNotEmpty && server.events.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(c.read(linkHealthProvider).state, LinkState.ok);
      expect(server.puts, ['item-a']);
      expect(server.events, ['item-a']);
      expect(await c.read(offlineProgressQueueProvider).pendingCount(), 0);
      expect(await c.read(playbackEventQueueProvider).pendingCount(), 0);
    });
  }
}
