// Silence limits over real sockets (ARGY-348): the shared API client, the
// generated client, the player's setup and the offline queue, against a server
// that answers slowly, never, or stops mid-body.
//
// These are plain test()s: a testWidgets test replaces dart:io HTTP with a stub
// that answers 400, so a real socket would never be reached. Limits are scaled
// to hundreds of milliseconds, with trickles several times shorter than the
// limit, so a slow CI machine does not tip a healthy response over its limit.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/request_limits.dart';
import 'package:argosy/api/silence_limit_client.dart';
import 'package:argosy/api/transient_error.dart';
import 'package:argosy/features/player/player_providers.dart';
import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy/features/stow/stow_store.dart';
import 'package:argosy/platform/device_capabilities.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// One request as the server saw it, and whether the client hung up on it.
class _Conn {
  _Conn(this.socket, this.method, this.path);

  final Socket socket;
  final String method;
  final String path;
  final _closed = Completer<DateTime>();

  /// Completes when the client closes its end.
  Future<DateTime> get clientClosed => _closed.future;
  bool get hungUp => _closed.isCompleted;

  void _hangUp() {
    if (!_closed.isCompleted) _closed.complete(DateTime.now());
  }

  void head(int status, {int? contentLength, String type = 'application/json'}) {
    socket.write(
      'HTTP/1.1 $status X\r\n'
      'Content-Type: $type\r\n'
      '${contentLength == null ? '' : 'Content-Length: $contentLength\r\n'}'
      'Connection: close\r\n\r\n',
    );
  }

  /// A complete answer, then the connection is ended.
  Future<void> respond(int status, String body, {String type = 'application/json'}) async {
    head(status, contentLength: utf8.encode(body).length, type: type);
    socket.write(body);
    await socket.flush();
    await socket.close();
  }

  /// A complete answer that arrives in [piece]-character pieces, [gap] apart.
  Future<void> trickle(String body, {int piece = 10, required Duration gap}) async {
    head(200, contentLength: utf8.encode(body).length);
    for (var i = 0; i < body.length && !hungUp; i += piece) {
      socket.write(body.substring(i, i + piece > body.length ? body.length : i + piece));
      await socket.flush();
      await Future<void>.delayed(gap);
    }
    if (!hungUp) await socket.close();
  }
}

class _Server {
  _Server._(this._socket);

  final ServerSocket _socket;
  final List<_Conn> requests = [];
  int get port => _socket.port;

  static Future<_Server> start(FutureOr<void> Function(_Conn) onRequest) async {
    final server = _Server._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    server._socket.listen((socket) {
      final buf = StringBuffer();
      _Conn? conn;
      socket.listen(
        (data) {
          if (conn != null) return; // a request body, or nothing we need
          buf.write(latin1.decode(data));
          final text = buf.toString();
          if (!text.contains('\r\n\r\n')) return;
          final line = text.substring(0, text.indexOf('\r\n')).split(' ');
          final c = conn = _Conn(socket, line[0], Uri.parse(line[1]).path);
          server.requests.add(c);
          unawaited(Future.sync(() => onRequest(c)));
        },
        onDone: () => conn?._hangUp(),
        onError: (Object _) => conn?._hangUp(),
        cancelOnError: true,
      );
    });
    return server;
  }

  Iterable<_Conn> to(String path) => requests.where((c) => c.path == path);
  Future<void> close() => _socket.close();
}

class _FixedBase extends BaseUrlController {
  _FixedBase(this.url);
  final String url;
  @override
  String build() => url;
}

const _item = 'item-1';

RequestLimits _limits({
  Duration probe = const Duration(milliseconds: 300),
  Duration sessionStart = const Duration(milliseconds: 300),
  Duration subtitleFetch = const Duration(milliseconds: 300),
  Duration subtitleList = const Duration(milliseconds: 300),
  Duration write = const Duration(milliseconds: 300),
  Duration catalog = const Duration(milliseconds: 400),
}) => RequestLimits(
  probe: probe,
  sessionStart: sessionStart,
  subtitleFetch: subtitleFetch,
  subtitleList: subtitleList,
  write: write,
  catalog: catalog,
);

