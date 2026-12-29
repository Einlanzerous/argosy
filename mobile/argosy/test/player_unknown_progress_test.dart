import 'dart:async';
import 'dart:io';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/features/player/player_providers.dart';
import 'package:argosy/features/player/player_screen.dart';
import 'package:argosy/features/player/tv/tv_player_screen.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy/features/stow/stow_store.dart';
import 'package:argosy/platform/device_capabilities.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// ARGY-334: when the saved position cannot be READ, the player must not treat
/// that as "no history" and start at 0:00 (the progress report would then
/// overwrite the viewer's real place). The setup fails instead, so the screen
/// shows its existing error state with Retry, and a Retry reads it again.
const _itemId = 'item-1';

/// What one getProgress call does.
typedef _Step = Future<PlayState?> Function();

class _ScriptedLibraryApi extends LibraryApi {
  _ScriptedLibraryApi(this.steps) : super(ApiClient());

  /// One entry per call; the last repeats.
  final List<_Step> steps;
  int progressCalls = 0;
  int itemFailures = 0;
  int playbackFailures = 0;
  int itemCalls = 0;
  int writes = 0;

  @override
  Future<MediaItemDetail?> getMediaItem(
    String itemId, {
    Future<void>? abortTrigger,
  }) async {
    itemCalls++;
    if (itemFailures > 0) {
      itemFailures--;
      throw ApiException(503, 'busy');
    }
    return MediaItemDetail(
    id: itemId,
    kind: 'movie',
    title: 'Test Film',
    filePath: 'movies/Test Film (2026).mkv',
    durationSeconds: 7200,
    reviewRequired: false,
  );
  }

  @override
  Future<PlaybackInfo?> getPlaybackInfo(
    String itemId, {
    Future<void>? abortTrigger,
  }) async {
    if (playbackFailures > 0) {
      playbackFailures--;
      throw ApiException(503, 'busy');
    }
    return PlaybackInfo(
      directPlay: false,
      method: PlaybackInfoMethodEnum.transcode,
      container: 'matroska,webm',
    );
  }

  @override
  Future<PlayState?> getProgress(
    String itemId, {
    Future<void>? abortTrigger,
  }) {
    final step = steps[progressCalls < steps.length ? progressCalls : steps.length - 1];
    progressCalls++;
    return step();
  }

  @override
  Future<PlayState?> reportProgress(
    String itemId,
    ProgressUpdate progressUpdate, {
    Future<void>? abortTrigger,
  }) async {
    writes++;
    return null;
  }

  @override
  Future<List<SubtitleTrack>?> listSubtitles(
    String itemId, {
    Future<void>? abortTrigger,
  }) async => const [];
}

class _FakeAuthApi extends AuthApi {
  _FakeAuthApi() : super(ApiClient());

  @override
  Future<DevicePreferences?> getDevicePreferences({
    Future<void>? abortTrigger,
  }) async => null;
}

_Step _fail(int code) =>
    () async => throw ApiException(code, 'boom');
// The generated client's shape for a dead link: code 400, the cause inside.
_Step _transport(int code) => () async => throw ApiException.withInner(
  code,
  'Socket operation failed',
  const SocketException('unreachable'),
  StackTrace.empty,
);
_Step _drop() => () async => throw const SocketException('unreachable');
_Step _hang() => () => Completer<PlayState?>().future;
_Step _ok(double pos) =>
    () async => PlayState(positionSeconds: pos, watched: false);
_Step _none() => () async => null;

const _fast = ProgressReadPolicy(
  attemptTimeout: Duration(milliseconds: 40),
  retryDelay: Duration(milliseconds: 1),
);

