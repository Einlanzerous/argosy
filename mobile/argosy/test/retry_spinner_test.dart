// What a tap on Retry shows, and what the four screens no longer do on their own
// (ARGY-351). With Riverpod's hidden retry off on Home, the film and series pages
// and Library, the panel and Retry are up at the first failure, and a tap on
// Retry shows the spinner until that attempt ends. Phone and TV, real providers
// over fake APIs, the app's own retry policy (no `retry:` override).

import 'dart:async';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/features/auth/profile_scope.dart';
import 'package:argosy/features/browse/browse_repository.dart';
import 'package:argosy/features/browse/media_card.dart';
import 'package:argosy/features/home/home_providers.dart';
import 'package:argosy/features/home/home_screen.dart';
import 'package:argosy/features/home/tv/tv_home_screen.dart';
import 'package:argosy/features/library/browse_filter.dart';
import 'package:argosy/features/library/library_controller.dart';
import 'package:argosy/features/library/library_screen.dart';
import 'package:argosy/features/library/tv/tv_library_screen.dart';
import 'package:argosy/features/search/search_screen.dart';
import 'package:argosy/theme/argosy_theme.dart';
import 'package:argosy/theme/argosy_theme_tv.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

enum _Mode { ok, fail, hang }

/// Answers each call by [mode]; a hung call completes only when released.
class _Gate {
  _Mode mode = _Mode.ok;
  int calls = 0;
  final held = <Completer<void>>[];

  Future<void> pass() async {
    calls++;
    switch (mode) {
      case _Mode.ok:
        return;
      case _Mode.fail:
        throw ApiException(500, 'boom');
      case _Mode.hang:
        final c = Completer<void>();
        held.add(c);
        await c.future;
    }
  }

  /// Ends every hung call with a failure.
  void failHeld() {
    mode = _Mode.fail;
    for (final c in held) {
      c.completeError(ApiException(500, 'boom'));
    }
    held.clear();
  }
}

class _HomeApi extends LibraryApi {
  _HomeApi(this.gate) : super(ApiClient());
  final _Gate gate;

  @override
  Future<List<ContinueItem>?> listContinue({Future<void>? abortTrigger}) async {
    await gate.pass();
    return const [];
  }

  @override
  Future<List<OnDeckItem>?> listOnDeck({
    int? limit,
    Future<void>? abortTrigger,
  }) async => const [];

  @override
  Future<List<MediaItemSummary>?> listRecent({
    int? limit,
    Future<void>? abortTrigger,
  }) async => [MediaItemSummary(id: 'm1', kind: 'movie', title: 'Fresh Film')];

  @override
  Future<List<Vault>?> listVaults({Future<void>? abortTrigger}) async =>
      const [];

  @override
  Future<List<Facet>?> listFacets({
    int? limit,
    Future<void>? abortTrigger,
  }) async => const [];
}

class _AuthApi extends AuthApi {
  _AuthApi() : super(ApiClient());
  @override
  Future<UserPreferences?> getUserPreferences({
    Future<void>? abortTrigger,
  }) async => null;
}

/// Browse answers by the gate; the grid is named after the filter.
class _Browse extends BrowseRepository {
  _Browse(this.gate) : super(LibraryApi(ApiClient()));
  final _Gate gate;
  final callsByYear = <int?, int>{};
  final queries = <String>[];

  @override
  Future<List<MediaCard>> browse(BrowseFilter filter) async {
    callsByYear.update(filter.yearFrom, (n) => n + 1, ifAbsent: () => 1);
    await gate.pass();
    return [
      MediaCard(
        id: 'x',
        kind: MediaKind.movie,
        title: filter.yearFrom == null ? 'Old Grid' : 'New Grid',
      ),
    ];
  }

  @override
  Future<SearchResults> search(String query, {int limit = 20}) async {
    queries.add(query);
    await gate.pass();
    return SearchResults();
  }
}

bool get _spinner =>
    find.byType(CircularProgressIndicator).evaluate().isNotEmpty;

final _refProvider = Provider<Ref>((ref) => ref);

class _Rig {
  _Rig(this.container, this.home, this.browse);
  final ProviderContainer container;
  final _Gate home;
  final _Browse browse;
}