final _itemJson = jsonEncode(
  MediaItemDetail(
    id: _item,
    kind: 'movie',
    title: 'Test Film',
    filePath: 'movies/Test Film (2026).mkv',
    durationSeconds: 7200,
    reviewRequired: false,
  ).toJson(),
);
final _playbackJson = jsonEncode(
  PlaybackInfo(
    directPlay: false,
    method: PlaybackInfoMethodEnum.transcode,
    container: 'matroska,webm',
  ).toJson(),
);

const _quick = Duration(milliseconds: 1);

void main() {
  late _Server server;
  late ProviderContainer container;
  late Directory tempDir;

  Future<void> start(
    FutureOr<void> Function(_Conn) handler, {
    RequestLimits? limits,
  }) async {
    tempDir = await Directory.systemTemp.createTemp('argosy-silence');
    server = await _Server.start(handler);
    container = ProviderContainer(
      overrides: [
        baseUrlProvider.overrideWith(
          () => _FixedBase('http://127.0.0.1:${server.port}'),
        ),
        requestLimitsProvider.overrideWithValue(limits ?? _limits()),
        stowStoreProvider.overrideWithValue(StowStore(root: tempDir)),
        progressReadPolicyProvider.overrideWithValue(
          const ProgressReadPolicy(retryDelay: _quick),
        ),
      ],
    );
    DeviceCapabilities.debugOverride(
      hevc4k: false,
      hevcHardware: false,
      displayModeHeight: null,
    );
  }

  tearDown(() async {
    container.dispose();
    DeviceCapabilities.debugReset();
    await server.close();
    await tempDir.delete(recursive: true);
  });

  /// Answers everything the player's setup asks for except what [special] takes.
  Future<void> Function(_Conn) setupServer(
    FutureOr<bool> Function(_Conn) special,
  ) => (c) async {
    if (await special(c)) return;
    switch (c.path) {
      case '/api/v1/items/$_item':
        await c.respond(200, _itemJson);
      case '/api/v1/items/$_item/playback':
        await c.respond(200, _playbackJson);
      case '/api/v1/items/$_item/subtitles':
        await c.respond(200, '[]');
      default:
        await c.respond(200, '{}');
    }
  };

  const key = (itemId: _item, needsProgress: false);

  test('a response that keeps arriving completes, however long it takes',
      () async {
    // Each body trickles for about four times the 400 ms catalog limit, with
    // never more than 80 ms between pieces.
    await start(
      setupServer((c) async {
        if (c.path == '/api/v1/items/$_item' ||
            c.path == '/api/v1/items/$_item/playback') {
          await c.trickle(
            c.path.endsWith('playback') ? _playbackJson : _itemJson,
            gap: const Duration(milliseconds: 80),
            piece: c.path.endsWith('playback') ? 6 : 12,
          );
          return true;
        }
        return false;
      }),
    );
    final sw = Stopwatch()..start();
    final setup = await container.read(playerSetupProvider(key).future);
    expect(sw.elapsed, greaterThan(const Duration(milliseconds: 800)));
    expect(setup.item.id, _item);
    expect(server.to('/api/v1/items/$_item'), hasLength(1));
    expect(server.to('/api/v1/items/$_item/playback'), hasLength(1));
  });

  test('a server that never answers: the socket is closed at the limit, once',
      () async {
    await start((c) async {}, limits: _limits());
    final sw = Stopwatch()..start();
    Object? error;
    try {
      await container.read(systemApiProvider).ping();
    } catch (e) {
      error = e;
    }
    expect(error, isA<ApiException>());
    expect((error! as ApiException).code, 400);
    expect((error as ApiException).innerException, isA<RequestSilenceException>());
    expect(isTransientError(error), isTrue);
    expect(mapApiError(error).message, startsWith("Couldn't reach the server"));
    expect(sw.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 270)));

    final conn = server.requests.single;
    await conn.clientClosed.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.requests, hasLength(1), reason: 'nothing is sent a second time');
  });

  test('a server that sends part of a body and stops: socket closed at the limit',
      () async {
    await start((c) async {
      c.head(200, contentLength: 1000);
      c.socket.write('{"id":');
      await c.socket.flush();
    });
    Object? error;
    try {
      await container.read(libraryApiProvider).getMediaItem(_item);
    } catch (e) {
      error = e;
    }
    // The generated client does not catch a failure while the body is read, so
    // this one arrives raw.
    expect(error, isA<RequestSilenceException>());
    expect((error! as RequestSilenceException).inBody, isTrue);
    expect(isTransientError(error), isTrue);
    expect(mapApiError(error).message, startsWith("Couldn't reach the server"));
    await server.requests.single.clientClosed.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.requests, hasLength(1));
  });

  test('a 500 is the server\'s problem, not the connection', () async {
    await start((c) => c.respond(500, '{"error":"boom"}'));
    Object? error;
    try {
      await container.read(libraryApiProvider).getMediaItem(_item);
    } catch (e) {
      error = e;
    }
    expect(error, isA<ApiException>());
    expect(mapApiError(error!).message, startsWith('The server had a problem'));
  });

  test('over an inner client whose send never returns, the future still fails',
      () async {
    await start((c) async {}); // only so the shared teardown has a server
    final client = ApiClient(basePath: 'http://never.test')
      ..client = SilenceLimitClient(
        _NeverConnects(),
        _limits(probe: const Duration(milliseconds: 150)),
      );
    final sw = Stopwatch()..start();
    Object? error;
    try {
      await SystemApi(client).ping();
    } catch (e) {
      error = e;
    }
    expect(error, isA<ApiException>());
    expect(isTransientError(error!), isTrue);
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('a title whose item never answers fails setup after two attempts, each socket closed',
      () async {
    await start(setupServer((c) {
      if (c.path == '/api/v1/items/$_item') return true; // no answer
      return false;
    }));
    await expectLater(
      container.read(playerSetupProvider(key).future),
      throwsA(isA<ApiFailure>()),
    );
    final attempts = server.to('/api/v1/items/$_item').toList();
    expect(attempts, hasLength(2));
    for (final a in attempts) {
      await a.clientClosed.timeout(const Duration(seconds: 3));
    }
  });

  test('a subtitle may take longer than the catalog limit and is fetched once',
      () async {
    await start(
      (c) async {
        await Future<void>.delayed(const Duration(milliseconds: 700));
        await c.respond(200, 'WEBVTT\n', type: 'text/vtt');
      },
      limits: _limits(
        catalog: const Duration(milliseconds: 300),
        subtitleFetch: const Duration(seconds: 3),
      ),
    );
    final vtt = await container.read(libraryApiProvider).getSubtitle(_item, 'en');
    expect(vtt, startsWith('WEBVTT'));
    expect(server.requests, hasLength(1));
  });

  test('a subtitle list that never answers lets setup finish with no tracks',
      () async {
    await start(
      setupServer((c) => c.path == '/api/v1/items/$_item/subtitles'),
      limits: _limits(subtitleList: const Duration(milliseconds: 500)),
    );
    final sw = Stopwatch()..start();
    final setup = await container.read(playerSetupProvider(key).future);
    expect(setup.subtitles, isEmpty);
    expect(sw.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 450)));
    await server
        .to('/api/v1/items/$_item/subtitles')
        .single
        .clientClosed
        .timeout(const Duration(seconds: 3));
  });

  group('the offline queue keeps its entry', () {
    late Directory queueDir;
    late OfflineProgressQueue queue;

    setUp(() async {
      queueDir = await Directory.systemTemp.createTemp('argosy-silence-queue');
      queue = OfflineProgressQueue(file: File('${queueDir.path}/queue.json'));
    });
    tearDown(() => queueDir.delete(recursive: true));

    test('when the first-byte limit ends the request', () async {
      await start((c) async {});
      await queue.enqueue(itemId: _item, positionSeconds: 120, durationSeconds: 2400);
      expect(await queue.flush(container.read(libraryApiProvider)), 0);
      expect(await queue.pendingCount(), 1);
      expect(server.requests, hasLength(1));
    });

    test('when the between-bytes limit ends the request', () async {
      await start((c) async {
        c.head(200, contentLength: 1000);
        c.socket.write('{"positi');
        await c.socket.flush();
      });
      await queue.enqueue(itemId: _item, positionSeconds: 120, durationSeconds: 2400);
      expect(await queue.flush(container.read(libraryApiProvider)), 0);
      expect(await queue.pendingCount(), 1);
      expect(server.requests, hasLength(1));
    });
  });
}

/// An inner client that never finishes connecting.
class _NeverConnects extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Completer<http.StreamedResponse>().future;
}
