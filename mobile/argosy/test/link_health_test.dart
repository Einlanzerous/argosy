// What marks the link degraded, what marks it ok again, and when it probes
// (ARGY-349). The state machine runs on a fake clock; one group drives the real
// wrapper and the generated client over real sockets.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/link_health.dart';
import 'package:argosy/api/request_limits.dart';
import 'package:argosy/api/silence_limit_client.dart';
import 'package:argosy_api/api.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

RequestOutcome _outcome(
  RequestClass cls, {
  int? status,
  Object? error,
  String method = 'GET',
  String path = '/api/v1/x',
}) => RequestOutcome(
  method: method,
  url: Uri.parse('http://h$path'),
  requestClass: cls,
  statusCode: status,
  error: error,
);

final _uri = Uri.parse('http://h/api/v1/x');

/// A probe the test controls: [answers] is consumed one per probe, and `true`
/// means answered with a 2xx.
class _Probe {
  final answers = <bool>[];
  bool fallback = false;
  final times = <Duration>[];
  late FakeAsync async;
  int get count => times.length;

  Future<bool> call() async {
    times.add(async.elapsed);
    return answers.isEmpty ? fallback : answers.removeAt(0);
  }
}

LinkHealth _health(_Probe p, FakeAsync async, {bool attached = true}) {
  p.async = async;
  final h = LinkHealth(probe: p.call);
  if (attached) h.attach(foreground: true);
  return h;
}