void main() {
  late Directory tempDir;
  late ProviderContainer container;
  late _ScriptedLibraryApi lib;

  Future<void> setUpWith(List<_Step> steps) async {
    tempDir = await Directory.systemTemp.createTemp('argosy-unknown-progress');
    lib = _ScriptedLibraryApi(steps);
    container = ProviderContainer(
      overrides: [
        libraryApiProvider.overrideWithValue(lib),
        authApiProvider.overrideWithValue(_FakeAuthApi()),
        stowStoreProvider.overrideWithValue(StowStore(root: tempDir)),
        progressReadPolicyProvider.overrideWithValue(_fast),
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
    await tempDir.delete(recursive: true);
  });

  const key = (itemId: _itemId, needsProgress: true);

  test('only the progress request failing fails the setup, no 0:00 start',
      () async {
    await setUpWith([_fail(500)]);
    await expectLater(
      container.read(playerSetupProvider(key).future),
      throwsA(isA<ApiFailure>()),
    );
    expect(lib.progressCalls, 2, reason: 'one brief retry, no more');
    expect(lib.writes, 0);
  });

  test('a dropped connection is a failure too', () async {
    await setUpWith([_drop()]);
    await expectLater(
      container.read(playerSetupProvider(key).future),
      throwsA(isA<ApiFailure>()),
    );
  });

  test('a transport failure wearing a 404 is not "nothing saved"', () async {
    await setUpWith([_transport(404)]);
    await expectLater(
      container.read(playerSetupProvider(key).future),
      throwsA(isA<ApiFailure>()),
    );
    expect(lib.progressCalls, 2);
  });

  test('a transport failure wearing a 403 is retried, not treated as refusal',
      () async {
    await setUpWith([_transport(403), _ok(99)]);
    final setup = await container.read(playerSetupProvider(key).future);
    expect(setup.progress?.positionSeconds, 99);
  });

  test('with a live listener, one failed setup is an error and not retrying',
      () async {
    // The screen holds a listener. Riverpod's default retry would re-run the
    // provider (200 ms, then doubling) and keep the state at loading.
    await setUpWith([_fail(500)]);
    final provider = playerSetupProvider(key);
    final sub = container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    await expectLater(container.read(provider.future), throwsA(isA<ApiFailure>()));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(container.read(provider).hasError, isTrue);
    expect(container.read(provider).isLoading, isFalse);
    expect(lib.progressCalls, 2, reason: 'the read policy, not Riverpod');
  });

  test('with a live listener, a 403 is read once', () async {
    await setUpWith([_fail(403)]);
    final provider = playerSetupProvider(key);
    final sub = container.listen(provider, (_, _) {});
    addTearDown(sub.close);
    await expectLater(container.read(provider.future), throwsA(isA<ApiFailure>()));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(lib.progressCalls, 1);
    expect(container.read(provider).isLoading, isFalse);
  });

  test('one brief failure of the item or playback read is absorbed', () async {
    await setUpWith([_ok(10)]);
    lib.itemFailures = 1;
    lib.playbackFailures = 1;
    final setup = await container.read(playerSetupProvider(key).future);
    expect(setup.item.id, _itemId);
    expect(setup.progress?.positionSeconds, 10);
    expect(lib.itemCalls, 2);
  });

  test('a request that hangs fails after the limit instead of waiting forever',
      () async {
    await setUpWith([_hang()]);
    await expectLater(
      container.read(playerSetupProvider(key).future).timeout(
        const Duration(seconds: 2),
      ),
      throwsA(isA<ApiFailure>()),
    );
    expect(lib.progressCalls, 2);
  });

  test('one transient failure is absorbed by the brief retry', () async {
    await setUpWith([_fail(503), _ok(1234)]);
    final setup = await container.read(playerSetupProvider(key).future);
    expect(setup.progress?.positionSeconds, 1234);
    expect(lib.progressCalls, 2);
  });

  test('Retry reads the position again and resumes at the right place',
      () async {
    await setUpWith([_fail(500), _fail(500), _ok(1234)]);
    await expectLater(
      container.read(playerSetupProvider(key).future),
      throwsA(isA<ApiFailure>()),
    );
    expect(lib.writes, 0, reason: 'nothing written between failure and retry');

    // What the screen's Retry button does.
    container.invalidate(playerSetupProvider(key));
    final setup = await container.read(playerSetupProvider(key).future);
    expect(setup.progress?.positionSeconds, 1234);
    expect(lib.progressCalls, 3);
    expect(lib.writes, 0);
  });

  test('a title with no history still starts normally', () async {
    await setUpWith([_none()]);
    final setup = await container.read(playerSetupProvider(key).future);
    expect(setup.progress, isNull);
    expect(setup.item.id, _itemId);
  });

  test('404 is the server saying there is nothing saved', () async {
    await setUpWith([_fail(404)]);
    final setup = await container.read(playerSetupProvider(key).future);
    expect(setup.progress, isNull);
    expect(lib.progressCalls, 1);
  });

  test('401 and 403 are failures and are not retried', () async {
    await setUpWith([_fail(403)]);
    await expectLater(
      container.read(playerSetupProvider(key).future),
      throwsA(isA<ApiFailure>()),
    );
    expect(lib.progressCalls, 1);
  });

  test('start over never reads the saved position', () async {
    await setUpWith([_fail(500)]);
    final setup = await container.read(
      playerSetupProvider((itemId: _itemId, needsProgress: false)).future,
    );
    expect(setup.progress, isNull);
    expect(lib.progressCalls, 0);
  });

  group('screens show the existing error state with Retry', () {
    Future<void> pumpScreen(
      WidgetTester tester,
      Widget screen,
      bool needsProgress,
    ) async {
      // The setup's file IO and retry timers need real async, which
      // testWidgets' fake zone doesn't give: settle the provider first, the
      // screen then reads the failed value.
      final provider = playerSetupProvider((
        itemId: _itemId,
        needsProgress: needsProgress,
      ));
      late ProviderSubscription<Object?> sub;
      await tester.runAsync(() async {
        sub = container.listen(provider, (_, _) {});
        await container.read(provider.future).then<void>((_) {}, onError: (_) {});
      });
      addTearDown(sub.close);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(home: screen),
        ),
      );
      await tester.pump();
    }

    testWidgets('phone, Continue', (tester) async {
      await tester.runAsync(() => setUpWith([_fail(500)]));
      await pumpScreen(
        tester,
        const PlayerScreen(itemId: _itemId, resume: true),
        true,
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(lib.writes, 0);
    });

    testWidgets('phone, bare open', (tester) async {
      await tester.runAsync(() => setUpWith([_fail(500)]));
      await pumpScreen(tester, const PlayerScreen(itemId: _itemId), true);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('TV, Continue', (tester) async {
      await tester.runAsync(() => setUpWith([_fail(500)]));
      await pumpScreen(
        tester,
        const TvPlayerScreen(itemId: _itemId, resume: true),
        true,
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(lib.writes, 0);
    });
  });
}
