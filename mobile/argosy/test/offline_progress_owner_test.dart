// Progress queued under one profile is only sent as that profile (ARGY-343).

import 'dart:convert';
import 'dart:io';

import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeLibraryApi extends LibraryApi {
  final List<(String, double)> reported = [];
  final List<String> watched = [];

  @override
  Future<PlayState?> reportProgress(
    String itemId,
    ProgressUpdate progressUpdate, {
    Future<void>? abortTrigger,
  }) async {
    reported.add((itemId, progressUpdate.positionSeconds.toDouble()));
    return null;
  }

  @override
  Future<PlayState?> setWatched(
    String itemId,
    WatchedUpdate watchedUpdate, {
    Future<void>? abortTrigger,
  }) async {
    watched.add(itemId);
    return null;
  }
}

void main() {
  late Directory dir;
  late File file;
  // What the device believes (local) and what the server says (active).
  String? local;
  String? active;
  var serverReachable = true;

  OfflineProgressQueue open() => OfflineProgressQueue(
    file: file,
    ownerOf: () => local,
    activeProfile: () async {
      if (!serverReachable) throw const SocketException('no route');
      return active;
    },
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('argosy-owner-test');
    file = File('${dir.path}/queue.json');
    local = 'alice';
    active = 'alice';
    serverReachable = true;
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('progress queued as Alice is not sent once Bob is active', () async {
    final q = open();
    await q.enqueue(itemId: 'film', positionSeconds: 600, watched: true);

    active = 'bob'; // switched in place; the token is unchanged
    final api = _FakeLibraryApi();
    expect(await q.flush(api), 0);
    expect(api.reported, isEmpty);
    expect(api.watched, isEmpty);
    expect(await q.pendingCount(), 1, reason: 'kept for when Alice returns');

    active = 'alice';
    expect(await q.flush(api), 1);
    expect(api.reported, [('film', 600.0)]);
    expect(api.watched, ['film']);
  });

  test('the same item can wait under two profiles', () async {
    final q = open();
    await q.enqueue(itemId: 'film', positionSeconds: 600);
    local = 'bob';
    await q.enqueue(itemId: 'film', positionSeconds: 100);
    expect(await q.pendingCount(), 2);

    final api = _FakeLibraryApi();
    active = 'bob';
    await q.flush(api);
    expect(api.reported, [('film', 100.0)]);
    active = 'alice';
    await q.flush(api);
    expect(api.reported, [('film', 100.0), ('film', 600.0)]);
    expect(await q.pendingCount(), 0);
  });

  test('a live report as Bob does not settle Alice\'s queued entry', () async {
    final q = open();
    await q.enqueue(itemId: 'film', positionSeconds: 600);
    local = 'bob';
    await q.settled(itemId: 'film', positionSeconds: 900);
    expect(await q.pendingCount(), 1);
  });

  test('entries keep their owner across a restart and a re-pair', () async {
    await open().enqueue(itemId: 'film', positionSeconds: 600);
    // Sign-out and re-pair as Bob leave the file alone.
    local = null;
    active = 'bob';
    final reopened = open();
    final api = _FakeLibraryApi();
    expect(await reopened.flush(api), 0);
    expect(await reopened.pendingCount(), 1);
    active = 'alice';
    expect(await reopened.flush(api), 1);
  });

  test('an entry written before owners existed goes to the active profile', () async {
    await file.writeAsString(
      jsonEncode([
        {
          'itemId': 'old',
          'positionSeconds': 300,
          'durationSeconds': 2400,
          'at': DateTime.now().toIso8601String(),
          'watched': false,
          'positionSent': false,
        },
      ]),
    );
    active = 'bob';
    final q = open();
    final api = _FakeLibraryApi();
    expect(await q.flush(api), 1, reason: 'sent as before: nobody loses it');
    expect(api.reported, [('old', 300.0)]);
  });

  test('an unowned entry is adopted and then sent as the active profile', () async {
    await file.writeAsString(
      jsonEncode([
        {
          'itemId': 'old',
          'positionSeconds': 300,
          'at': DateTime.now().toIso8601String(),
          'watched': false,
          'positionSent': false,
        },
      ]),
    );
    active = 'bob';
    final q = open();
    // The adoption is written down even if the send then fails to land.
    expect(await open().pendingCount(), 1);
    await q.flush(_FakeLibraryApi());
    final stored = jsonDecode(await file.readAsString()) as List;
    expect(stored, isEmpty);
  });

  test('when the server cannot say who is active nothing is sent', () async {
    final q = open();
    await q.enqueue(itemId: 'film', positionSeconds: 600);
    serverReachable = false;
    final api = _FakeLibraryApi();
    expect(await q.flush(api), 0);
    expect(api.reported, isEmpty);
    expect(await q.pendingCount(), 1);
  });

  test('an unowned entry stays unowned on disk until it is adopted', () async {
    local = null; // a device that has not learned its profile yet
    final q = open();
    await q.enqueue(itemId: 'film', positionSeconds: 600);
    final stored = jsonDecode(await file.readAsString()) as List;
    expect((stored.single as Map)['owner'], isNull);
  });

  test('a live report settles a legacy unowned entry for the same item', () async {
    // Queued before owners existed, the launch drain failed, then the viewer
    // played the title online to 900 s as Alice.
    await file.writeAsString(
      jsonEncode([
        {
          'itemId': 'film',
          'positionSeconds': 500,
          'at': DateTime.now().toIso8601String(),
          'watched': false,
          'positionSent': false,
        },
      ]),
    );
    final q = open();
    await q.settled(itemId: 'film', positionSeconds: 900);
    final api = _FakeLibraryApi();
    await q.flush(api);
    expect(api.reported, isEmpty, reason: '500 must not land over 900');
    expect(await q.pendingCount(), 0);
  });

  test('queueing a position takes over a legacy unowned entry', () async {
    await file.writeAsString(
      jsonEncode([
        {
          'itemId': 'film',
          'positionSeconds': 500,
          'at': DateTime.now().toIso8601String(),
          'watched': false,
          'positionSent': false,
        },
      ]),
    );
    final q = open();
    await q.enqueue(itemId: 'film', positionSeconds: 700);
    expect(await q.pendingCount(), 1);
    final api = _FakeLibraryApi();
    await q.flush(api);
    expect(api.reported, [('film', 700.0)]);
  });

  test('adopting merges clashing entries and keeps a watched mark', () async {
    final at = DateTime.now();
    await file.writeAsString(
      jsonEncode([
        {
          'itemId': 'film',
          'owner': 'alice',
          'positionSeconds': 400,
          'at': at.toIso8601String(),
          'watched': false,
          'positionSent': false,
        },
        {
          'itemId': 'film',
          'positionSeconds': 300,
          'at': at.subtract(const Duration(hours: 1)).toIso8601String(),
          'watched': true,
          'positionSent': true,
        },
      ]),
    );
    final api = _FakeLibraryApi();
    await open().flush(api);
    expect(api.reported, [('film', 400.0)], reason: 'furthest position wins');
    expect(api.watched, ['film'], reason: 'the finished mark is not lost');
  });

  test('a switch in the middle of a drain stops it', () async {
    final q = open();
    await q.enqueue(itemId: 'a', positionSeconds: 10);
    await q.enqueue(itemId: 'b', positionSeconds: 20);
    final api = _SwitchingApi(() => local = 'bob');
    await q.flush(api);
    expect(api.reported.map((e) => e.$1), ['a'], reason: 'b is not sent as Bob');
    expect(await q.pendingCount(), 1);
  });
}

/// Reports one position, then the device's profile moves.
class _SwitchingApi extends _FakeLibraryApi {
  _SwitchingApi(this.onFirst);
  final void Function() onFirst;

  @override
  Future<PlayState?> reportProgress(
    String itemId,
    ProgressUpdate progressUpdate, {
    Future<void>? abortTrigger,
  }) async {
    final r = await super.reportProgress(itemId, progressUpdate);
    if (reported.length == 1) onFirst();
    return r;
  }
}
