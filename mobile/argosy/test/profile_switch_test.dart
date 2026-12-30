// After a profile switch nothing of the previous profile may be on screen or
// tappable (ARGY-342): not while the new profile's Home is loading, not while a
// failed load is being retried, and not for a request that was already in flight
// when the switch happened. A same-profile refresh keeps its page (ARGY-291).

import 'dart:async';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/token_store.dart';
import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy/features/auth/profile_scope.dart';
import 'package:argosy/features/browse/media_card.dart';
import 'package:argosy/features/detail/detail_providers.dart';
import 'package:argosy/features/detail/movie_detail_screen.dart';
import 'package:argosy/features/detail/tv/tv_movie_screen.dart';
import 'package:argosy/features/home/home_providers.dart';
import 'package:argosy/features/home/home_screen.dart';
import 'package:argosy/features/home/tv/tv_home_screen.dart';
import 'package:argosy/theme/argosy_theme.dart';
import 'package:argosy/widgets/async_view.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

HomeData _home(String who) => HomeData(
  hero: HomeHero(
    eyebrow: 'Continue watching',
    title: '$who hero',
    kind: MediaKind.series,
    detailId: 'series-$who',
    playableId: 'episode-$who',
    percent: 0.4,
  ),
  continueRow: [
    ContinueEntry(
      id: 'c-$who',
      kind: MediaKind.movie,
      title: '$who film',
      progress: 0.5,
      remainingLabel: '12m left',
    ),
  ],
);

/// What the overridden Home provider answers on each (re)build. A load takes the
/// next [gates] entry if there is one, so a test can hold a request open.
class _Server {
  String who = 'Alice';
  bool fail = false;
  final gates = <Completer<void>>[];

  Future<HomeData> load() async {
    final answerAs = who; // what the server saw when the request arrived
    if (gates.isNotEmpty) await gates.removeAt(0).future;
    if (fail) throw const ApiFailure('offline');
    return _home(answerAs);
  }
}

class _FakeAuthApi extends AuthApi {
  _FakeAuthApi() : super(ApiClient());

  @override
  Future<Session?> switchDeviceProfile(
    DeviceSwitchRequest deviceSwitchRequest, {
    Future<void>? abortTrigger,
  }) async => null;
}

/// No platform storage in tests; the token just lives in memory.
class _MemoryTokenStore extends TokenStore {
  _MemoryTokenStore() : super(const FlutterSecureStorage());

  String? _t;

  @override
  String? get token => _t;

  @override
  Future<void> load() async {}

  @override
  Future<void> setToken(String? token) async => _t = token;

  @override
  Future<void> clearToken() async => _t = null;

  String? _p;

  @override
  String? get profileId => _p;

  @override
  Future<void> setProfileId(String? id) async {
    if (id == _p) return;
    _p = id;
    profileGeneration++;
  }
}

class _Rig {
  _Rig(this.server, this.container);
  final _Server server;
  final ProviderContainer container;

  /// The household switches profile: the server now answers as Bob.
  Future<void> switchToBob() async {
    server.who = 'Bob';
    await container
        .read(authControllerProvider.notifier)
        .switchProfile(userId: 'bob');
    // What the Settings picker did on its own before switchProfile reset things
    // itself; harmless to repeat, and it keeps these tests honest about the old
    // behaviour.
    container.invalidate(homeDataProvider);
  }
}

Future<_Rig> _pump(
  WidgetTester tester,
  Widget screen, {
  bool defaultRetry = false,
}) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final server = _Server();
  await tester.pumpWidget(
    ProviderScope(
      // The app-wide retry policy is ARGY-232's; most tests turn it off, one
      // keeps Riverpod's default to see what shows while it retries.
      retry: defaultRetry ? null : (_, _) => null,
      overrides: [
        tokenStoreProvider.overrideWithValue(_MemoryTokenStore()),
        authApiProvider.overrideWithValue(_FakeAuthApi()),
        homeDataProvider.overrideWith((ref) => server.load()),
      ],
      child: MaterialApp(theme: buildArgosyTheme(), home: screen),
    ),
  );
  await tester.pump();
  await tester.pump();
  final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  return _Rig(server, container);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