Future<_Rig> _pump(
  WidgetTester tester,
  Widget screen, {
  required bool tv,
  _Mode homeMode = _Mode.ok,
  _Mode browseMode = _Mode.ok,
}) async {
  tester.view.physicalSize = tv ? const Size(1920, 1080) : const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final homeGate = _Gate()..mode = homeMode;
  final browseGate = _Gate()..mode = browseMode;
  final browse = _Browse(browseGate);
  await tester.pumpWidget(
    ProviderScope(
      // No `retry:` here: the providers carry the app's own policy.
      overrides: [
        libraryApiProvider.overrideWithValue(_HomeApi(homeGate)),
        authApiProvider.overrideWithValue(_AuthApi()),
        browseRepositoryProvider.overrideWithValue(browse),
        libraryFacetsProvider.overrideWith((ref) async => const <Facet>[]),
      ],
      child: MaterialApp(
        theme: tv ? buildArgosyThemeTv() : buildArgosyTheme(),
        home: screen,
      ),
    ),
  );
  await tester.pumpAndSettle();
  final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  return _Rig(c, homeGate, browse);
}

void main() {
  for (final tv in [false, true]) {
    final name = tv ? 'TV' : 'phone';
    final home = tv ? const TvHomeScreen() : const HomeScreen();
    final library = tv ? const TvLibraryScreen() : const LibraryScreen();

    group('$name Home', () {
      testWidgets('a failed first load: the panel at once, no hidden re-sends',
          (tester) async {
        final rig = await _pump(tester, home, tv: tv, homeMode: _Mode.fail);
        expect(find.text('Retry'), findsOneWidget);
        expect(_spinner, isFalse);
        expect(rig.home.calls, 1);
        // Riverpod's chain would have re-sent within this time.
        await tester.pump(const Duration(seconds: 60));
        expect(rig.home.calls, 1);
        expect(find.text('Retry'), findsOneWidget);
      });

      testWidgets('Retry shows the spinner until the attempt ends',
          (tester) async {
        final rig = await _pump(tester, home, tv: tv, homeMode: _Mode.fail);
        rig.home.mode = _Mode.hang;
        await tester.tap(find.text('Retry'));
        await tester.pump();
        await tester.pump();
        expect(_spinner, isTrue);
        expect(find.text('Retry'), findsNothing);

        rig.home.failHeld();
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
        expect(_spinner, isFalse);

        rig.home.mode = _Mode.ok;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsNothing);
        expect(find.text('Fresh Film'), findsWidgets);
      });

      testWidgets('after a profile switch: Retry shows the spinner',
          (tester) async {
        final rig = await _pump(tester, home, tv: tv);
        expect(find.text('Fresh Film'), findsWidgets);

        rig.home.mode = _Mode.fail;
        resetProfileScopedData(rig.container.read(_refProvider));
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);

        rig.home.mode = _Mode.hang;
        await tester.tap(find.text('Retry'));
        await tester.pump();
        await tester.pump();
        expect(_spinner, isTrue);
        expect(find.text('Retry'), findsNothing);

        rig.home.failHeld();
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
      });

      testWidgets('with data on screen a reload keeps the data',
          (tester) async {
        final rig = await _pump(tester, home, tv: tv);
        rig.home.mode = _Mode.hang;
        rig.container.invalidate(homeDataProvider);
        await tester.pump();
        await tester.pump();
        expect(find.text('Fresh Film'), findsWidgets);
        expect(_spinner, isFalse);

        rig.home.failHeld();
        await tester.pumpAndSettle();
        expect(find.text('Fresh Film'), findsWidgets);
        expect(find.text('Retry'), findsNothing);
      });

      testWidgets('a reload the app starts over the panel shows the spinner',
          (tester) async {
        final rig = await _pump(tester, home, tv: tv, homeMode: _Mode.fail);
        rig.home.mode = _Mode.hang;
        rig.container.invalidate(homeDataProvider); // what a recovery does
        await tester.pump();
        await tester.pump();
        expect(_spinner, isTrue);
        expect(find.text('Retry'), findsNothing);
        rig.home.failHeld();
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
      });
    });

    group('$name Library', () {
      testWidgets('a failed first load: Retry shows the spinner',
          (tester) async {
        final rig = await _pump(
          tester,
          library,
          tv: tv,
          browseMode: _Mode.fail,
        );
        expect(find.text('Retry'), findsOneWidget);
        rig.browse.callsByYear.clear();

        final gate = rig.browse.gate..mode = _Mode.hang;
        await tester.tap(find.text('Retry'));
        await tester.pump();
        await tester.pump();
        expect(_spinner, isTrue);
        expect(find.text('Retry'), findsNothing);

        gate.failHeld();
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
      });

      testWidgets(
          'a filter whose load fails: the panel after one browse call, then '
          'Retry shows the spinner over the still-held old grid',
          (tester) async {
        final rig = await _pump(tester, library, tv: tv);
        expect(find.text('Old Grid'), findsOneWidget);

        rig.browse.gate.mode = _Mode.fail;
        rig.container.read(libraryFilterProvider.notifier).setYearFrom(2000);
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
        expect(rig.browse.callsByYear[2000], 1);
        expect(_spinner, isFalse);

        // No hidden chain behind the panel: nothing more is sent, no spinner.
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(seconds: 1));
          expect(_spinner, isFalse);
        }
        expect(rig.browse.callsByYear[2000], 1);
        expect(find.text('Retry'), findsOneWidget);

        // The state still holds the old grid as its value; the panel shows.
        rig.browse.gate.mode = _Mode.hang;
        await tester.tap(find.text('Retry'));
        await tester.pump();
        await tester.pump();
        expect(_spinner, isTrue);
        expect(find.text('Retry'), findsNothing);
        expect(find.text('Old Grid'), findsNothing);

        rig.browse.gate.failHeld();
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);
        expect(rig.browse.callsByYear[2000], 2);
      });
    });
  }

  // Search keeps Riverpod's retry (TV Search has no error state and relies on
  // it). What it shows must be what it showed before this change.
  testWidgets('phone Search: the chain, and Retry after it has ended',
      (tester) async {
    final rig = await _pump(
      tester,
      const SearchScreen(),
      tv: false,
      browseMode: _Mode.fail,
    );
    await tester.enterText(find.byType(TextField), 'bleach');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    // While Riverpod's chain runs, the panel on a first search, as before.
    expect(find.text('Retry'), findsOneWidget);
    expect(_spinner, isFalse);
    final first = rig.browse.queries.length;

    // A tap on Retry during the chain changes nothing visible, as before.
    rig.browse.gate.mode = _Mode.hang;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Retry'), findsOneWidget);
    expect(_spinner, isFalse);

    // The chain ends (10 retries over about 38 s), then Retry shows the spinner.
    rig.browse.gate.failHeld();
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(seconds: 1));
      rig.browse.gate.failHeld();
    }
    expect(rig.browse.queries.length, greaterThan(first));
    final ended = rig.browse.queries.length;
    await tester.pump(const Duration(seconds: 120));
    expect(rig.browse.queries.length, ended, reason: 'the chain has ended');
    expect(find.text('Retry'), findsOneWidget);

    rig.browse.gate.mode = _Mode.hang;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(_spinner, isTrue);
    expect(find.text('Retry'), findsNothing);
    rig.browse.gate.failHeld();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('TV Home: D-pad reaches Retry again when the panel returns',
      (tester) async {
    final rig = await _pump(
      tester,
      const TvHomeScreen(),
      tv: true,
      homeMode: _Mode.fail,
    );
    bool retryFocused() {
      final focus = FocusManager.instance.primaryFocus;
      final retry = find.widgetWithText(OutlinedButton, 'Retry');
      if (focus == null || retry.evaluate().isEmpty) return false;
      return find
          .descendant(of: find.byWidget(focus.context!.widget), matching: retry)
          .evaluate()
          .isNotEmpty ||
          focus.context!.findAncestorWidgetOfExactType<OutlinedButton>() != null;
    }

    Future<void> dpadToRetry() async {
      for (final key in [
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowLeft,
      ]) {
        if (retryFocused()) return;
        await tester.sendKeyEvent(key);
        await tester.pump();
      }
    }

    await dpadToRetry();
    expect(retryFocused(), isTrue, reason: 'Retry is reachable by D-pad');

    // Select on Retry: the spinner replaces it, the attempt fails, it returns.
    rig.home.mode = _Mode.hang;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump();
    expect(_spinner, isTrue);
    expect(find.text('Retry'), findsNothing);
    rig.home.failHeld();
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    await dpadToRetry();
    expect(retryFocused(), isTrue, reason: 'Retry is reachable again');
  });
}
