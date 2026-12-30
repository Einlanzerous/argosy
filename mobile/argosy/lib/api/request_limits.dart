import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What kind of call a request is, for the purpose of how long it may stay
/// silent (ARGY-348). Chosen from the method and path alone, so the wrapper
/// needs no knowledge of the generated client.
enum RequestClass {
  /// `ping` and `getHealth`: answer "is anything there?", so they give up fast.
  probe,

  /// `startTranscode`: the server may be probing and spawning ffmpeg.
  sessionStart,

  /// `getSubtitle`: a cache miss waits for an ffmpeg extraction, and dropping
  /// the request kills it (one extraction took 26 s in production).
  subtitleFetch,

  /// `listSubtitles`: can wait on OpenSubtitles.
  subtitleList,

  /// Long-lived or bulk transfers: the eight stow, Beacon and stream
  /// operations. Silence is normal on these and none goes through the shared
  /// client today; the class keeps it that way if one ever does.
  unlimited,

  /// Every other POST, PUT, PATCH and DELETE.
  write,

  /// Every other GET.
  catalog,
}

final _apiPrefix = r'(?:^|/)api/v1';

/// `[^/]+`: one path segment.
final List<(Set<String>, RegExp, RequestClass)> _rules = [
  ({'GET'}, RegExp(r'(?:^|/)healthz$'), RequestClass.probe),
  ({'GET'}, RegExp('$_apiPrefix/ping\$'), RequestClass.probe),
  (
    {'POST'},
    RegExp('$_apiPrefix/items/[^/]+/transcode\$'),
    RequestClass.sessionStart,
  ),
  (
    {'GET'},
    RegExp('$_apiPrefix/items/[^/]+/subtitles/[^/]+\$'),
    RequestClass.subtitleFetch,
  ),
  (
    {'GET'},
    RegExp('$_apiPrefix/items/[^/]+/subtitles\$'),
    RequestClass.subtitleList,
  ),
  ({'POST'}, RegExp('$_apiPrefix/items/[^/]+/stow\$'), RequestClass.unlimited),
  ({'GET'}, RegExp('$_apiPrefix/stow\$'), RequestClass.unlimited),
  (
    {'GET', 'DELETE'},
    RegExp('$_apiPrefix/stow/[^/]+\$'),
    RequestClass.unlimited,
  ),
  ({'GET'}, RegExp('$_apiPrefix/stow/[^/]+/file\$'), RequestClass.unlimited),
  ({'GET'}, RegExp('$_apiPrefix/beacon\$'), RequestClass.unlimited),
  ({'GET'}, RegExp('$_apiPrefix/items/[^/]+/stream\$'), RequestClass.unlimited),
  (
    {'GET'},
    RegExp('$_apiPrefix/transcode/[^/]+/[^/]+\$'),
    RequestClass.unlimited,
  ),
];

/// Classifies a request by [method] and URL [path]. The match is anchored at
/// the end of the path, so a server mounted under a prefix still classifies.
RequestClass classifyRequest(String method, String path) {
  final m = method.toUpperCase();
  for (final (methods, pattern, cls) in _rules) {
    if (methods.contains(m) && pattern.hasMatch(path)) return cls;
  }
  return m == 'GET' ? RequestClass.catalog : RequestClass.write;
}

/// How long each [RequestClass] may stay silent: the wait for the first byte of
/// the answer, and after that the wait between one chunk of the body and the
/// next. A limit on silence, never on total time: a slow response that keeps
/// arriving completes however long it takes.
class RequestLimits {
  const RequestLimits({
    required this.probe,
    required this.sessionStart,
    required this.subtitleFetch,
    required this.subtitleList,
    required this.write,
    required this.catalog,
  });

  /// The production table (ARGY-232, row 1).
  static const production = RequestLimits(
    probe: Duration(seconds: 3),
    sessionStart: Duration(seconds: 30),
    subtitleFetch: Duration(seconds: 120),
    subtitleList: Duration(seconds: 30),
    write: Duration(seconds: 10),
    catalog: Duration(seconds: 8),
  );

  final Duration probe;
  final Duration sessionStart;
  final Duration subtitleFetch;
  final Duration subtitleList;
  final Duration write;
  final Duration catalog;

  /// The limit for [cls]; null means none.
  Duration? forClass(RequestClass cls) => switch (cls) {
    RequestClass.probe => probe,
    RequestClass.sessionStart => sessionStart,
    RequestClass.subtitleFetch => subtitleFetch,
    RequestClass.subtitleList => subtitleList,
    RequestClass.unlimited => null,
    RequestClass.write => write,
    RequestClass.catalog => catalog,
  };
}

/// The limits the shared API client applies. A provider so tests over real
/// sockets can use millisecond values.
final requestLimitsProvider = Provider<RequestLimits>(
  (ref) => RequestLimits.production,
);
