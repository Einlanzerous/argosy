// A tap on the shared panel's Retry also probes the link at once, but only
// while it is degraded (ARGY-349).

import 'package:argosy/api/link_health.dart';
import 'package:argosy/api/request_limits.dart';
import 'package:argosy/api/silence_limit_client.dart';
import 'package:argosy/widgets/async_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<int> _pumpAndTap(WidgetTester tester, {required bool degraded}) async {
  var probes = 0;
  var retries = 0;
  final health = LinkHealth(
    probe: () async {
      probes++;
      return false;
    },
  )..attach(foreground: true);
  if (degraded) {
    health.report(
      RequestOutcome(
        method: 'GET',
        url: Uri.parse('http://h/api/v1/continue'),
        requestClass: RequestClass.catalog,
        statusCode: 503,
      ),
    );
  }
  addTearDown(health.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [linkHealthProvider.overrideWithValue(health)],
      child: MaterialApp(
        home: AsyncView<int>(
          value: AsyncError<int>('boom', StackTrace.empty),
          builder: (_) => const SizedBox(),
          onRetry: () => retries++,
        ),
      ),
    ),
  );
  await tester.tap(find.text('Retry'));
  await tester.pump();
  expect(retries, 1);
  // Stop the timer a degraded link leaves running before the test ends.
  health.detach();
  return probes;
}

void main() {
  testWidgets('Retry probes while degraded', (tester) async {
    expect(await _pumpAndTap(tester, degraded: true), 1);
  });

  testWidgets('Retry does not probe while ok', (tester) async {
    expect(await _pumpAndTap(tester, degraded: false), 0);
  });
}
