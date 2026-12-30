// What Home's error panel says (ARGY-348): a dead connection reads as "couldn't
// reach the server" whichever shape the abort takes, a 500 as "the server had a
// problem", and anything else keeps the generic line. Phone and TV share
// AsyncView; both Home screens are checked.

import 'dart:io';

import 'package:argosy/features/home/home_providers.dart';
import 'package:argosy/features/home/home_screen.dart';
import 'package:argosy/features/home/tv/tv_home_screen.dart';
import 'package:argosy/theme/argosy_theme.dart';
import 'package:argosy/theme/argosy_theme_tv.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

final _uri = Uri.parse('http://server.test/api/v1/continue');

// The two shapes an abort takes: through the generated client's try (wrapped as
// a 400) and while the body is read (raw).
final _wrapped = ApiException.withInner(
  400,
  'HTTP connection failed: GET /api/v1/continue',
  http.RequestAbortedException(_uri),
  StackTrace.empty,
);
final _raw = http.RequestAbortedException(_uri);
final _socket = ApiException.withInner(
  400,
  'Socket operation failed',
  const SocketException('unreachable'),
  StackTrace.empty,
);

const _unreachable =
    "Couldn't reach the server. Check the connection and server address.";
const _serverProblem = 'The server had a problem. Try again shortly.';
const _generic = "Something went wrong. Couldn't load this.";

Future<void> _pump(WidgetTester tester, Object error, {required bool tv}) async {
  await tester.pumpWidget(
    ProviderScope(
      // The panel is the subject: no hidden re-run of the failing load.
      retry: (_, _) => null,
      overrides: [
        homeDataProvider.overrideWith((ref) async => throw error),
      ],
      child: MaterialApp(
        theme: tv ? buildArgosyThemeTv() : buildArgosyTheme(),
        home: tv ? const TvHomeScreen() : const HomeScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final tv in [false, true]) {
    final screen = tv ? 'TvHomeScreen' : 'HomeScreen';
    final cases = <String, (Object, String)>{
      'an abort wrapped as ApiException(400)': (_wrapped, _unreachable),
      'an abort raised raw while the body is read': (_raw, _unreachable),
      'a refused connection': (_socket, _unreachable),
      'a 500': (ApiException(500, 'boom'), _serverProblem),
      'an error that is neither': (StateError('nope'), _generic),
    };
    for (final entry in cases.entries) {
      testWidgets('$screen: ${entry.key}', (tester) async {
        await _pump(tester, entry.value.$1, tv: tv);
        expect(find.text(entry.value.$2), findsOneWidget);
      });
    }
  }
}
