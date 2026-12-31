import 'dart:async' show unawaited;
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:argosy/features/player/playback_controller.dart';
import 'package:argosy/features/player/playback_event_queue.dart';
import 'package:argosy/features/player/stall_tracker.dart';
import 'package:argosy_api/api.dart';
import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;

import 'support/tracked_queues.dart';

/// ARGY-313: a rebuffer is reported once, tagged with its cause; the start-up
/// buffer and the buffer behind a source swap are not stalls; a flapping link
/// cannot spam the server.
/// A client whose every request fails the way the generated one reports a dead
/// link: an ApiException 400 wrapping the socket error. (Under the test
/// binding a real request would answer a genuine 400 instead.)
class _DeadLink extends ApiClient {
  @override
  Future<Response> invokeAPI(
    String path,
    String method,
    List<QueryParam> queryParams,
    Object? body,
    Map<String, String> headerParams,
    Map<String, String> formParams,
    String? contentType, {
    Future<void>? abortTrigger,
  }) async => throw ApiException.withInner(
    400,
    'Socket operation failed',
    const SocketException('link cut'),
    StackTrace.empty,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StallTracker', () {
    late DateTime clock;
    late List<StallReport> reports;
    late StallTracker t;

    void tick(int ms) => clock = clock.add(Duration(milliseconds: ms));

    setUp(() {
      clock = DateTime(2026, 11, 17, 12);
      reports = [];
      t = StallTracker(onReport: reports.add, now: () => clock);
    });

    void stall(int ms, {double pos = 10, double? ahead}) {
      t.bufferingStart(positionSeconds: pos, bufferedAheadSeconds: ahead);
      tick(ms);
      t.bufferingEnd();
    }

    test('pairs a start with its end into one report', () {
      t.arm();
      stall(1500, pos: 42, ahead: 3.5);

      expect(reports, hasLength(1));
      expect(reports.single.duration, const Duration(milliseconds: 1500));
      expect(reports.single.positionSeconds, 42);
      expect(reports.single.bufferedAheadSeconds, 3.5);
      expect(reports.single.ended, isTrue);
      expect(reports.single.cause, StallCause.play);
    });

    test('an end with no start, and a second start, report nothing extra', () {
      t.arm();
      t.bufferingEnd();
      expect(reports, isEmpty);

      t.bufferingStart(positionSeconds: 1);
      tick(500);
      t.bufferingStart(positionSeconds: 99); // ignored: one stall is open
      tick(500);
      t.bufferingEnd();
      expect(reports, hasLength(1));
      expect(reports.single.positionSeconds, 1);
      expect(reports.single.duration, const Duration(seconds: 1));
    });

    test('the initial start-up buffer is not a stall', () {
      // Never armed: nothing has played yet.
      stall(4000);
      expect(reports, isEmpty);
    });

    test('a swap or restart disarms until playback is seen again', () {
      t.arm();
      t.disarm(); // a transcode restart began
      stall(4000);
      expect(reports, isEmpty);

      t.arm();
      tick(5000);
      stall(900);
      expect(reports, hasLength(1));
    });

    test('a stall open when a swap begins is dropped, not reported', () {
      t.arm();
      t.bufferingStart(positionSeconds: 5);
      tick(3000);
      t.disarm();
      t.arm();
      t.bufferingEnd();
      expect(reports, isEmpty);
    });

    test('a seek within the window tags the stall as a seek', () {
      t.arm();
      t.noteSeek();
      tick(1000);
      stall(800);
      expect(reports.single.cause, StallCause.seek);
    });

    test('a resume within the window tags it resume; a seek beats it', () {
      t.arm();
      t.noteResume();
      tick(1000);
      stall(800);
      expect(reports.last.cause, StallCause.resume);

      tick(3000);
      t.noteResume();
      t.noteSeek();
      stall(800);
      expect(reports.last.cause, StallCause.seek);
    });

    test('a seek or resume long ago is not blamed', () {
      t.arm();
      t.noteSeek();
      t.noteResume();
      tick(20000);
      stall(800);
      expect(reports.single.cause, StallCause.play);
    });

    test('stalls under the minimum are coalesced away', () {
      t.arm();
      stall(100);
      expect(reports, isEmpty);
      stall(250);
      expect(reports, hasLength(1));
    });

    test('a flapping link sends at most one report per interval', () {
      t.arm();
      for (var i = 0; i < 6; i++) {
        stall(400);
        tick(100);
      }
      // 6 stalls of 400ms + 100ms gaps: the first goes at t=0.4s, and the next
      // that lands 2s or more after it goes at t=2.4s. The rest are dropped.
      expect(reports, hasLength(2));

      tick(2500);
      final before = reports.length;
      stall(400);
      expect(reports, hasLength(before + 1));
    });

    test('leaving mid-stall reports the time so far with ended: false', () {
      t.arm();
      t.bufferingStart(positionSeconds: 77);
      tick(2200);
      t.abandon();

      expect(reports, hasLength(1));
      expect(reports.single.ended, isFalse);
      expect(reports.single.duration, const Duration(milliseconds: 2200));
      expect(reports.single.positionSeconds, 77);

      // Nothing more once abandoned.
      t.bufferingEnd();
      expect(reports, hasLength(1));
      expect(t.armed, isFalse);
    });

    test('recovery mid-stall reports it as recovered, not ended', () {
      t.arm();
      t.bufferingStart(positionSeconds: 52);
      tick(180000);
      t.recover();
      t.disarm(); // the restart that follows

      expect(reports, hasLength(1));
      expect(reports.single.ended, isFalse);
      expect(reports.single.recovered, isTrue);
      expect(reports.single.duration, const Duration(minutes: 3));
      expect(reports.single.positionSeconds, 52);
    });

    test('recovery with no open stall reports nothing', () {
      t.arm();
      t.recover();
      expect(reports, isEmpty);
    });

    test('a fatal error mid-stall reports it as cut short, not recovered', () {
      t.arm();
      t.bufferingStart(positionSeconds: 31);
      tick(9000);
      t.fail();

      expect(reports, hasLength(1));
      expect(reports.single.ended, isFalse);
      expect(reports.single.recovered, isFalse);
      expect(reports.single.duration, const Duration(seconds: 9));
      expect(reports.single.startedAt, DateTime(2026, 11, 17, 12));
    });

    test('a fatal error with no open stall reports nothing', () {
      t.arm();
      t.fail();
      expect(reports, isEmpty);
    });

    test('a report says when the stall began, not when it ended', () {
      t.arm();
      tick(5000);
      stall(1500);
      expect(reports.single.startedAt, DateTime(2026, 11, 17, 12, 0, 5));
    });

    test('leaving with no open stall reports nothing', () {
      t.arm();
      t.abandon();
      expect(reports, isEmpty);
    });
  });

  group('PlaybackController stall wiring', () {
    late PlaybackController c;
    late List<PlaybackEvent> sent;

    BetterPlayerEvent ev(BetterPlayerEventType type) => BetterPlayerEvent(type);

    late DateTime clock;
    void tick(int ms) => clock = clock.add(Duration(milliseconds: ms));

    void playing() {
      c.debugVideoValue = VideoPlayerValue(
        duration: const Duration(seconds: 309),
        position: const Duration(seconds: 100),
        isPlaying: true,
      );
      c.handlePlayerEvent(ev(BetterPlayerEventType.progress));
    }

    setUp(() {
      sent = [];
      clock = DateTime.utc(2026, 11, 17, 12);
      c = PlaybackController(
        libraryApi: LibraryApi(ApiClient()),
        transcodeApi: TranscodeApi(ApiClient()),
        authApi: AuthApi(ApiClient()),
        baseUrl: 'http://localhost',
        token: null,
        itemId: 'item-1',
        title: 'Futurama s03e05',
        catalogDuration: 1355.872,
        isTranscode: true,
        hevc: true,
        hevcHardware: true,
        subtitles: const [],
        preferredLanguages: const [],
        prefs: null,
      );
      c.baseOffset = 500;
      c.debugSessionId = 's500';
      c.debugStallSink = sent.add;
      c.debugNow = () => clock;
      addTearDown(() {
        c.debugSessionId = null;
        c.debugStallSink = null;
        c.dispose();
      });
    });

    test(
      'a mid-play rebuffer sends one event with absolute position',
      () async {
        playing();
        c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
        tick(300);
        c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));

        expect(sent, hasLength(1));
        final e = sent.single;
        expect(e.kind, PlaybackEventKindEnum.stall);
        expect(e.cause, PlaybackEventCauseEnum.play);
        expect(e.positionSeconds, closeTo(600, 0.001)); // 500 + 100
        expect(e.durationMs, 300);
        expect(e.sessionId, 's500');
        expect(e.ended, isTrue);
      },
    );

    test('buffering before any real playback is not reported', () async {
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));
      expect(sent, isEmpty);
    });

    test('buffering while starting (a swap) is not reported', () async {
      playing();
      c.starting = true;
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));
      expect(sent, isEmpty);
    });

    test('a seek just before the stall tags it seek', () async {
      playing();
      c.debugStalls.noteSeek();
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));
      expect(sent.single.cause, PlaybackEventCauseEnum.seek);
    });

    test('leaving mid-stall sends ended: false on teardown', () async {
      playing();
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.debugSessionId = null;
      c.didChangeAppLifecycleState(AppLifecycleState.detached);
      expect(sent, hasLength(1));
      expect(sent.single.ended, isFalse);
    });

    test('a stall the stream dies in is reported once, as recovered', () async {
      playing();
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.exception));
      await pumpEventQueue(); // the deferred restart runs and disarms the tracker

      expect(sent, hasLength(1));
      expect(sent.single.recovered, isTrue);
      expect(sent.single.ended, isFalse);
      expect(sent.single.sessionId, 's500');
      expect(sent.single.positionSeconds, closeTo(600, 0.001));
    });

    test('an error while playing, with no stall open, reports nothing', () async {
      playing();
      c.handlePlayerEvent(ev(BetterPlayerEventType.exception));
      await pumpEventQueue();
      expect(sent, isEmpty);
    });

    test('a seek restart drops the open stall', () async {
      playing();
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      unawaited(c.seekTo(1000)); // beyond the encoded window: a restart
      await pumpEventQueue();
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));
      expect(sent, isEmpty);
    });

    test('a failing send never reaches playback', () async {
      c.debugStallSink = null; // real client, nothing listening on localhost
      playing();
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));
      await pumpEventQueue();
      expect(c.fatalError, isFalse);
    }, skip: Platform.isWindows);
  });

  group('PlaybackController stall events carry time, id and network '
      '(ARGY-331)', () {
    late Directory dir;
    late TrackedEventQueue queue;
    final connections = <PlaybackEventNetworkEnum>[];

    BetterPlayerEvent ev(BetterPlayerEventType type) => BetterPlayerEvent(type);
    late DateTime clock;
    void tick(int ms) => clock = clock.add(Duration(milliseconds: ms));

    PlaybackController make({
      bool transcode = true,
      PlaybackEventQueue? q,
      bool disposeAtEnd = true,
    }) {
      final c = PlaybackController(
        libraryApi: LibraryApi(_DeadLink()),
        transcodeApi: TranscodeApi(ApiClient()),
        authApi: AuthApi(ApiClient()),
        baseUrl: 'http://localhost',
        token: null,
        itemId: 'item-1',
        title: 't',
        catalogDuration: 1355.872,
        isTranscode: transcode,
        hevc: true,
        hevcHardware: true,
        subtitles: const [],
        preferredLanguages: const [],
        prefs: null,
        eventQueue: q,
        networkReader: () async => connections.removeAt(0),
      );
      c.debugNow = () => clock;
      c.debugVideoValue = VideoPlayerValue(
        duration: const Duration(seconds: 309),
        position: const Duration(seconds: 100),
        isPlaying: true,
      );
      c.handlePlayerEvent(ev(BetterPlayerEventType.progress));
      if (disposeAtEnd) addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      clock = DateTime.utc(2026, 11, 17, 12);
      dir = Directory.systemTemp.createTempSync('argy331c');
      queue = TrackedEventQueue(
        file: File('${dir.path}/q.json'),
        minGap: Duration.zero,
        sendTimeout: const Duration(milliseconds: 200),
      );
      connections
        ..clear()
        ..add(PlaybackEventNetworkEnum.cellular);
    });
    tearDown(() async {
      await queue.idle(); // disposing the player may have used it again
      dir.deleteSync(recursive: true);
    });

    test('the event says when it began, which connection, and has its own id',
        () async {
      final sent = <PlaybackEvent>[];
      final c = make()..debugStallSink = sent.add;
      final began = clock;
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      await pumpEventQueue(); // the connection type is read
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));

      final e = sent.single;
      expect(e.network, PlaybackEventNetworkEnum.cellular);
      expect(e.eventId, hasLength(32));
      // The start of the stall, not the moment it was reported.
      expect(e.occurredAt, began);
    });

    test('a stall reported on a dead link is queued, not lost', () async {
      final c = make(q: queue);
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      await pumpEventQueue(); // the connection type is read
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingEnd));
      await queue.idle(); // enqueue, then one failed send against the dead link

      final held = await queue.debugEntries();
      expect(held, hasLength(1));
      expect(held.single.network, PlaybackEventNetworkEnum.cellular);
      expect(c.fatalError, isFalse);
      // A fresh queue on the same file (an app restart) still holds it.
      final reborn = PlaybackEventQueue(file: File('${dir.path}/q.json'));
      expect(await reborn.pendingCount(), 1);
    });

    test('playback that dies on a fatal error mid-stall reports the stall',
        () async {
      final sent = <PlaybackEvent>[];
      final c = make(transcode: false)..debugStallSink = sent.add;
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.handlePlayerEvent(ev(BetterPlayerEventType.exception));

      expect(c.fatalError, isTrue);
      expect(sent, hasLength(1));
      expect(sent.single.ended, isFalse);
      expect(sent.single.recovered, isNull);
    });

    test('a stall abandoned by leaving the player is reported', () async {
      final sent = <PlaybackEvent>[];
      final c = make(disposeAtEnd: false)..debugStallSink = sent.add;
      c.handlePlayerEvent(ev(BetterPlayerEventType.bufferingStart));
      tick(300);
      c.dispose();

      expect(sent, hasLength(1));
      expect(sent.single.ended, isFalse);
    });
  });
}