void main() {
  group('what marks the link degraded', () {
    LinkHealth make() => LinkHealth(probe: () async => false);

    test('no answer: refused, a limit, a connection dropped mid-body', () {
      for (final e in <Object>[
        const SocketException('refused'),
        RequestSilenceException(
          _uri,
          limit: const Duration(seconds: 8),
          inBody: false,
        ),
        RequestSilenceException(
          _uri,
          limit: const Duration(seconds: 8),
          inBody: true,
        ),
        http.ClientException('Connection closed while receiving data'),
      ]) {
        final h = make();
        h.report(_outcome(RequestClass.catalog, error: e));
        expect(h.state, LinkState.degraded, reason: '$e');
        h.dispose();
      }
    });

    test('502, 503 and 504 are not answers from Argosy', () {
      for (final s in [502, 503, 504]) {
        final h = make();
        h.report(_outcome(RequestClass.write, status: s, method: 'POST'));
        expect(h.state, LinkState.degraded, reason: '$s');
        h.dispose();
      }
    });

    test('500, 404, 401 and a 200 are Argosy answering', () {
      final h = make();
      for (final s in [200, 204, 401, 403, 404, 429, 500]) {
        h.report(_outcome(RequestClass.catalog, status: s));
      }
      expect(h.state, LinkState.ok);
    });

    test('probe, subtitle and no-limit requests never count', () {
      final h = make();
      for (final cls in [
        RequestClass.probe,
        RequestClass.subtitleFetch,
        RequestClass.subtitleList,
        RequestClass.unlimited,
      ]) {
        h.report(_outcome(cls, error: const SocketException('x')));
        h.report(_outcome(cls, status: 503));
      }
      expect(h.state, LinkState.ok);
    });

    test('a caller\'s own abort is not a lost link', () {
      final h = make();
      h.report(
        _outcome(RequestClass.catalog, error: http.RequestAbortedException(_uri)),
      );
      expect(h.state, LinkState.ok);
    });

    test('startTranscode: any status is an answer, no answer still counts', () {
      for (final s in [503, 502, 504]) {
        final h = make();
        h.report(_outcome(RequestClass.sessionStart, status: s, method: 'POST'));
        expect(h.state, LinkState.ok, reason: '$s');
      }
      final h = make();
      h.report(
        _outcome(
          RequestClass.sessionStart,
          error: const SocketException('x'),
          method: 'POST',
        ),
      );
      expect(h.state, LinkState.degraded);
      final silent = make();
      silent.report(
        _outcome(
          RequestClass.sessionStart,
          error: RequestSilenceException(
            _uri,
            limit: const Duration(seconds: 30),
            inBody: false,
          ),
          method: 'POST',
        ),
      );
      expect(silent.state, LinkState.degraded);
    });
  });

  group('what makes it ok again', () {
    test('only a probe answered with a 2xx', () {
      fakeAsync((async) {
        final p = _Probe();
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));

        // An ordinary success changes nothing.
        h.report(_outcome(RequestClass.catalog, status: 200));
        expect(h.state, LinkState.degraded);

        // A probe that fails (502 or 500 both read as "false") changes nothing
        // and the timer carries on.
        p.answers.addAll([false, false]);
        async.elapse(const Duration(seconds: 1));
        expect(h.state, LinkState.degraded);
        async.elapse(const Duration(seconds: 2));
        expect(h.state, LinkState.degraded);
        expect(p.count, 2);

        p.answers.add(true);
        async.elapse(const Duration(seconds: 4));
        expect(h.state, LinkState.ok);
        h.dispose();
      });
    });

    test('an ok transition is announced once, a reset is silent', () {
      fakeAsync((async) {
        final p = _Probe()..answers.add(true);
        final h = _health(p, async);
        final seen = <LinkState>[];
        h.changes.listen(seen.add);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(seconds: 1));
        expect(seen, [LinkState.degraded, LinkState.ok]);

        h.report(_outcome(RequestClass.catalog, status: 503));
        h.reset();
        expect(h.state, LinkState.ok);
        expect(seen, [LinkState.degraded, LinkState.ok, LinkState.degraded]);
        h.dispose();
      });
    });
  });

  group('probe timing', () {
    test('waits double after every probe, answered or not, up to 5 minutes', () {
      fakeAsync((async) {
        final p = _Probe();
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(minutes: 30));
        final secs = p.times.map((t) => t.inSeconds).toList();
        expect(secs.take(9), [1, 3, 7, 15, 31, 63, 127, 255, 511]);
        // Then every 5 minutes.
        expect(secs[9] - secs[8], 300);
        expect(secs[10] - secs[9], 300);
        h.dispose();
      });
    });

    test('the wait returns to 1 s only after 60 s of ok', () {
      fakeAsync((async) {
        final p = _Probe()..answers.addAll([false, false, true]);
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(seconds: 7)); // probes at 1, 3, 7
        expect(h.state, LinkState.ok);

        // Degraded again inside the 60 s: the wait carries on (8 s), not 1 s.
        async.elapse(const Duration(seconds: 10));
        h.report(_outcome(RequestClass.catalog, status: 503));
        final before = p.count;
        async.elapse(const Duration(seconds: 7));
        expect(p.count, before);
        async.elapse(const Duration(seconds: 2));
        expect(p.count, before + 1);
        h.dispose();
      });
    });

    test('after 60 s of ok it starts from 1 s again', () {
      fakeAsync((async) {
        final p = _Probe()..answers.addAll([false, false, true]);
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(seconds: 7));
        expect(h.state, LinkState.ok);
        async.elapse(const Duration(seconds: 61));
        h.report(_outcome(RequestClass.catalog, status: 503));
        final before = p.count;
        async.elapse(const Duration(milliseconds: 1100));
        expect(p.count, before + 1);
        h.dispose();
      });
    });

    test('flapping: answered, then degraded again, next probe about 2 s later',
        () {
      fakeAsync((async) {
        final p = _Probe()..answers.add(true);
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(seconds: 1));
        expect(h.state, LinkState.ok);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(milliseconds: 1900));
        expect(p.count, 1);
        async.elapse(const Duration(milliseconds: 200));
        expect(p.count, 2);
        h.dispose();
      });
    });

    test('never probes while ok', () {
      fakeAsync((async) {
        final p = _Probe();
        final h = _health(p, async);
        async.elapse(const Duration(minutes: 10));
        h.probeNow();
        h.onLifecycle(AppLifecycleState.resumed);
        expect(p.count, 0);
        h.dispose();
      });
    });

    test('resume, Retry and a Beacon open probe at once; one at a time', () {
      fakeAsync((async) {
        final probeDone = Completer<bool>();
        var calls = 0;
        final h = LinkHealth(
          probe: () {
            calls++;
            return probeDone.future;
          },
        )..attach(foreground: true);
        h.report(_outcome(RequestClass.catalog, status: 503));
        h.probeNow(); // Retry or a Beacon open
        h.onLifecycle(AppLifecycleState.resumed);
        h.probeNow();
        expect(calls, 1);
        // The timer was replaced by the immediate probe, not added to it.
        async.elapse(const Duration(seconds: 5));
        expect(calls, 1);
        probeDone.complete(false);
        async.flushMicrotasks();
        h.dispose();
      });
    });

    test('the background stops the timer; the next resume probes at once', () {
      fakeAsync((async) {
        final p = _Probe();
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(milliseconds: 500));
        h.onLifecycle(AppLifecycleState.inactive); // a dialog: no change
        h.onLifecycle(AppLifecycleState.hidden);
        h.onLifecycle(AppLifecycleState.paused);
        async.elapse(const Duration(minutes: 30));
        expect(p.count, 0);

        h.onLifecycle(AppLifecycleState.inactive);
        h.onLifecycle(AppLifecycleState.resumed);
        async.flushMicrotasks();
        expect(p.count, 1);
        // And the timer carries on from there.
        async.elapse(const Duration(seconds: 10));
        expect(p.count, greaterThan(1));
        h.dispose();
      });
    });

    test('a probe in flight when the app backgrounds does not reschedule', () {
      fakeAsync((async) {
        final gate = Completer<bool>();
        var calls = 0;
        final h = LinkHealth(
          probe: () {
            calls++;
            return gate.future;
          },
        )..attach(foreground: true);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(seconds: 1));
        expect(calls, 1);
        h.onLifecycle(AppLifecycleState.paused);
        gate.complete(false);
        async.elapse(const Duration(minutes: 10));
        expect(calls, 1);
        h.dispose();
      });
    });

    test('detach (sign-out) stops the timer; attach starts it again', () {
      fakeAsync((async) {
        final p = _Probe();
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        h.detach();
        async.elapse(const Duration(minutes: 10));
        h.probeNow();
        h.onLifecycle(AppLifecycleState.resumed);
        expect(p.count, 0);
        h.attach(foreground: true);
        async.elapse(const Duration(seconds: 1));
        expect(p.count, 1);
        h.dispose();
      });
    });

    test('a reset (new server address) leaves one timer and starts at 1 s', () {
      fakeAsync((async) {
        final p = _Probe();
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(seconds: 20)); // wait is now 16 s
        h.reset();
        expect(h.state, LinkState.ok);
        final before = p.count;
        async.elapse(const Duration(minutes: 5));
        expect(p.count, before, reason: 'ok: no timer left running');
        h.report(_outcome(RequestClass.catalog, status: 503));
        async.elapse(const Duration(milliseconds: 1100));
        expect(p.count, before + 1);
        h.dispose();
      });
    });

    test('a probe still out when the address changes does not strand a '
        'degraded link', () {
      fakeAsync((async) {
        final gate = Completer<bool>();
        var calls = 0;
        final h = LinkHealth(
          probe: () {
            calls++;
            return calls == 1 ? gate.future : Future.value(false);
          },
        )..attach(foreground: true);
        h.report(_outcome(RequestClass.catalog, status: 503));
        h.probeNow(); // out, and not answering
        h.reset(); // new server address
        h.report(_outcome(RequestClass.catalog, status: 503)); // degraded again
        async.elapse(const Duration(seconds: 30));
        expect(calls, 1, reason: 'one probe at a time');
        gate.complete(true); // the old answer is for the old address: ignored
        async.flushMicrotasks();
        expect(h.state, LinkState.degraded);
        async.elapse(const Duration(seconds: 2));
        expect(calls, greaterThan(1), reason: 'something is scheduled');
        h.dispose();
      });
    });

    test('dispose leaves no timer', () {
      fakeAsync((async) {
        final p = _Probe();
        final h = _health(p, async);
        h.report(_outcome(RequestClass.catalog, status: 503));
        h.dispose();
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  group('over real sockets', () {
    late HttpServer server;
    late ProviderContainer container;
    var pingStatus = 200;
    var pingBody = '';
    var pingType = ContentType.json;
    var otherStatus = 503;

    Future<void> start({RequestLimits? limits}) async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.uri.path == '/api/v1/continue' && otherStatus == 0) {
          // Promises 100 bytes, sends 10, then drops the connection.
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
            'Content-Length: 100\r\n\r\n0123456789',
          );
          await socket.flush();
          socket.destroy();
          return;
        }
        if (req.uri.path == '/api/v1/ping') {
          req.response
            ..statusCode = pingStatus
            ..headers.contentType = pingType
            ..write(pingBody);
        } else {
          req.response.statusCode = otherStatus;
        }
        await req.response.close();
      });
      container = ProviderContainer(
        overrides: [
          baseUrlProvider.overrideWith(
            () => _Fixed('http://127.0.0.1:${server.port}'),
          ),
          requestLimitsProvider.overrideWithValue(
            limits ??
                const RequestLimits(
                  probe: Duration(milliseconds: 300),
                  sessionStart: Duration(milliseconds: 300),
                  subtitleFetch: Duration(milliseconds: 300),
                  subtitleList: Duration(milliseconds: 300),
                  write: Duration(milliseconds: 300),
                  catalog: Duration(milliseconds: 300),
                ),
          ),
        ],
      );
    }

    final goodPing = jsonEncode(
      PingResponse(service: 'argosy', status: 'ok', version: '1').toJson(),
    );

    setUp(() {
      pingStatus = 200;
      pingBody = goodPing;
      pingType = ContentType.json;
      otherStatus = 503;
    });

    tearDown(() async {
      container.dispose();
      await server.close(force: true);
    });

    test('a 503 through the real client marks it degraded', () async {
      await start();
      final health = container.read(linkHealthProvider);
      await expectLater(
        container.read(libraryApiProvider).listContinue(),
        throwsA(isA<ApiException>()),
      );
      expect(health.state, LinkState.degraded);
    });

    test('a refused connection marks it degraded', () async {
      await start();
      container.read(baseUrlProvider); // resolve the address while it is bound
      await server.close(force: true);
      final health = container.read(linkHealthProvider);
      await expectLater(
        container.read(libraryApiProvider).listContinue(),
        throwsA(isA<ApiException>()),
      );
      expect(health.state, LinkState.degraded);
    });

    test('a connection dropped mid-body marks it degraded', () async {
      await start();
      otherStatus = 0; // the handler drops the connection part-way
      final health = container.read(linkHealthProvider);
      await expectLater(
        container.read(libraryApiProvider).listContinue(),
        throwsA(anything),
      );
      expect(health.state, LinkState.degraded);
    });

    test('a 500 does not, and a caller\'s abort does not', () async {
      await start();
      otherStatus = 500;
      final health = container.read(linkHealthProvider);
      await expectLater(
        container.read(libraryApiProvider).listContinue(),
        throwsA(isA<ApiException>()),
      );
      expect(health.state, LinkState.ok);
      final abort = Completer<void>()..complete();
      await expectLater(
        container.read(libraryApiProvider).listContinue(abortTrigger: abort.future),
        throwsA(anything),
      );
      expect(health.state, LinkState.ok);
    });

    test('a probe answered with PingResponse is ok again', () async {
      await start();
      final health = container.read(linkHealthProvider)..attach(foreground: true);
      health.report(_outcome(RequestClass.catalog, status: 503));
      final seen = health.changes.firstWhere((s) => s == LinkState.ok);
      health.probeNow();
      expect(await seen.timeout(const Duration(seconds: 3)), LinkState.ok);
    });

    test('a probe answered 502 or 500 leaves it degraded', () async {
      await start();
      final health = container.read(linkHealthProvider)..attach(foreground: true);
      health.report(_outcome(RequestClass.catalog, status: 503));
      for (final s in [502, 500]) {
        pingStatus = s;
        health.probeNow();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(health.state, LinkState.degraded, reason: '$s');
      }
      health.detach();
    });

    test('a captive portal: 200 with a login page is not Argosy', () async {
      await start();
      final health = container.read(linkHealthProvider)..attach(foreground: true);
      health.report(_outcome(RequestClass.catalog, status: 503));
      pingType = ContentType.html;
      for (final body in ['<html><body>Sign in to Wi-Fi</body></html>', '', '{}']) {
        pingBody = body;
        health.probeNow();
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(health.state, LinkState.degraded, reason: 'body: "$body"');
      }
      health.detach();
    });

    test('a changed server address starts fresh', () async {
      await start();
      final health = container.read(linkHealthProvider);
      health.report(_outcome(RequestClass.catalog, status: 503));
      expect(health.state, LinkState.degraded);
      container.read(baseUrlProvider.notifier).set('http://127.0.0.1:1');
      expect(health.state, LinkState.ok);
    });

    test('rebuilding the API client keeps the link state and the one object',
        () async {
      await start();
      final health = container.read(linkHealthProvider);
      health.report(_outcome(RequestClass.catalog, status: 503));
      final first = container.read(apiClientProvider);
      container.invalidate(apiClientProvider);
      final second = container.read(apiClientProvider);
      expect(second, isNot(same(first)));
      expect(container.read(linkHealthProvider), same(health));
      expect(health.state, LinkState.degraded);
      // The new client reports to the same object.
      health.reset();
      await expectLater(
        container.read(libraryApiProvider).listContinue(),
        throwsA(isA<ApiException>()),
      );
      expect(health.state, LinkState.degraded);
    });
  });
}

class _Fixed extends BaseUrlController {
  _Fixed(this.url);
  final String url;
  @override
  String build() => url;
}
