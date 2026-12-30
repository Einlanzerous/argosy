// Launch on a dead link and the link coming back, end to end over real sockets
// (ARGY-349 with ARGY-350): the app opens on the saved sign-in while the
// session check hangs, and when the server answers again, with nobody touching
// anything, Home loads, this device's own id is filled in, the queued progress
// is sent as the right profile and the stall report goes out, once each.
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
import 'package:argosy/features/home/home_providers.dart';
import 'package:argosy/features/player/playback_event_queue.dart';
import 'package:argosy/features/player/player_providers.dart';
import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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

class _Server {
  bool up = false; // false: accepts and never answers
  final puts = <String>[];
  final events = <String>[];
  late final HttpServer http;

  Future<void> start() async {
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http.listen((req) async {
      if (!up) return; // hold the request open
      final path = req.uri.path;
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
      } else if (path == '/api/v1/continue') {
        res.write('[]');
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
      } else {
        res.statusCode = 404;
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

/// A way for the test to hold a [Ref], as the app's own drains are given one.
final _refProvider = Provider<Ref>((ref) => ref);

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
  var homeLoads = 0;

  setUp(() async {
    homeLoads = 0;
    dir = await Directory.systemTemp.createTemp('argosy-launch');
    server = _Server();
    await server.start();
    store = _Store();
    beacon = _Beacon();
    c = ProviderContainer(
      retry: (_, _) => null,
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
        homeDataProvider.overrideWith((ref) async {
          homeLoads++;
          await ref.watch(libraryApiProvider).listContinue();
          return HomeData();
        }),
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

  Future<void> queueWhileOffline() async {
    final q = c.read(offlineProgressQueueProvider);
    await q.enqueue(itemId: 'item-a', positionSeconds: 600); // alice's
    await store.setProfileId('bob');
    await q.enqueue(itemId: 'item-b', positionSeconds: 300); // bob's
    await store.setProfileId('alice');
    await c.read(playbackEventQueueProvider).enqueue('item-a', _stall());
  }

  test('a launch on a hung server heals itself when the server answers',
      () async {
    await queueWhileOffline();
    c.listen(authControllerProvider, (_, _) {});
    c.listen(beaconSyncProvider, (_, _) {});
    c.listen(homeDataProvider, (_, _) {});
    c.listen(selfDeviceIdProvider, (_, _) {});

    // The app is open on the saved sign-in; nothing has answered.
    await _until(() => c.read(authControllerProvider) == AuthStatus.authenticated);
    await _until(() => c.read(homeDataProvider).hasError);
    await _until(() => c.read(selfDeviceIdProvider).hasValue);
    expect(c.read(selfDeviceIdProvider).value, isNull);
    expect(c.read(linkHealthProvider).state, LinkState.degraded);
    expect(server.puts, isEmpty);

    // The server comes back. Nobody taps anything.
    server.up = true;
    await _until(() => c.read(homeDataProvider).hasValue);
    await _until(() => c.read(selfDeviceIdProvider).value == 'dev');
    await _until(() => server.puts.isNotEmpty && server.events.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(c.read(linkHealthProvider).state, LinkState.ok);
    // Only the profile the server says is active was written as: once.
    expect(server.puts, ['item-a']);
    expect(server.events, ['item-a']);
    expect(await c.read(offlineProgressQueueProvider).pendingCount(), 1);
    expect(store.profileId, 'alice');

    // This device's own heartbeat no longer looks foreign; another's does.
    final loads = homeLoads;
    beacon.evs.add(
      BeaconEvent(
        originDeviceId: 'dev',
        itemId: 'item-a',
        positionSeconds: 5,
        userId: 'alice',
        watched: false,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect(homeLoads, loads, reason: 'our own echo causes no refresh');
    beacon.evs.add(
      BeaconEvent(
        originDeviceId: 'other',
        itemId: 'item-a',
        positionSeconds: 5,
        userId: 'alice',
        watched: false,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect(homeLoads, loads + 1);
  });

  test('the late session check and a recovery draining together send each once',
      () async {
    server.up = true;
    await queueWhileOffline();
    final results = await Future.wait([
      flushOfflineProgress(c.read(_refProvider)),
      flushOfflineProgress(c.read(_refProvider)),
      flushPlaybackEvents(c.read(_refProvider)),
      flushPlaybackEvents(c.read(_refProvider)),
    ]);
    expect(results, hasLength(4));
    expect(server.puts, ['item-a'], reason: 'sent once, bob\'s entry kept');
    expect(server.events, ['item-a']);
    expect(await c.read(offlineProgressQueueProvider).pendingCount(), 1);
    expect(await c.read(playbackEventQueueProvider).pendingCount(), 0);
  });
}
