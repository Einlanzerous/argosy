// A film page keeps its saved position when only that call fails (ARGY-349),
// and never carries it across a profile switch.

import 'dart:io';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/features/auth/profile_scope.dart';
import 'package:argosy/features/detail/detail_providers.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _detail = MediaItemDetail(
  id: 'm1',
  kind: 'movie',
  title: 'Film',
  filePath: 'f.mkv',
  reviewRequired: false,
);

class _Api extends LibraryApi {
  _Api() : super(ApiClient());
  PlayState? progress = PlayState(
    positionSeconds: 600,
    durationSeconds: 6000,
    watched: false,
  );
  Object? progressError;

  @override
  Future<MediaItemDetail?> getMediaItem(
    String id, {
    Future<void>? abortTrigger,
  }) async => _detail;

  @override
  Future<PlayState?> getProgress(
    String itemId, {
    Future<void>? abortTrigger,
  }) async {
    final e = progressError;
    if (e != null) throw e;
    return progress;
  }
}

void main() {
  late _Api api;
  late ProviderContainer c;

  setUp(() {
    api = _Api();
    c = ProviderContainer(
      overrides: [libraryApiProvider.overrideWithValue(api)],
    );
    addTearDown(c.dispose);
  });

  Future<PlayState?> reload() async {
    c.invalidate(movieDetailProvider('m1'));
    return (await c.read(movieDetailProvider('m1').future)).progress;
  }

  test('a dropped progress call keeps Resume', () async {
    expect((await reload())?.positionSeconds, 600);
    api.progressError = const SocketException('down');
    expect((await reload())?.positionSeconds, 600);
    api.progressError = ApiException(503, 'down');
    expect((await reload())?.positionSeconds, 600);
  });

  test('the server saying there is none, or a refusal, clears it', () async {
    await reload();
    api.progressError = ApiException(404, 'none');
    expect(await reload(), isNull);
    // And it stays cleared: a later dropped call has nothing to keep.
    api.progressError = const SocketException('down');
    expect(await reload(), isNull);
  });

  test('success with no history clears what was known', () async {
    await reload();
    api.progress = null;
    expect(await reload(), isNull);
    api.progressError = const SocketException('down');
    expect(await reload(), isNull);
  });

  test('never across a profile switch', () async {
    await reload();
    c.read(profileEpochProvider.notifier).bump();
    api.progressError = const SocketException('down');
    expect(await reload(), isNull);
  });

  test('a first load that cannot read progress shows none', () async {
    api.progressError = const SocketException('down');
    expect(await reload(), isNull);
  });
}
