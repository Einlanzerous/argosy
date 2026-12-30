import 'dart:async';

import 'package:http/http.dart' as http;

import 'request_limits.dart';

/// Thrown when a request stayed silent for longer than its limit and was ended
/// (ARGY-348). A [http.RequestAbortedException], so it is a
/// [http.ClientException] and `isTransientError` accepts it, exactly as it does
/// the abort an `http` client raises itself.
class RequestSilenceException extends http.RequestAbortedException {
  RequestSilenceException(
    super.uri, {
    required this.limit,
    required this.inBody,
  });

  /// The limit that ran out.
  final Duration limit;

  /// False: no first byte arrived. True: the body went quiet part-way.
  final bool inBody;

  @override
  String get message => inBody
      ? 'No data for ${limit.inMilliseconds} ms while reading the response'
      : 'No response within ${limit.inMilliseconds} ms';
}

/// How a request that went through [SilenceLimitClient] ended. Delivered once
/// per limited request, to [SilenceLimitClient.onOutcome] (the hook ARGY-349
/// uses to notice that the connection is not working; nothing consumes it yet).
class RequestOutcome {
  const RequestOutcome({
    required this.method,
    required this.url,
    required this.requestClass,
    this.statusCode,
    this.error,
  });

  final String method;
  final Uri url;
  final RequestClass requestClass;

  /// The HTTP status, when the answer was read to its end.
  final int? statusCode;

  /// Why there was no answer: [RequestSilenceException] when a limit ran out,
  /// otherwise whatever the transport raised (refused connection, connection
  /// dropped mid-body, the caller's own abort).
  final Object? error;

  /// True when the request ended without Argosy (or a gateway) answering it.
  bool get unanswered => error != null;
}

/// An [http.BaseClient] that limits how long a request may stay *silent*: how
/// long until the first byte of the answer, and then how long between chunks
/// of the body. When a limit runs out it fires an abort, which closes the
/// socket, and fails the request with [RequestSilenceException].
///
/// Nothing is ever sent twice: a request is re-issued once, as an abortable
/// request carrying the same method, headers, body and redirect settings.
///
/// `http` 1.6.0 attaches an abort only once the connection is open, so an abort
/// cannot end a request that is still connecting. When the first-byte limit
/// runs out the returned future is therefore failed here, without waiting for
/// the inner client; the abandoned connection attempt is ended by the
/// transport's own connect timeout, and anything it produces late is discarded
/// (a response is cancelled so its socket is released).
class SilenceLimitClient extends http.BaseClient {
  SilenceLimitClient(
    this._inner,
    this._limits, {
    this.onOutcome,
  });

  final http.Client _inner;
  final RequestLimits _limits;

  /// Called once for each limited request that ends, when its body has been
  /// read to the end or failed. A request whose body is never listened to, or
  /// whose listener cancels part-way, reports nothing. Unlimited classes bypass the wrapper entirely and never
  /// report.
  final void Function(RequestOutcome outcome)? onOutcome;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final cls = classifyRequest(request.method, request.url.path);
    final limit = _limits.forClass(cls);
    if (limit == null) return _inner.send(request);
    return _sendLimited(request, cls, limit);
  }

  Future<http.StreamedResponse> _sendLimited(
    http.BaseRequest request,
    RequestClass cls,
    Duration limit,
  ) {
    final url = request.url;
    final method = request.method;
    final abort = Completer<void>();
    void fireAbort() {
      if (!abort.isCompleted) abort.complete();
    }

    // The caller's own abort, if any, still ends the request.
    if (request is http.Abortable) {
      final theirs = request.abortTrigger;
      if (theirs != null) unawaited(theirs.whenComplete(fireAbort));
    }

    final outgoing = http.AbortableStreamedRequest(
      method,
      url,
      abortTrigger: abort.future,
    )
      ..headers.addAll(request.headers)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;
    if (request.contentLength != null) {
      outgoing.contentLength = request.contentLength;
    }
    request.finalize().listen(
      outgoing.sink.add,
      onError: outgoing.sink.addError,
      onDone: outgoing.sink.close,
      cancelOnError: false,
    );

    void report({int? status, Object? error}) => onOutcome?.call(
          RequestOutcome(
            method: method,
            url: url,
            requestClass: cls,
            statusCode: status,
            error: error,
          ),
        );

    final result = Completer<http.StreamedResponse>();
    Timer? firstByte;
    firstByte = Timer(limit, () {
      if (result.isCompleted) return;
      fireAbort();
      final e = RequestSilenceException(url, limit: limit, inBody: false);
      result.completeError(e);
      report(error: e);
    });

    _inner.send(outgoing).then(
      (response) {
        if (result.isCompleted) {
          // Too late: the caller has already been told. Release the socket.
          unawaited(response.stream.listen(null).cancel());
          return;
        }
        firstByte?.cancel();
        result.complete(
          http.StreamedResponse(
            _limitBody(response.stream, limit, url, fireAbort, (error) {
              report(
                status: error == null ? response.statusCode : null,
                error: error,
              );
            }),
            response.statusCode,
            contentLength: response.contentLength,
            request: response.request,
            headers: response.headers,
            isRedirect: response.isRedirect,
            persistentConnection: response.persistentConnection,
            reasonPhrase: response.reasonPhrase,
          ),
        );
      },
      onError: (Object error, StackTrace stack) {
        // After a limit has fired the caller already has its answer; whatever
        // the abandoned attempt ends with is dropped, not left unhandled.
        if (result.isCompleted) return;
        firstByte?.cancel();
        result.completeError(error, stack);
        report(error: error);
      },
    );
    return result.future;
  }

  /// [source] with a timer that runs only while the body is being asked for:
  /// restarted on every chunk, stopped while the listener is paused, and gone
  /// as soon as the stream ends, errors or is cancelled.
  Stream<List<int>> _limitBody(
    Stream<List<int>> source,
    Duration limit,
    Uri url,
    void Function() fireAbort,
    void Function(Object? error) done,
  ) {
    late final StreamController<List<int>> controller;
    StreamSubscription<List<int>>? sub;
    Timer? quiet;
    var finished = false;

    void finish(Object? error) {
      if (finished) return;
      finished = true;
      quiet?.cancel();
      done(error);
    }

    void arm() {
      quiet?.cancel();
      quiet = Timer(limit, () {
        if (finished) return;
        final e = RequestSilenceException(url, limit: limit, inBody: true);
        finish(e);
        fireAbort();
        unawaited(sub?.cancel());
        controller
          ..addError(e)
          ..close();
      });
    }

    controller = StreamController<List<int>>(
      onListen: () {
        sub = source.listen(
          (chunk) {
            if (finished) return;
            arm();
            controller.add(chunk);
          },
          onError: (Object error, StackTrace stack) {
            if (finished) return;
            finish(error);
            controller.addError(error, stack);
          },
          onDone: () {
            if (finished) return;
            finish(null);
            controller.close();
          },
        );
        arm();
      },
      onPause: () {
        quiet?.cancel();
        sub?.pause();
      },
      onResume: () {
        sub?.resume();
        if (!finished) arm();
      },
      onCancel: () {
        finished = true;
        quiet?.cancel();
        return sub?.cancel();
      },
    );
    return controller.stream;
  }

  @override
  void close() => _inner.close();
}