void _noAlice() {
  expect(find.textContaining('Alice'), findsNothing);
}

void main() {
  final screens = <String, Widget Function()>{
    'phone': () => const HomeScreen(),
    'TV': () => const TvHomeScreen(),
  };

  for (final MapEntry(key: name, value: make) in screens.entries) {
    group('$name Home', () {
      testWidgets('switch with the new load pending shows no old row', (
        tester,
      ) async {
        final rig = await _pump(tester, make());
        expect(find.text('Alice hero'), findsOneWidget);

        final gate = Completer<void>();
        rig.server.gates.add(gate);
        await rig.switchToBob();
        await _settle(tester);

        _noAlice();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        gate.complete();
        await _settle(tester);
        expect(find.text('Bob hero'), findsOneWidget);
        _noAlice();
      });

      testWidgets('switch with the new load failing shows the error panel', (
        tester,
      ) async {
        final rig = await _pump(tester, make());
        expect(find.text('Alice hero'), findsOneWidget);

        rig.server.fail = true;
        await rig.switchToBob();
        await _settle(tester);

        _noAlice();
        expect(find.text('offline'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);

        // Retry works, and what arrives is the new profile's.
        rig.server.fail = false;
        await tester.tap(find.text('Retry'));
        await _settle(tester);
        expect(find.text('Bob hero'), findsOneWidget);
        _noAlice();
      });

      testWidgets('no old row while Riverpod retries the failed load', (
        tester,
      ) async {
        final rig = await _pump(tester, make(), defaultRetry: true);
        expect(find.text('Alice hero'), findsOneWidget);

        rig.server.fail = true;
        await rig.switchToBob();
        // The default policy retries up to 10 times over ~38 s.
        for (var i = 0; i < 90; i++) {
          await tester.pump(const Duration(milliseconds: 500));
          _noAlice();
        }
        expect(find.text('offline'), findsOneWidget);
      });

      testWidgets('a request already in flight at the switch cannot land', (
        tester,
      ) async {
        final server = _Server();
        final stale = Completer<void>();
        server.gates.add(stale); // the very first load hangs
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            retry: (_, _) => null,
            overrides: [
              tokenStoreProvider.overrideWithValue(_MemoryTokenStore()),
        authApiProvider.overrideWithValue(_FakeAuthApi()),
              homeDataProvider.overrideWith((ref) => server.load()),
            ],
            child: MaterialApp(theme: buildArgosyTheme(), home: make()),
          ),
        );
        await _settle(tester);
        final rig = _Rig(
          server,
          ProviderScope.containerOf(tester.element(find.byType(MaterialApp))),
        );

        await rig.switchToBob(); // Bob's load is held open too
        final bobs = Completer<void>();
        server.gates.add(bobs);
        await _settle(tester);

        stale.complete(); // Alice's answer limps in after the switch
        await _settle(tester);
        _noAlice();

        bobs.complete();
        await _settle(tester);
        expect(find.text('Bob hero'), findsOneWidget);
      });

      testWidgets('a failed refresh within one profile keeps the page', (
        tester,
      ) async {
        final rig = await _pump(tester, make());
        expect(find.text('Alice hero'), findsOneWidget);

        rig.server.fail = true;
        rig.container.invalidate(homeDataProvider);
        await _settle(tester);

        expect(find.text('Alice hero'), findsOneWidget);
        expect(find.text('offline'), findsNothing);
      });

      testWidgets('after the new load lands, a failed refresh keeps Bob', (
        tester,
      ) async {
        final rig = await _pump(tester, make());
        await rig.switchToBob();
        await _settle(tester);
        expect(find.text('Bob hero'), findsOneWidget);

        rig.server.fail = true;
        rig.container.invalidate(homeDataProvider);
        await _settle(tester);
        expect(find.text('Bob hero'), findsOneWidget);
      });

      testWidgets('sign-out then re-pairing as another profile drops old rows', (
        tester,
      ) async {
        final rig = await _pump(tester, make());
        expect(find.text('Alice hero'), findsOneWidget);

        rig.server.fail = true;
        rig.server.who = 'Bob';
        await rig.container.read(authControllerProvider.notifier).adoptToken('t');
        await _settle(tester);
        _noAlice();
        expect(find.text('offline'), findsOneWidget);
      });
    });
  }

  // A detail screen left open under Settings is as exposed as Home: it shows
  // this profile's progress and Resume point.
  final details = <String, Widget Function()>{
    'phone movie': () => const MovieDetailScreen(itemId: 'm1'),
    'TV movie': () => const TvMovieScreen(itemId: 'm1'),
  };
  for (final MapEntry(key: name, value: make) in details.entries) {
    for (final fail in [false, true]) {
      testWidgets(
        '$name detail: switch with the reload ${fail ? 'failing' : 'pending'} '
        'shows no old data',
        (tester) async {
          tester.view.physicalSize = const Size(1920, 1080);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          var who = 'Alice';
          var failing = false;
          final gate = Completer<void>();
          var hold = false;
          await tester.pumpWidget(
            ProviderScope(
              retry: (_, _) => null,
              overrides: [
                tokenStoreProvider.overrideWithValue(_MemoryTokenStore()),
                authApiProvider.overrideWithValue(_FakeAuthApi()),
                movieDetailProvider('m1').overrideWith((ref) async {
                  final as = who;
                  if (hold) await gate.future;
                  if (failing) throw const ApiFailure('offline');
                  return (
                    detail: MediaItemDetail(
                      id: 'm1',
                      kind: 'movie',
                      title: '$as film',
                      filePath: 'films/x.mkv',
                      reviewRequired: false,
                    ),
                    progress: PlayState(
                      positionSeconds: 600,
                      durationSeconds: 6000,
                      watched: false,
                    ),
                  );
                }),
              ],
              child: MaterialApp(theme: buildArgosyTheme(), home: make()),
            ),
          );
          await _settle(tester);
          expect(find.text('Alice film'), findsWidgets);

          who = 'Bob';
          hold = !fail;
          failing = fail;
          final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
          await c.read(authControllerProvider.notifier).switchProfile(userId: 'bob');
          await _settle(tester);
          _noAlice();
          expect(find.text(fail ? 'offline' : 'Bob film'), fail ? findsOneWidget : findsNothing);

          if (!fail) {
            hold = false;
            gate.complete();
            await _settle(tester);
            expect(find.text('Bob film'), findsWidgets);
            _noAlice();
          }
        },
      );
    }
  }

  // In the app Home and any open detail page sit under Settings on the root
  // navigator, so the real switch happens while they are covered. Riverpod
  // pauses a consumer's subscriptions while its TickerMode is off, so the data
  // watch and AsyncView's epoch watch both catch up only when Settings closes.
  final covered = <String, Widget Function()>{
    'phone Home': () => const HomeScreen(),
    'TV Home': () => const TvHomeScreen(),
  };
  for (final MapEntry(key: name, value: make) in covered.entries) {
    for (final mode in ['pending', 'failing', 'finished']) {
      for (final viaSignOut in [false, true]) {
        testWidgets(
          '$name covered by an opaque route: '
          '${viaSignOut ? 'sign-out and re-pair' : 'switch'}, reload $mode, '
          'no old row from the pop on',
          (tester) async {
            tester.view.physicalSize = const Size(1920, 1080);
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.reset);
            final server = _Server();
            final navKey = GlobalKey<NavigatorState>();
            await tester.pumpWidget(
              ProviderScope(
                retry: (_, _) => null,
                overrides: [
                  tokenStoreProvider.overrideWithValue(_MemoryTokenStore()),
                  authApiProvider.overrideWithValue(_FakeAuthApi()),
                  homeDataProvider.overrideWith((ref) => server.load()),
                ],
                child: MaterialApp(
                  navigatorKey: navKey,
                  theme: buildArgosyTheme(),
                  home: make(),
                ),
              ),
            );
            await _settle(tester);
            expect(find.text('Alice hero'), findsOneWidget);
            final c = ProviderScope.containerOf(
              tester.element(find.byType(MaterialApp)),
            );

            // Settings, opaque, transition finished: Home is now offstage.
            unawaited(
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('Settings')),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('Settings'), findsOneWidget);

            final gate = Completer<void>();
            if (mode == 'pending') server.gates.add(gate);
            server.fail = mode == 'failing';
            server.who = 'Bob';
            final auth = c.read(authControllerProvider.notifier);
            if (viaSignOut) {
              await auth.signOut();
              await auth.adoptToken('t');
            } else {
              await auth.switchProfile(userId: 'bob');
            }
            if (mode == 'finished') {
              // Something reads Home while it is covered (a Beacon refresh, a
              // listener) and the new load completes before the pop.
              c.listen(homeDataProvider, (_, _) {});
              await tester.pump();
              await tester.pump();
            }

            navKey.currentState!.pop();
            // Every frame of the pop transition and after.
            for (var i = 0; i < 40; i++) {
              await tester.pump(const Duration(milliseconds: 16));
              _noAlice();
            }
            if (mode == 'pending') {
              expect(find.byType(CircularProgressIndicator), findsOneWidget);
              gate.complete();
              await _settle(tester);
              expect(find.text('Bob hero'), findsOneWidget);
            } else if (mode == 'failing') {
              expect(find.text('offline'), findsOneWidget);
            } else {
              expect(find.text('Bob hero'), findsOneWidget);
            }
            _noAlice();
          },
        );
      }
    }
  }

  for (final fail in [false, true]) {
    testWidgets(
      'phone movie detail covered by an opaque route: switch, reload '
      '${fail ? 'failing' : 'pending'}, no old data from the pop on',
      (tester) async {
        var who = 'Alice';
        var failing = false;
        final gate = Completer<void>();
        var hold = false;
        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            retry: (_, _) => null,
            overrides: [
              tokenStoreProvider.overrideWithValue(_MemoryTokenStore()),
              authApiProvider.overrideWithValue(_FakeAuthApi()),
              movieDetailProvider('m1').overrideWith((ref) async {
                final as = who;
                if (hold) await gate.future;
                if (failing) throw const ApiFailure('offline');
                return (
                  detail: MediaItemDetail(
                    id: 'm1',
                    kind: 'movie',
                    title: '$as film',
                    filePath: 'films/x.mkv',
                    reviewRequired: false,
                  ),
                  progress: PlayState(
                    positionSeconds: 600,
                    durationSeconds: 6000,
                    watched: false,
                  ),
                );
              }),
            ],
            child: MaterialApp(
              navigatorKey: navKey,
              theme: buildArgosyTheme(),
              home: const MovieDetailScreen(itemId: 'm1'),
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('Alice film'), findsWidgets);
        final c = ProviderScope.containerOf(
          tester.element(find.byType(MaterialApp)),
        );
        unawaited(
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Settings')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        who = 'Bob';
        hold = !fail;
        failing = fail;
        await c
            .read(authControllerProvider.notifier)
            .switchProfile(userId: 'bob');
        navKey.currentState!.pop();
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          _noAlice();
        }
        if (fail) {
          expect(find.text('offline'), findsOneWidget);
        } else {
          gate.complete();
          await _settle(tester);
          expect(find.text('Bob film'), findsWidgets);
        }
        _noAlice();
      },
    );
  }

  // AsyncView on its own: the epoch moves but the value it is handed does not
  // (its parent has not rebuilt yet). The old data must not be shown as current.
  testWidgets('AsyncView: an epoch bump without a new value hides old data', (
    tester,
  ) async {
    const old = AsyncData<String>('Alice rows');
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: AsyncView<String>(
            value: old,
            keepStale: true,
            builder: Text.new,
          ),
        ),
      ),
    );
    expect(find.text('Alice rows'), findsOneWidget);
    final c = ProviderScope.containerOf(tester.element(find.byType(AsyncView<String>)));
    c.read(profileEpochProvider.notifier).bump();
    await tester.pump();
    expect(find.text('Alice rows'), findsNothing);
  });
}
