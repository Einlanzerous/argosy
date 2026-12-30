// What a recovery does to the Library screens (ARGY-349): a grid that is on
// screen is never reloaded, so a failed reload cannot replace it with the
// panel; a panel, or a failed filter change, is reloaded and the grid appears.
// Phone and TV, with the real glue and link health and a counted browse.

import 'dart:async';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/link_health.dart';
import 'package:argosy/api/request_limits.dart';
import 'package:argosy/api/silence_limit_client.dart';
import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy/features/beacon/beacon_client.dart';
import 'package:argosy/features/beacon/beacon_event.dart';
import 'package:argosy/features/beacon/beacon_providers.dart';
import 'package:argosy/features/browse/browse_repository.dart';
import 'package:argosy/features/browse/media_card.dart';
import 'package:argosy/features/library/browse_filter.dart';
import 'package:argosy/features/library/library_controller.dart';
import 'package:argosy/features/library/library_screen.dart';
import 'package:argosy/features/library/tv/tv_library_screen.dart';
import 'package:argosy/features/player/playback_event_queue.dart';
import 'package:argosy/features/player/player_providers.dart';
import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy/theme/argosy_theme.dart';
import 'package:argosy/theme/argosy_theme_tv.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Authed extends AuthController {
  @override
  AuthStatus build() => AuthStatus.authenticated;
}

class _Beacon implements BeaconClient {
  @override
  Stream<void> get opened => const Stream.empty();
  @override
  Stream<BeaconEvent> get events => const Stream.empty();
  @override
  void start() {}
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Queue extends OfflineProgressQueue {
  @override
  Future<int> flush(LibraryApi api) async => 0;
}

class _Events extends PlaybackEventQueue {
  @override
  Future<int> flush(PlaybackEventSender send) async => 0;
}

enum _Mode { ok, hang, fail }

/// A browse that answers by mode and names its grid after the filter.
class _Browse extends BrowseRepository {
  _Browse() : super(LibraryApi(ApiClient()));
  _Mode mode = _Mode.ok;
  int calls = 0;

  @override
  Future<List<MediaCard>> browse(BrowseFilter filter) async {
    calls++;
    switch (mode) {
      case _Mode.hang:
        return Completer<List<MediaCard>>().future;
      case _Mode.fail:
        throw ApiException(503, 'down');
      case _Mode.ok:
        return [
          MediaCard(
            id: 'x',
            kind: MediaKind.movie,
            title: filter.yearFrom == null ? 'Old Grid' : 'New Grid',
          ),
        ];
    }
  }
}

RequestOutcome _down() => RequestOutcome(
  method: 'GET',
  url: Uri.parse('http://h/api/v1/continue'),
  requestClass: RequestClass.catalog,
  statusCode: 503,
);

void main() {
  final screens = <String, Widget Function()>{
    'phone': () => const LibraryScreen(),
    'TV': () => const TvLibraryScreen(),
  };

  for (final entry in screens.entries) {
    final tv = entry.key == 'TV';
    group('${entry.key} Library through a recovery', () {
      late _Browse browse;
      late LinkHealth health;

      Future<ProviderContainer> pump(
        WidgetTester tester, {
        _Mode first = _Mode.ok,
      }) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        browse = _Browse()..mode = first;
        health = LinkHealth(
          probe: () async => true,
          waits: const LinkWaits(okReset: Duration(milliseconds: 100)),
        );
        addTearDown(health.dispose);
        await tester.pumpWidget(
          ProviderScope(
            retry: (_, _) => null,
            overrides: [
              authControllerProvider.overrideWith(_Authed.new),
              beaconClientProvider.overrideWithValue(_Beacon()),
              libraryApiProvider.overrideWithValue(LibraryApi(ApiClient())),
              selfDeviceIdProvider.overrideWith((ref) async => 'me'),
              offlineProgressQueueProvider.overrideWithValue(_Queue()),
              playbackEventQueueProvider.overrideWithValue(_Events()),
              linkHealthProvider.overrideWithValue(health),
              browseRepositoryProvider.overrideWithValue(browse),
              libraryFacetsProvider.overrideWith((ref) async => const <Facet>[]),
            ],
            child: MaterialApp(
              theme: tv ? buildArgosyThemeTv() : buildArgosyTheme(),
              home: Consumer(
                builder: (context, ref, _) {
                  ref.watch(beaconSyncProvider); // the recovery glue, live
                  return entry.value();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        return ProviderScope.containerOf(tester.element(find.byType(Consumer)));
      }

      /// The link fails and comes back: the 1 s probe answers.
      Future<void> dropAndRestore(WidgetTester tester) async {
        health.report(_down());
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(health.state, LinkState.ok);
      }

      for (final mode in [_Mode.hang, _Mode.fail]) {
        testWidgets('a grid on screen stays, next load set to ${mode.name}',
            (tester) async {
          await pump(tester);
          expect(find.text('Old Grid'), findsOneWidget);
          final before = browse.calls;
          browse.mode = mode;

          await dropAndRestore(tester);

          expect(browse.calls, before, reason: 'recovery starts no load');
          expect(find.text('Old Grid'), findsOneWidget);
          expect(find.text('Retry'), findsNothing);
        });
      }

      testWidgets('the error panel is reloaded and the grid appears',
          (tester) async {
        await pump(tester, first: _Mode.fail);
        expect(find.text('Retry'), findsOneWidget);

        browse.mode = _Mode.ok;
        await dropAndRestore(tester);
        await tester.pumpAndSettle();

        expect(find.text('Old Grid'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
      });

      testWidgets('a failed filter change is reloaded and the new grid appears',
          (tester) async {
        final c = await pump(tester);
        expect(find.text('Old Grid'), findsOneWidget);

        browse.mode = _Mode.fail;
        c.read(libraryFilterProvider.notifier).setYearFrom(2000);
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsOneWidget);

        browse.mode = _Mode.ok;
        await dropAndRestore(tester);
        await tester.pumpAndSettle();

        expect(find.text('New Grid'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
      });
    });
  }
}
