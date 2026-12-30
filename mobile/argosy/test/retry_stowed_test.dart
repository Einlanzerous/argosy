import 'dart:io';

import 'package:argosy/features/player/playback_controller.dart';
import 'package:argosy_api/api.dart';
import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Retry on a downloaded title must reopen the local file at the viewer's place
/// and never touch the network (ARGY-336). It used to choose a source on
/// `isTranscode` alone, and a stowed title is not a transcode, so it streamed
/// `/stream` instead.
const _duration = 1440.0;

class _Transcode extends TranscodeApi {
  _Transcode() : super(ApiClient());
  int starts = 0;

  @override
  Future<TranscodeSession?> startTranscode(
    String itemId, {
    TranscodeStartRequest? transcodeStartRequest,
    Future<void>? abortTrigger,
  }) async {
    starts++;
    throw const SocketException('offline');
  }
}

class _Library extends LibraryApi {
  _Library() : super(ApiClient());

  @override
  Future<OnDeckItem?> getNextEpisode(
    String id, {
    Future<void>? abortTrigger,
  }) async => throw ApiException(404, 'none');

  @override
  Future<PlayState?> reportProgress(
    String itemId,
    ProgressUpdate progressUpdate, {
    Future<void>? abortTrigger,
  }) async => null;
}

class _Rig {
  _Rig(String path) {
    c = PlaybackController(
      libraryApi: _Library(),
      transcodeApi: transcode,
      authApi: AuthApi(ApiClient()),
      baseUrl: 'http://localhost',
      token: null,
      itemId: 'item-1',
      title: 'Stowed',
      catalogDuration: _duration,
      isTranscode: false,
      hevc: true,
      hevcHardware: true,
      subtitles: const [],
      preferredLanguages: const [],
      prefs: null,
      localPath: path,
    );
    c.debugOpenLocal = (p, at) async {
      local.add((p, at));
      if (failNext > 0) {
        failNext--;
        throw PlatformException(code: 'open');
      }
    };
    c.debugOpenDirect = (url, at) async => direct.add(url);
  }

  final transcode = _Transcode();
  late final PlaybackController c;
  final local = <(String, double)>[];
  final direct = <String>[];
  int failNext = 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('retry_stowed');
    path = '${dir.path}/ep.mkv';
    File(path).writeAsBytesSync([0]);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test(
    'retry after a failed first start reopens the file at the saved place',
    () async {
      final r = _Rig(path)..failNext = 1;
      await r.c.start(600);
      expect(r.c.fatalError, isTrue);
      expect(r.local, [(path, 600.0)]);

      await r.c.retry();
      expect(r.c.fatalError, isFalse);
      expect(r.local, [(path, 600.0), (path, 600.0)]);
      expect(r.direct, isEmpty);
      expect(r.transcode.starts, 0);
    },
  );

  test(
    'retry after a failure partway through resumes where the viewer was',
    () async {
      final r = _Rig(path);
      await r.c.start(100);
      r.c.debugVideoValue = VideoPlayerValue(
        duration: const Duration(seconds: 1440),
        position: const Duration(seconds: 750),
      );
      r.c.handlePlayerEvent(BetterPlayerEvent(BetterPlayerEventType.exception));
      expect(r.c.fatalError, isTrue);

      await r.c.retry();
      expect(r.local.last, (path, 750.0));
      expect(r.direct, isEmpty);
      expect(r.transcode.starts, 0);
    },
  );

  test(
    'a missing stowed file shows the stowed-copy error, not a stream',
    () async {
      final r = _Rig(path);
      await r.c.start(300);
      File(path).deleteSync();
      r.c.debugOpenLocal = null;
      r.c.handlePlayerEvent(BetterPlayerEvent(BetterPlayerEventType.exception));

      await r.c.retry();
      expect(r.c.fatalError, isTrue);
      expect(r.c.errorMessage, contains('stowed copy'));
      expect(r.direct, isEmpty);
      expect(r.transcode.starts, 0);
    },
  );
}
