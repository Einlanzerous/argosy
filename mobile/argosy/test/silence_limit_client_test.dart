// The silence-limit wrapper over a fake inner client (ARGY-348): what it
// preserves when it re-issues a request, what it does when a limit runs out,
// and that it leaves nothing running.

import 'dart:async';

import 'package:argosy/api/request_limits.dart';
import 'package:argosy/api/silence_limit_client.dart';
import 'package:argosy/api/transient_error.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _limit = Duration(milliseconds: 100);
const _limits = RequestLimits(
  probe: _limit,
  sessionStart: _limit,
  subtitleFetch: _limit,
  subtitleList: _limit,
  write: _limit,
  catalog: _limit,
);

final _url = Uri.parse('http://server.test/api/v1/items/abc');

http.StreamedResponse _response(Stream<List<int>> body, {int status = 200}) =>
    http.StreamedResponse(body, status);

void main() {
  test('re-issues the request with its body, headers and redirect settings',
      () async {
    late http.BaseRequest seen;
    late List<int> seenBody;
    final inner = MockClient.streaming((request, body) async {
      seen = request;
      seenBody = await body.expand((c) => c).toList();
      return _response(Stream.value([1]));
    });
    final client = SilenceLimitClient(inner, _limits);
    final request = http.Request('PUT', _url.replace(path: '/api/v1/items/a/progress'))
      ..headers['Authorization'] = 'Bearer t'
      ..headers['Content-Type'] = 'application/json'
      ..body = '{"a":1}'
      ..followRedirects = false
      ..maxRedirects = 3
      ..persistentConnection = false;
    final response = await client.send(request);
    await response.stream.drain<void>();

    expect(seen.method, 'PUT');
    expect(seen.url, request.url);
    expect(seen.headers['Authorization'], 'Bearer t');
    expect(seen.headers['Content-Type'], contains('application/json'));
    expect(seen.followRedirects, isFalse);
    expect(seen.maxRedirects, 3);
    expect(seen.persistentConnection, isFalse);
    expect(seen.contentLength, 7);
    expect(String.fromCharCodes(seenBody), '{"a":1}');
    expect(response.statusCode, 200);
  });

  test("the caller's own abort still ends the request", () async {
    final theirs = Completer<void>();
    late Future<void> innerTrigger;
    final inner = MockClient.streaming((request, body) {
      innerTrigger = (request as http.Abortable).abortTrigger!;
      return Completer<http.StreamedResponse>().future;
    });
    final client = SilenceLimitClient(inner, _limits);
    final f = client.send(http.AbortableRequest('GET', _url, abortTrigger: theirs.future));
    final expectation = expectLater(f, throwsA(isA<http.ClientException>()));
    await pumpEventQueue();
    var fired = false;
    unawaited(innerTrigger.then((_) => fired = true));
    theirs.complete();
    await pumpEventQueue();
    expect(fired, isTrue);
    // The inner client is what reports the abort; stand in for it.
    await expectation.timeout(const Duration(seconds: 2));
  });

  test('a request with no limit is handed to the inner client untouched', () async {
    http.BaseRequest? seen;
    final inner = MockClient.streaming((request, body) async {
      seen = request;
      return _response(Stream.value([1]));
    });
    final client = SilenceLimitClient(inner, _limits);
    final request = http.Request('GET', _url.replace(path: '/api/v1/beacon'));
    await client.send(request);
    expect(identical(seen, request), isTrue);
  });

  test('no first byte: fails at the limit, fires the abort, reports it',
      () async {
    final outcomes = <RequestOutcome>[];
    late Future<void> innerTrigger;
    final inner = MockClient.streaming((request, body) {
      innerTrigger = (request as http.Abortable).abortTrigger!;
      // A connection that never completes: send never returns.
      return Completer<http.StreamedResponse>().future;
    });
    final client = SilenceLimitClient(inner, _limits, onOutcome: outcomes.add);
    var aborted = false;
    final sw = Stopwatch()..start();
    Object? error;
    try {
      await client.send(http.Request('GET', _url));
    } catch (e) {
      error = e;
    }
    unawaited(innerTrigger.then((_) => aborted = true));
    await pumpEventQueue();
    expect(error, isA<RequestSilenceException>());
    expect((error! as RequestSilenceException).inBody, isFalse);
    expect(isTransientError(error), isTrue);
    expect(sw.elapsed, greaterThanOrEqualTo(_limit * 0.9));
    expect(aborted, isTrue);
    expect(outcomes, hasLength(1));
    expect(outcomes.single.unanswered, isTrue);
    expect(outcomes.single.requestClass, RequestClass.catalog);
  });

  test('a response that arrives after the limit is released, not leaked',
      () async {
    final late = Completer<http.StreamedResponse>();
    var cancelled = false;
    final body = StreamController<List<int>>(onCancel: () => cancelled = true);
    final inner = MockClient.streaming((request, _) => late.future);
    final errors = <Object>[];
    await runZonedGuarded(() async {
      final client = SilenceLimitClient(inner, _limits);
      await expectLater(
        client.send(http.Request('GET', _url)),
        throwsA(isA<RequestSilenceException>()),
      );
      late.complete(_response(body.stream));
      await pumpEventQueue();
    }, (e, _) => errors.add(e));
    expect(cancelled, isTrue);
    expect(errors, isEmpty);
  });

  test('an error that arrives after the limit is not left unhandled', () async {
    final errors = <Object>[];
    await runZonedGuarded(() async {
      final late = Completer<http.StreamedResponse>();
      final inner = MockClient.streaming((request, _) => late.future);
      final client = SilenceLimitClient(inner, _limits);
      await expectLater(
        client.send(http.Request('GET', _url)),
        throwsA(isA<RequestSilenceException>()),
      );
      late.completeError(http.RequestAbortedException(_url));
      await pumpEventQueue();
    }, (e, _) => errors.add(e));
    expect(errors, isEmpty);
  });

  test('a body that goes quiet part-way fails with the in-body error', () async {
    final outcomes = <RequestOutcome>[];
    final body = StreamController<List<int>>();
    final inner = MockClient.streaming(
      (request, _) async => _response(body.stream),
    );
    final client = SilenceLimitClient(inner, _limits, onOutcome: outcomes.add);
    final response = await client.send(http.Request('GET', _url));
    body.add([1, 2]);
    Object? error;
    final got = <int>[];
    try {
      await response.stream.forEach(got.addAll);
    } catch (e) {
      error = e;
    }
    expect(got, [1, 2]);
    expect(error, isA<RequestSilenceException>());
    expect((error! as RequestSilenceException).inBody, isTrue);
    expect(outcomes.single.unanswered, isTrue);
    unawaited(body.close());
  });

  test('reports the status when the body is read to the end', () async {
    final outcomes = <RequestOutcome>[];
    final inner = MockClient.streaming(
      (request, _) async => _response(Stream.value([1]), status: 503),
    );
    final client = SilenceLimitClient(inner, _limits, onOutcome: outcomes.add);
    final response = await client.send(http.Request('POST', _url));
    await response.stream.drain<void>();
    expect(outcomes.single.statusCode, 503);
    expect(outcomes.single.unanswered, isFalse);
    expect(outcomes.single.requestClass, RequestClass.write);
  });

  group('leaves no timer running', () {
    test('after a normal finish', () {
      fakeAsync((async) {
        final body = StreamController<List<int>>();
        final inner = MockClient.streaming(
          (request, _) async => _response(body.stream),
        );
        final client = SilenceLimitClient(inner, _limits);
        http.StreamedResponse? response;
        client.send(http.Request('GET', _url)).then((r) => response = r);
        async.flushMicrotasks();
        // Headers are in; nobody has asked for the body yet: nothing times.
        expect(async.nonPeriodicTimerCount, 0);
        response!.stream.listen((_) {});
        async.flushMicrotasks();
        expect(async.nonPeriodicTimerCount, 1);
        body.add([1]);
        async.elapse(const Duration(milliseconds: 60));
        body.add([2]);
        async.elapse(const Duration(milliseconds: 60));
        // 120 ms in, but never 100 ms of silence: still going.
        expect(async.nonPeriodicTimerCount, 1);
        body.close();
        async.flushMicrotasks();
        expect(async.nonPeriodicTimerCount, 0);
      });
    });

    test('when the caller stops listening', () {
      fakeAsync((async) {
        final body = StreamController<List<int>>();
        final inner = MockClient.streaming(
          (request, _) async => _response(body.stream),
        );
        final client = SilenceLimitClient(inner, _limits);
        http.StreamedResponse? response;
        client.send(http.Request('GET', _url)).then((r) => response = r);
        async.flushMicrotasks();
        final sub = response!.stream.listen((_) {});
        async.flushMicrotasks();
        expect(async.nonPeriodicTimerCount, 1);
        sub.cancel();
        async.flushMicrotasks();
        expect(async.nonPeriodicTimerCount, 0);
      });
    });

    test('while the listener is paused, and again after it resumes', () {
      fakeAsync((async) {
        final body = StreamController<List<int>>();
        final inner = MockClient.streaming(
          (request, _) async => _response(body.stream),
        );
        final client = SilenceLimitClient(inner, _limits);
        http.StreamedResponse? response;
        client.send(http.Request('GET', _url)).then((r) => response = r);
        async.flushMicrotasks();
        final sub = response!.stream.listen((_) {});
        async.flushMicrotasks();
        sub.pause();
        async.flushMicrotasks();
        expect(async.nonPeriodicTimerCount, 0, reason: 'a slow reader is not a silent server');
        async.elapse(const Duration(seconds: 5));
        sub.resume();
        async.flushMicrotasks();
        expect(async.nonPeriodicTimerCount, 1);
        sub.cancel();
      });
    });

    test('after the first-byte limit has fired', () {
      fakeAsync((async) {
        final inner = MockClient.streaming(
          (request, _) => Completer<http.StreamedResponse>().future,
        );
        final client = SilenceLimitClient(inner, _limits);
        client.send(http.Request('GET', _url)).then((_) {}, onError: (_) {});
        async.elapse(_limit * 2);
        expect(async.nonPeriodicTimerCount, 0);
      });
    });

    test('after the between-bytes limit has fired', () {
      fakeAsync((async) {
        final body = StreamController<List<int>>();
        final inner = MockClient.streaming(
          (request, _) async => _response(body.stream),
        );
        final client = SilenceLimitClient(inner, _limits);
        http.StreamedResponse? response;
        client.send(http.Request('GET', _url)).then((r) => response = r);
        async.flushMicrotasks();
        response!.stream.listen((_) {}, onError: (_) {});
        async.elapse(_limit * 2);
        expect(async.nonPeriodicTimerCount, 0);
      });
    });
  });
}
