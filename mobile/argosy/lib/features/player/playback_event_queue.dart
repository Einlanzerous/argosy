import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:argosy_api/api.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

/// Mints the id that makes a resend idempotent: the server logs an id it has
/// already accepted from the account once. 128 random bits, hex.
String newPlaybackEventId([Random? random]) {
  final r = random ?? Random.secure();
  final b = StringBuffer();
  for (var i = 0; i < 4; i++) {
    b.write(r.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'));
  }
  return b.toString();
}

/// Sends one event; throws on failure. [ApiException] carries the HTTP code.
typedef PlaybackEventSender =
    Future<void> Function(String itemId, PlaybackEvent event);

class _Queued {
  _Queued({required this.itemId, required this.event, required this.queuedAt});

  final String itemId;
  final PlaybackEvent event;

  /// When it was queued, on this device's clock. Age is measured from here and
  /// not from `occurredAt`, so a stall that happened long before it was
  /// reported (a stall abandoned across an app restart) is not aged out early.
  final DateTime queuedAt;

  String get eventId => event.eventId ?? '';

  Map<String, dynamic> toJson() => {
    'itemId': itemId,
    'queuedAt': queuedAt.toUtc().toIso8601String(),
    'event': event.toJson(),
  };

  static _Queued? fromJson(Object? raw) {
    try {
      final m = raw as Map<String, dynamic>;
      final event = PlaybackEvent.fromJson(m['event']);
      final id = event?.eventId;
      if (event == null || id == null || id.isEmpty) return null;
      return _Queued(
        itemId: m['itemId'] as String,
        event: event,
        queuedAt: DateTime.parse(m['queuedAt'] as String),
      );
    } catch (_) {
      return null; // A damaged entry is dropped; the rest still load.
    }
  }
}

/// Keeps playback events that could not be sent, and sends them when requests
/// succeed again (ARGY-331).
///
/// A stall report used to go out over the connection that had just stalled, so
/// the worst stalls were the likeliest to be lost. Every event now goes into
/// this queue first, on disk, and is removed only once the server has accepted
/// it, so a bad link, a killed app and a lost response all end the same way:
/// the event is still here and goes out again.
///
/// - **Bounded.** At most [maxEntries], oldest dropped first, and nothing older
///   than [maxAge]: the server refuses an `occurredAt` past a week, and a
///   report that stale is no longer evidence of anything.
/// - **Idempotent.** Each event carries a client-minted `eventId`, resent
///   unchanged, and the server logs an id once. A response lost after the
///   server accepted the event costs one redundant request, not a second log
///   line. Entries here are also unique by id.
/// - **Never in playback's way.** One send in flight at a time, one request per
///   [minGap] at most, each cut off after [sendTimeout], and a failure ends the
///   round: a dead link costs one timed-out request per trigger, not a storm.
///   Nothing here awaits, throws into, or shares state with the player.
class PlaybackEventQueue {
  PlaybackEventQueue({
    File? file,
    DateTime Function()? now,
    this.maxEntries = 50,
    this.maxAge = const Duration(days: 7),
    this.sendTimeout = const Duration(seconds: 15),
    this.minGap = const Duration(seconds: 2),
  }) : _fileOverride = file,
       _now = now ?? DateTime.now;

  final File? _fileOverride;
  final DateTime Function() _now;
  final int maxEntries;
  final Duration maxAge;
  final Duration sendTimeout;
  final Duration minGap;

  File? _file;
  List<_Queued>? _entries;
  bool _flushing = false;
  DateTime? _lastSend;
  Future<void> _writes = Future<void>.value();

  Future<File> _ensureFile() async {
    final cached = _file;
    if (cached != null) return cached;
    final f =
        _fileOverride ??
        File(
          '${(await getApplicationSupportDirectory()).path}/playback/event_queue.json',
        );
    await f.parent.create(recursive: true);
    return _file = f;
  }

  Future<void> _load() async {
    if (_entries != null) return;
    final file = await _ensureFile();
    // Another caller may have finished loading while this one awaited.
    if (_entries != null) return;
    var loaded = <_Queued>[];
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString()) as List<dynamic>;
        loaded = [for (final e in decoded) ?_Queued.fromJson(e)];
      }
    } catch (_) {
      loaded = []; // Unreadable: start empty rather than wedge reporting.
    }
    _entries ??= _trimmed(loaded);
  }

  /// Drops aged-out and duplicate entries, then the oldest past the count.
  List<_Queued> _trimmed(List<_Queued> list) {
    final cutoff = _now().subtract(maxAge);
    final seen = <String>{};
    final kept = [
      for (final q in list)
        if (!q.queuedAt.isBefore(cutoff) && seen.add(q.eventId)) q,
    ];
    return kept.length > maxEntries
        ? kept.sublist(kept.length - maxEntries)
        : kept;
  }

  /// How many events are waiting.
  Future<int> pendingCount() async {
    await _load();
    return _entries!.length;
  }

  /// Persists [event] for [itemId]. It must carry an `eventId`; one without is
  /// given none here because an id minted per send would defeat the dedupe.
  Future<void> enqueue(String itemId, PlaybackEvent event) async {
    final id = event.eventId;
    if (id == null || id.isEmpty) {
      throw ArgumentError.value(event, 'event', 'needs an eventId');
    }
    await _load();
    if (_entries!.any((q) => q.eventId == id)) return;
    _entries = _trimmed([
      ..._entries!,
      _Queued(itemId: itemId, event: event, queuedAt: _now()),
    ]);
    await _persist();
  }

  /// Sends what is queued through [send], oldest first. A no-op while another
  /// flush is running, so triggers (a new event, a heartbeat that got through,
  /// sign-in) can fire freely. Returns how many the server accepted.
  ///
  /// An entry leaves the queue when the server accepts it, or refuses it for
  /// good: a 4xx status other than 401, 408 and 429 (a deleted item, a
  /// malformed body) will never succeed, so it is dropped. Anything else (a transport
  /// error, a timeout, 401, 5xx) keeps it and ends the round.
  Future<int> flush(PlaybackEventSender send) async {
    if (_flushing) return 0;
    _flushing = true;
    var sent = 0;
    try {
      await _load();
      while (true) {
        _entries = _trimmed(_entries!);
        if (_entries!.isEmpty) break;
        final next = _entries!.first;
        final last = _lastSend;
        if (last != null) {
          final wait = minGap - _now().difference(last);
          if (wait > Duration.zero) await Future<void>.delayed(wait);
        }
        _lastSend = _now();
        var done = false;
        try {
          await send(next.itemId, next.event).timeout(sendTimeout);
          done = true;
          sent++;
        } on ApiException catch (e) {
          done = _permanent(e);
        } catch (_) {
          // Offline, timed out, or the plugin threw: keep it.
        }
        if (!done) break;
        _entries!.removeWhere((q) => q.eventId == next.eventId);
        await _persist();
      }
    } catch (_) {
      // The queue is best effort; nothing it does may reach playback.
    } finally {
      _flushing = false;
    }
    return sent;
  }

  /// The generated client reports a transport failure (no route, reset, TLS)
  /// as an `ApiException` with code 400 and the cause in `innerException`. That
  /// is a dead link, not a refusal, so only an exception with no inner cause is
  /// a status the server actually sent.
  static bool _permanent(ApiException e) =>
      e.innerException == null &&
      e.code >= 400 &&
      e.code < 500 &&
      e.code != 401 &&
      e.code != 408 &&
      e.code != 429;

  Future<void> _persist() {
    final snapshot = jsonEncode([for (final q in _entries!) q.toJson()]);
    // Writes are chained so two callers never interleave on the temp file.
    return _writes = _writes.then((_) async {
      try {
        final file = await _ensureFile();
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(snapshot, flush: true);
        await tmp.rename(file.path);
      } catch (_) {
        // Disk full or gone: the in-memory queue still works this run.
      }
    });
  }

  @visibleForTesting
  Future<List<PlaybackEvent>> debugEntries() async {
    await _load();
    return [for (final q in _entries!) q.event];
  }
}
