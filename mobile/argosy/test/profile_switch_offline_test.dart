// ARGY-342 and ARGY-343 together: watch offline as Alice, switch to Bob while
// Bob's Home fails to load. Home shows nothing of Alice, nothing of Alice's is
// sent as Bob, and switching back to Alice sends it.

import 'dart:io';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/token_store.dart';
import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy/features/auth/profile_sync.dart';
import 'package:argosy/features/browse/media_card.dart';
import 'package:argosy/features/home/home_providers.dart';
import 'package:argosy/features/home/home_screen.dart';
import 'package:argosy/features/home/tv/tv_home_screen.dart';
import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy/theme/argosy_theme.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends TokenStore {
  _Store() : super(const FlutterSecureStorage());
  // No token, so the controller's startup drain (which would run real file I/O
  // outside runAsync) does not start; the checks compare null with null.
  String? _t;
  String? _p = 'alice';

  @override
  String? get token => _t;
  @override
  String? get profileId => _p;
  @override
  Future<void> load() async {}
  @override
  Future<void> setToken(String? token) async => _t = token;
  @override
  Future<void> clearToken() async => _t = null;
  @override
  Future<void> setProfileId(String? id) async {
    if (id == _p) return;
    _p = id;
    profileGeneration++;
  }
}

/// The server's idea of who this device is.
class _Auth extends AuthApi {
  _Auth() : super(ApiClient());
  String active = 'alice';

  @override
  Future<Session?> getCurrentSession({Future<void>? abortTrigger}) async =>
      Session(
        accountId: 'acc',
        userId: active,
        deviceId: 'dev',
        role: Role.viewer,
        isOwner: false,
      );

  @override
  Future<Session?> switchDeviceProfile(
    DeviceSwitchRequest deviceSwitchRequest, {
    Future<void>? abortTrigger,
  }) async {
    active = deviceSwitchRequest.userId;
    return getCurrentSession();
  }
}

class _Library extends LibraryApi {
  _Library() : super(ApiClient());
  final reported = <(String, double)>[];

  @override
  Future<PlayState?> reportProgress(
    String itemId,
    ProgressUpdate progressUpdate, {
    Future<void>? abortTrigger,
  }) async {
    reported.add((itemId, progressUpdate.positionSeconds.toDouble()));
    return null;
  }
}

HomeData _home(String who) => HomeData(
  hero: HomeHero(
    eyebrow: 'Continue watching',
    title: '$who hero',
    kind: MediaKind.series,
    detailId: 's-$who',
    playableId: 'e-$who',
    percent: 0.4,
  ),
  continueRow: [
    ContinueEntry(
      id: 'c-$who',
      kind: MediaKind.movie,
      title: '$who film',
      progress: 0.5,
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final screens = <String, Widget Function()>{
    'phone': () => const HomeScreen(),
    'TV': () => const TvHomeScreen(),
  };
  for (final MapEntry(key: name, value: make) in screens.entries) {
    testWidgets('$name: offline as Alice, switch to Bob with Home failing', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('argosy-both-test'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = _Store();
      final auth = _Auth();
      final library = _Library();
      var failing = false;
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            tokenStoreProvider.overrideWithValue(store),
            authApiProvider.overrideWithValue(auth),
            libraryApiProvider.overrideWithValue(library),
            // The production wiring (see offlineProgressQueueProvider), on a
            // file in a temp dir instead of the app's support directory.
            offlineProgressQueueProvider.overrideWith(
              (ref) => OfflineProgressQueue(
                file: File('${dir.path}/queue.json'),
                ownerOf: () => ref.read(tokenStoreProvider).profileId,
                activeProfile: () => fetchAndStoreProfile(ref),
              ),
            ),
            homeDataProvider.overrideWith((ref) async {
              final who = auth.active;
              if (failing) throw const ApiFailure('offline');
              return _home(who == 'alice' ? 'Alice' : 'Bob');
            }),
          ],
          child: MaterialApp(theme: buildArgosyTheme(), home: make()),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Alice hero'), findsOneWidget);
      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      // Built inside runAsync: its internal futures must belong to the real
      // zone, or the file work never completes under the test's fake clock.
      final queue = (await tester.runAsync(
        () async => c.read(offlineProgressQueueProvider),
      ))!;
      final ctl = c.read(authControllerProvider.notifier);

      await tester.runAsync(
        () => queue.enqueue(itemId: 'film', positionSeconds: 600),
      );

      failing = true;
      await ctl.switchProfile(userId: 'bob');
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Alice'), findsNothing);
      expect(find.text('offline'), findsOneWidget);

      expect(await tester.runAsync(() => queue.flush(library)), 0);
      expect(library.reported, isEmpty);
      expect(await tester.runAsync(queue.pendingCount), 1);

      // Back to Alice: her position is sent, and her Home returns.
      failing = false;
      await ctl.switchProfile(userId: 'alice');
      await tester.pump();
      await tester.pump();
      expect(find.text('Alice hero'), findsOneWidget);
      expect(await tester.runAsync(() => queue.flush(library)), 1);
      expect(library.reported, [('film', 600.0)]);
    });
  }
}
