import 'dart:async';
import 'dart:io';

import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Records what reached the server, and can be told to fail the way an
/// unreachable server does.
class _FakeLibraryApi extends LibraryApi {
  final List<(String, double)> reported = [];
  final List<String> watched = [];

  /// null = succeed; otherwise thrown from every call.
  Object? failure;

  @override
  Future<PlayState?> reportProgress(
    String itemId,
    ProgressUpdate progressUpdate, {
    Future<void>? abortTrigger,
  }) async {
    final f = failure;
    if (f != null) throw f;
    reported.add((itemId, progressUpdate.positionSeconds.toDouble()));
    return null;
  }

  @override
  Future<PlayState?> setWatched(
    String itemId,
    WatchedUpdate watchedUpdate, {
    Future<void>? abortTrigger,
  }) async {
    final f = failure;
    if (f != null) throw f;
    watched.add(itemId);
    return null;
  }
}

void main() {
  late Directory dir;
  late OfflineProgressQueue queue;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('argosy-queue-test');
    queue = OfflineProgressQueue(file: File('${dir.path}/queue.json'));
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('holds a position and delivers it once the server is back', () async {
    await queue.enqueue(
      itemId: 'a',
      positionSeconds: 120,
      durationSeconds: 2400,
    );
    expect(await queue.pendingCount(), 1);

    final api = _FakeLibraryApi();
    expect(await queue.flush(api), 1);
    expect(api.reported, [('a', 120.0)]);
    expect(await queue.pendingCount(), 0);
  });

  // Finishing an episode offline reports the position and the finish at once, and
  // they can be the first thing a new queue is asked to do (ARGY-353).
  test('a position recorded while the file is still being read is kept', () async {
    await queue.enqueue(itemId: 'old', positionSeconds: 5);
    final reborn = OfflineProgressQueue(file: File('${dir.path}/queue.json'));
    await Future.wait([
      reborn.enqueue(itemId: 'a', positionSeconds: 100, watched: true),
      reborn.enqueue(itemId: 'a', positionSeconds: 90),
      for (var i = 0; i < 20; i++)
        reborn.enqueue(itemId: 'item-$i', positionSeconds: 10),
    ]);

    expect(await reborn.pendingCount(), 22);
    final api = _FakeLibraryApi();
    await reborn.flush(api);
    expect(api.watched, ['a']);
  });

  test('keeps only the furthest position for an item', () async {
    await queue.enqueue(itemId: 'a', positionSeconds: 100);
    await queue.enqueue(itemId: 'a', positionSeconds: 900);
    // A stale report from a restarted player must not rewind the resume point.
    await queue.enqueue(itemId: 'a', positionSeconds: 30);

    expect(await queue.pendingCount(), 1);
    final api = _FakeLibraryApi();
    await queue.flush(api);
    expect(api.reported, [('a', 900.0)]);
  });

  test('an offline finish still marks watched on reconnect', () async {
    await queue.enqueue(
      itemId: 'a',
      positionSeconds: 2390,
      durationSeconds: 2400,
      watched: true,
    );
    final api = _FakeLibraryApi();
    await queue.flush(api);
    expect(api.watched, ['a']);
  });

  test('a watched flag survives a later position-only report', () async {
    await queue.enqueue(itemId: 'a', positionSeconds: 2390, watched: true);
    await queue.enqueue(itemId: 'a', positionSeconds: 2395);
    final api = _FakeLibraryApi();
    await queue.flush(api);
    expect(
      api.watched,
      ['a'],
      reason: 'finishing offline must not be undone by the next heartbeat',
    );
  });

  test('survives a restart — the queue is the whole point', () async {
    await queue.enqueue(itemId: 'a', positionSeconds: 300);

    final reopened = OfflineProgressQueue(file: File('${dir.path}/queue.json'));
    expect(await reopened.pendingCount(), 1);
    final api = _FakeLibraryApi();
    expect(await reopened.flush(api), 1);
    expect(api.reported, [('a', 300.0)]);
  });

  test('a still-offline flush keeps everything queued', () async {
    await queue.enqueue(itemId: 'a', positionSeconds: 300);
    final api = _FakeLibraryApi()..failure = const SocketException('no route');

    expect(await queue.flush(api), 0);
    expect(await queue.pendingCount(), 1);
  });

  test('drops an entry the server rejects outright', () async {
    await queue.enqueue(itemId: 'gone', positionSeconds: 300);
    // A deleted item 404s forever; retrying it every launch would never work.
    final api = _FakeLibraryApi()..failure = ApiException(404, 'not found');

    await queue.flush(api);
    expect(await queue.pendingCount(), 0);
  });

  group('settled', () {
    test('drops a queued position a live report has overtaken', () async {
      // Watched to 30:00 offline, then the network came back and the heartbeat
      // reported 35:00 directly. Draining the queue blind would write 1800 over
      // 2100 — and if the viewer closes the player right then, no further
      // heartbeat repairs it.
      await queue.enqueue(itemId: 'a', positionSeconds: 1800);
      await queue.settled(itemId: 'a', positionSeconds: 2100);

      expect(await queue.pendingCount(), 0);
      final api = _FakeLibraryApi();
      await queue.flush(api);
      expect(api.reported, isEmpty, reason: 'nothing left to rewind with');
    });

    test('leaves a queued position that is still ahead', () async {
      await queue.enqueue(itemId: 'a', positionSeconds: 2100);
      await queue.settled(itemId: 'a', positionSeconds: 1800);

      expect(await queue.pendingCount(), 1);
      final api = _FakeLibraryApi();
      await queue.flush(api);
      expect(api.reported, [('a', 2100.0)]);
    });

    test('keeps an offline finish but moves it forward', () async {
      await queue.enqueue(itemId: 'a', positionSeconds: 1800, watched: true);
      await queue.settled(itemId: 'a', positionSeconds: 2100);

      final api = _FakeLibraryApi();
      await queue.flush(api);
      expect(api.watched, [
        'a',
      ], reason: 'finishing offline must still be reported');
      expect(
        api.reported,
        isEmpty,
        reason: 'the live report already moved the server to 2100',
      );
    });

    test('a kept offline finish does not re-send the settled position', () async {
      await queue.enqueue(itemId: 'a', positionSeconds: 1800, watched: true);
      await queue.settled(itemId: 'a', positionSeconds: 2100);

      final api = _FakeLibraryApi();
      await queue.flush(api);
      expect(api.reported, isEmpty, reason: 'the server already has 2100');
      expect(api.watched, ['a']);
    });

    test('is a no-op for an item that was never queued', () async {
      await queue.settled(itemId: 'never', positionSeconds: 100);
      expect(await queue.pendingCount(), 0);
    });
  });

  test('keeps an entry a 5xx failed, since that may recover', () async {
    await queue.enqueue(itemId: 'a', positionSeconds: 300);
    final api = _FakeLibraryApi()..failure = ApiException(503, 'unavailable');

    await queue.flush(api);
    expect(await queue.pendingCount(), 1);
  });

  // ARGY-335. The fake above throws a raw SocketException, which the generated
  // client never lets through: it wraps every transport failure as
  // ApiException(400) with the real error in innerException. These run through
  // the real LibraryApi/ApiClient against a real socket.
  group('through the real generated client', () {
    HttpServer? server;
    final seen = <String>[];

    tearDown(() async {
      await server?.close(force: true);
      server = null;
      seen.clear();
    });

    LibraryApi apiAt(int port, {http.Client? client}) {
      final c = ApiClient(basePath: 'http://127.0.0.1:$port');
      if (client != null) c.client = client;
      return LibraryApi(c);
    }

    /// A server that answers [status] (bodyless, so 2xx parses as no content) to everything
    /// and records each request.
    Future<int> serve(int Function(HttpRequest) status) async {
      final s = await HttpServer.bind('127.0.0.1', 0);
      server = s;
      s.listen((req) async {
        await req.drain<void>();
        seen.add('${req.method} ${req.uri.path}');
        final code = status(req);
        req.response.statusCode = code;
        await req.response.close();
      });
      return s.port;
    }

    Future<int> deadPort() async {
      final s = await HttpServer.bind('127.0.0.1', 0);
      final port = s.port;
      await s.close(force: true);
      return port;
    }

    Future<void> two() async {
      await queue.enqueue(itemId: 'a', positionSeconds: 100);
      await queue.enqueue(
        itemId: 'b',
        positionSeconds: 200,
        watched: true,
      );
    }

    test('a refused connection keeps every entry, then delivers them', () async {
      await two();
      expect(await queue.flush(apiAt(await deadPort())), 0);
      expect(await queue.pendingCount(), 2);

      final port = await serve((_) => 204);
      expect(await queue.flush(apiAt(port)), 2);
      expect(await queue.pendingCount(), 0);
      expect(seen, [
        'PUT /api/v1/items/a/progress',
        'PUT /api/v1/items/b/progress',
        'POST /api/v1/items/b/watched',
      ]);
    });

    test('a connection dropped mid-request keeps every entry', () async {
      await two();
      final s = await HttpServer.bind('127.0.0.1', 0);
      server = s;
      s.listen((req) => req.response.detachSocket().then((x) => x.destroy()));
      expect(await queue.flush(apiAt(s.port)), 0);
      expect(await queue.pendingCount(), 2);
    });

    test('a reply the client cannot decode keeps the entry', () async {
      await queue.enqueue(itemId: 'a', positionSeconds: 100);
      final api = apiAt(
        1,
        client: MockClient(
          (_) async => http.Response(
            '{"nope":',
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      expect(await queue.flush(api), 0);
      expect(await queue.pendingCount(), 1);
    });

    test('an aborted request keeps every entry', () async {
      await two();
      final api = apiAt(
        1,
        client: MockClient(
          (_) async => throw http.ClientException('Connection closed'),
        ),
      );
      expect(await queue.flush(api), 0);
      expect(await queue.pendingCount(), 2);
    });

    test('a real 404 still removes its entry and the rest go on', () async {
      await two();
      final port = await serve((r) => r.uri.path.contains('/a/') ? 404 : 204);
      expect(await queue.flush(apiAt(port)), 1);
      expect(await queue.pendingCount(), 0);
    });

    for (final code in [401, 408, 429, 503]) {
      test('a $code keeps the entries and stops the round', () async {
        await two();
        final port = await serve((_) => code);
        expect(await queue.flush(apiAt(port)), 0);
        expect(await queue.pendingCount(), 2);
        expect(seen, hasLength(1), reason: 'one request, not a hammering');
      });
    }

    test('a 403 keeps its entry but does not block the one behind it', () async {
      await two();
      final port = await serve((r) => r.uri.path.contains('/a/') ? 403 : 204);
      expect(await queue.flush(apiAt(port)), 1);
      expect(await queue.pendingCount(), 1);
    });

    test('position sent but watched failed: stays, position not re-sent',
        () async {
      await queue.enqueue(itemId: 'b', positionSeconds: 200, watched: true);
      var watchedUp = false;
      final port = await serve(
        (r) => r.uri.path.endsWith('/watched') && !watchedUp ? 503 : 204,
      );
      expect(await queue.flush(apiAt(port)), 0);
      expect(await queue.pendingCount(), 1);

      watchedUp = true;
      seen.clear();
      expect(await queue.flush(apiAt(port)), 1);
      expect(await queue.pendingCount(), 0);
      expect(seen, ['POST /api/v1/items/b/watched'],
          reason: 'must not re-send a position another device may have passed');
    });

    test('an entry replaced while it is being sent is not removed', () async {
      await queue.enqueue(itemId: 'a', positionSeconds: 100);
      final gate = Completer<void>();
      final api = apiAt(
        1,
        client: MockClient((_) async {
          await gate.future;
          return http.Response('', 204);
        }),
      );
      final flushing = queue.flush(api);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await queue.enqueue(itemId: 'a', positionSeconds: 900);
      gate.complete();
      await flushing;
      expect(await queue.pendingCount(), 1, reason: 'the newer one stays');
    });

    test('two drains at once send each entry once', () async {
      await two();
      final port = await serve((_) => 204);
      final api = apiAt(port);
      await Future.wait([queue.flush(api), queue.flush(api)]);
      expect(seen.where((s) => s.endsWith('/a/progress')), hasLength(1));
      expect(await queue.pendingCount(), 0);
    });
  });
}
