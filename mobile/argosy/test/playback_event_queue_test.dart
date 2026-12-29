import 'dart:convert';
import 'dart:io';

import 'package:argosy/features/player/playback_event_queue.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_test/flutter_test.dart';

/// ARGY-331: stall reports survive a bad link and a restart, go out once, and
/// carry the time they happened.
void main() {
  late Directory dir;
  late File file;
  late DateTime clock;

  PlaybackEvent event(
    String id, {
    DateTime? at,
    PlaybackEventNetworkEnum? net,
  }) => PlaybackEvent(
    kind: PlaybackEventKindEnum.stall,
    positionSeconds: 12.5,
    durationMs: 4000,
    cause: PlaybackEventCauseEnum.play,
    eventId: id,
    occurredAt: at ?? DateTime.utc(2026, 12, 29, 12),
    network: net ?? PlaybackEventNetworkEnum.cellular,
  );

  PlaybackEventQueue queue({
    int maxEntries = 50,
    Duration maxAge = const Duration(days: 7),
  }) => PlaybackEventQueue(
    file: file,
    now: () => clock,
    maxEntries: maxEntries,
    maxAge: maxAge,
    minGap: Duration.zero,
    sendTimeout: const Duration(milliseconds: 200),
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('argy331');
    file = File('${dir.path}/q/event_queue.json');
    clock = DateTime.utc(2026, 12, 29, 12, 30);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('minted ids are 32 hex chars and do not repeat', () {
    final ids = {for (var i = 0; i < 200; i++) newPlaybackEventId()};
    expect(ids, hasLength(200));
    expect(ids.every((i) => RegExp(r'^[0-9a-f]{32}$').hasMatch(i)), isTrue);
  });

  test('an event with no id is refused, not sent under a fresh one', () async {
    final e = PlaybackEvent(
      kind: PlaybackEventKindEnum.stall,
      positionSeconds: 1,
      durationMs: 1,
      cause: PlaybackEventCauseEnum.play,
    );
    await expectLater(queue().enqueue('i', e), throwsArgumentError);
  });

  test('a send that fails keeps the event; the next round delivers it once '
      'with its original time and network', () async {
    final q = queue();
    await q.enqueue('item-1', event('e1'));

    var online = false;
    final got = <(String, PlaybackEvent)>[];
    Future<void> send(String item, PlaybackEvent e) async {
      if (!online) throw const SocketException('link cut');
      got.add((item, e));
    }

    expect(await q.flush(send), 0);
    expect(await q.pendingCount(), 1);

    online = true;
    expect(await q.flush(send), 1);
    expect(await q.pendingCount(), 0);
    expect(got, hasLength(1));
    expect(got.single.$1, 'item-1');
    expect(got.single.$2.occurredAt, DateTime.utc(2026, 12, 29, 12));
    expect(got.single.$2.network, PlaybackEventNetworkEnum.cellular);

    expect(await q.flush(send), 0); // nothing left to send twice
    expect(got, hasLength(1));
  });

  test('a restart finds the queue on disk and still has the same event id and '
      'time', () async {
    await queue().enqueue('item-1', event('e1'));

    final reborn = queue(); // a new process: nothing in memory
    expect(await reborn.pendingCount(), 1);
    final got = <PlaybackEvent>[];
    await reborn.flush((_, e) async => got.add(e));
    expect(got.single.eventId, 'e1');
    expect(got.single.occurredAt, DateTime.utc(2026, 12, 29, 12));
    expect(got.single.network, PlaybackEventNetworkEnum.cellular);
    expect(await queue().pendingCount(), 0, reason: 'delivery is persisted');
  });

  test(
    'a lost response resends the same id (the server drops the repeat)',
    () async {
      final q = queue();
      await q.enqueue('item-1', event('e1'));
      final ids = <String?>[];
      var first = true;
      Future<void> send(String _, PlaybackEvent e) async {
        ids.add(e.eventId);
        if (first) {
          first = false;
          // The server accepted it; the answer never came back.
          throw const SocketException('reset');
        }
      }

      await q.flush(send);
      await q.flush(send);
      expect(ids, ['e1', 'e1']);
      expect(await q.pendingCount(), 0);
    },
  );

  test('the same event queued twice is held once', () async {
    final q = queue();
    await q.enqueue('item-1', event('e1'));
    await q.enqueue('item-1', event('e1'));
    expect(await q.pendingCount(), 1);
  });

  test('the count is bounded, oldest dropped first', () async {
    final q = queue(maxEntries: 3);
    for (var i = 1; i <= 5; i++) {
      await q.enqueue('item', event('e$i'));
    }
    expect(
      [for (final e in await q.debugEntries()) e.eventId],
      ['e3', 'e4', 'e5'],
    );
    // And the bound holds on disk, across a restart.
    expect(await queue(maxEntries: 3).pendingCount(), 3);
  });

  test('entries older than the max age are dropped, never sent', () async {
    final q = queue();
    await q.enqueue('item', event('old'));
    clock = clock.add(const Duration(days: 8));
    await q.enqueue('item', event('fresh'));

    final got = <String?>[];
    await q.flush((_, e) async => got.add(e.eventId));
    expect(got, ['fresh']);
  });

  test('a 4xx the server will never accept drops the event; 401, 429 and 5xx '
      'keep it', () async {
    for (final (code, kept) in [
      (404, false),
      (400, false),
      (401, true),
      (429, true),
      (503, true),
    ]) {
      if (file.existsSync()) file.deleteSync();
      final q = queue();
      await q.enqueue('item', event('e'));
      await q.flush((_, _) async => throw ApiException(code, 'x'));
      expect(await q.pendingCount(), kept ? 1 : 0, reason: 'HTTP $code');
    }
  });

  test(
    'the client\'s wrapped transport failure (a 400 with an inner cause) is a '
    'dead link, not a refusal',
    () async {
      final q = queue();
      await q.enqueue('item', event('e'));
      await q.flush(
        (_, _) async => throw ApiException.withInner(
          400,
          'Socket operation failed',
          const SocketException('down'),
          StackTrace.empty,
        ),
      );
      expect(await q.pendingCount(), 1);
    },
  );

  test(
    'a failure ends the round: one request, not one per queued event',
    () async {
      final q = queue();
      for (var i = 0; i < 5; i++) {
        await q.enqueue('item', event('e$i'));
      }
      var calls = 0;
      await q.flush((_, _) async {
        calls++;
        throw const SocketException('down');
      });
      expect(calls, 1);
      expect(await q.pendingCount(), 5);
    },
  );

  test('a send that hangs is cut off', () async {
    final q = queue();
    await q.enqueue('item', event('e1'));
    final sw = Stopwatch()..start();
    await q.flush((a, b) => Future<void>.delayed(const Duration(seconds: 30)));
    expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    expect(await q.pendingCount(), 1);
  });

  test('two flushes at once send each event once', () async {
    final q = queue();
    await q.enqueue('item', event('e1'));
    var calls = 0;
    Future<void> send(String a, PlaybackEvent b) async {
      calls++;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    await Future.wait([q.flush(send), q.flush(send)]);
    expect(calls, 1);
  });

  test('a damaged file or entry loses only what it damaged', () async {
    await queue().enqueue('item', event('good'));
    final list = jsonDecode(file.readAsStringSync()) as List<dynamic>;
    file.writeAsStringSync(
      jsonEncode([
        ...list,
        {'junk': true},
      ]),
    );
    expect(await queue().pendingCount(), 1);

    file.writeAsStringSync('{not json');
    expect(await queue().pendingCount(), 0);
  });
}
