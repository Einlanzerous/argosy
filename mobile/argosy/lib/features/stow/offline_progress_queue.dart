import 'dart:convert';
import 'dart:io';

import 'package:argosy_api/api.dart';
import 'package:path_provider/path_provider.dart';

import '../../api/transient_error.dart';

/// One resume position recorded while the server was out of reach.
class _PendingProgress {
  _PendingProgress({
    required this.itemId,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.at,
    required this.watched,
    this.owner,
  });

  final String itemId;

  /// The profile this position was recorded under (ARGY-343), or null when it
  /// is not known: an entry written before owners were recorded, or one queued
  /// before this device had learned its profile. A null owner is adopted by the
  /// profile that is active the next time the queue can reach the server.
  String? owner;
  final double positionSeconds;
  final double? durationSeconds;
  final DateTime at;

  /// Set when the item was finished offline, so it leaves Continue Watching on
  /// reconnect the same way an online finish does.
  final bool watched;

  /// The position has been accepted but the watched mark has not. Kept so a
  /// retry sends only the mark: the server's progress write is last-wins, and
  /// re-sending an old position later could rewind one made on another device.
  /// A new object (a newer position) starts false again.
  bool positionSent = false;

  /// One entry from two for the same owner and item: the furthest position, a
  /// finished mark if either has one. The position counts as already sent only
  /// if the entry that supplied it was sent (or, at the same point, either was).
  static _PendingProgress merge(_PendingProgress a, _PendingProgress b) {
    final lead = a.positionSeconds == b.positionSeconds
        ? (a.positionSent ? a : b)
        : (a.positionSeconds > b.positionSeconds ? a : b);
    final other = identical(lead, a) ? b : a;
    return _PendingProgress(
      itemId: lead.itemId,
      owner: lead.owner ?? other.owner,
      positionSeconds: lead.positionSeconds,
      durationSeconds: lead.durationSeconds ?? other.durationSeconds,
      at: a.at.isAfter(b.at) ? a.at : b.at,
      watched: a.watched || b.watched,
    )..positionSent =
        lead.positionSent ||
        (a.positionSeconds == b.positionSeconds && other.positionSent);
  }

  Map<String, dynamic> toJson() => {
    'itemId': itemId,
    'owner': owner,
    'positionSeconds': positionSeconds,
    'durationSeconds': durationSeconds,
    'at': at.toIso8601String(),
    'watched': watched,
    'positionSent': positionSent,
  };

  static _PendingProgress fromJson(Map<String, dynamic> json) =>
      _PendingProgress(
        itemId: json['itemId'] as String,
        positionSeconds: (json['positionSeconds'] as num?)?.toDouble() ?? 0,
        durationSeconds: (json['durationSeconds'] as num?)?.toDouble(),
        at: DateTime.tryParse(json['at'] as String? ?? '') ?? DateTime.now(),
        watched: json['watched'] as bool? ?? false,
        owner: json['owner'] as String?,
      )..positionSent = json['positionSent'] as bool? ?? false;
}

/// Holds resume positions recorded offline until the server can be told
/// (ARGY-49).
///
/// Watching a stowed episode on a plane still moves your place in it. Without
/// this, the position is reported into a dead socket, swallowed by the
/// fire-and-forget catch in the playback heartbeat, and the episode you finished
/// is still sitting at 0% when you land — with Continue Watching and On-Deck
/// both wrong about where you are.
///
/// One entry per item, holding the furthest point reached: intermediate
/// positions from a single sitting are not interesting, only where you stopped.
class OfflineProgressQueue {
  OfflineProgressQueue({File? file, this.ownerOf, this.activeProfile})
    : _fileOverride = file;

  /// The profile this device is acting as, read synchronously from what it last
  /// learned (a position is queued exactly when the server cannot be asked).
  final String? Function()? ownerOf;

  /// Asks the server which profile is active now; throws when it cannot say.
  /// Null means no ownership checking, so everything queued is sent.
  final Future<String?> Function()? activeProfile;

  final File? _fileOverride;
  File? _file;

  /// Keyed by owner and item, so the same item can wait under two profiles.
  Map<String, _PendingProgress>? _pending;

  static String _key(String? owner, String itemId) => '${owner ?? ''}|$itemId';

  Future<File> _ensureFile() async {
    final cached = _file;
    if (cached != null) return cached;
    final f =
        _fileOverride ??
        File(
          '${(await getApplicationSupportDirectory()).path}/stow/progress_queue.json',
        );
    await f.parent.create(recursive: true);
    _file = f;
    return f;
  }

  Future<void>? _loading;

  /// Everyone who arrives before the file has been read waits for the same
  /// read. A second read used to finish after the first caller had recorded its
  /// position, and put the file's older contents back over it (ARGY-353).
  Future<void> _load() async {
    if (_pending != null) return;
    await (_loading ??= _read().whenComplete(() => _loading = null));
  }

  Future<void> _read() async {
    final file = await _ensureFile();
    if (!await file.exists()) {
      _pending = {};
      return;
    }
    try {
      final decoded = jsonDecode(await file.readAsString()) as List<dynamic>;
      final entries = decoded
          .map((e) => _PendingProgress.fromJson(e as Map<String, dynamic>))
          .toList();
      _pending = {for (final e in entries) _key(e.owner, e.itemId): e};
    } catch (_) {
      _pending = {};
    }
  }

  /// Number of positions waiting to be sent.
  Future<int> pendingCount() async {
    await _load();
    return _pending!.length;
  }

  /// Records a position to send later. A later position for the same item
  /// replaces an earlier one; an earlier one is ignored, so a stray report from
  /// a restarted player can't rewind a resume point that was already further on.
  Future<void> enqueue({
    required String itemId,
    required double positionSeconds,
    double? durationSeconds,
    bool watched = false,
  }) async {
    await _load();
    final owner = ownerOf?.call();
    final key = _key(owner, itemId);
    _takeOverUnowned(owner, itemId);
    final existing = _pending![key];
    if (existing != null &&
        existing.positionSeconds > positionSeconds &&
        !watched) {
      return;
    }
    _pending![key] = _PendingProgress(
      itemId: itemId,
      owner: owner,
      positionSeconds: positionSeconds,
      durationSeconds: durationSeconds,
      at: DateTime.now(),
      watched: watched || (existing?.watched ?? false),
    );
    await _persist();
  }

  /// Records that a position reached the server directly, so a queued entry for
  /// the same item can't later overwrite it with an older one.
  ///
  /// The server's progress write is last-wins with no monotonic guard, so
  /// draining the queue right after a successful live report would send a stale
  /// position over a fresher one. That is not self-correcting at the end of a
  /// session: the final report on dispose triggers the same drain, and no
  /// heartbeat follows to repair it — the resume point stays behind for good.
  ///
  /// A `watched` entry is kept rather than dropped (finishing offline still has
  /// to be reported) but is moved forward, so it can't rewind either.
  Future<void> settled({
    required String itemId,
    required double positionSeconds,
  }) async {
    await _load();
    final owner = ownerOf?.call();
    final key = _key(owner, itemId);
    _takeOverUnowned(owner, itemId);
    final existing = _pending![key];
    if (existing == null || existing.positionSeconds > positionSeconds) {
      return;
    }

    if (!existing.watched) {
      _pending!.remove(key);
    } else {
      _pending![key] = _PendingProgress(
        itemId: itemId,
        owner: owner,
        positionSeconds: positionSeconds,
        durationSeconds: existing.durationSeconds,
        at: existing.at,
        watched: true,
      )..positionSent = true; // The server has this position; only the mark is owed.
    }
    await _persist();
  }

  Future<int>? _flushing;

  /// Sends everything queued, oldest first. Returns how many were delivered.
  ///
  /// What happens to an entry that fails (ARGY-335):
  ///  * The connection failed (anything [isTransientError] calls transient,
  ///    which includes the generated client's `ApiException(400)` wrapping a
  ///    socket error): keep it and stop the round. Nothing behind it can do
  ///    better, and a dead link must not cost the whole queue.
  ///  * 401, 408, 429 and 5xx (including a reply the client could not decode):
  ///    keep and stop. The progress is fine; the server or the session is not
  ///    ready, or answered something unreadable.
  ///  * 403: keep, carry on. Probably this entry's item, not the whole server.
  ///  * A real 400, 404, 410 or 422 answer: the server looked at this entry and
  ///    refused it for good (a deleted item, a rejected body). Drop it.
  ///  * Anything else unrecognised: keep and stop, because losing someone's
  ///    place is worse than asking again next time.
  ///
  /// One drain at a time: a second caller joins the one in flight. An entry is
  /// removed only if it is still the object that was sent, so a newer position
  /// recorded meanwhile survives.
  Future<int> flush(LibraryApi api) =>
      _flushing ??= _flush(api).whenComplete(() => _flushing = null);

  Future<int> _flush(LibraryApi api) async {
    await _load();
    if (_pending!.isEmpty) return 0;

    // Only the profile the server says is active may be written as (ARGY-343):
    // the token stays the same across an in-place switch, so a position queued
    // as one profile would otherwise land on whoever is signed in when the link
    // returns. The rest wait for their profile. Asking is skipped when nothing
    // is queued, so the usual drain after a heartbeat costs nothing.
    String? active;
    final ask = activeProfile;
    var changed = false;
    if (ask != null) {
      try {
        active = await ask();
      } catch (_) {
        return 0; // Cannot say who is active, so send nothing.
      }
      if (active == null) return 0;
      changed = _adoptUnowned(active);
    }
    // The profile this drain runs as; if the device's own idea of it moves
    // (an in-place switch) the rest waits for the next drain.
    final startedAs = ownerOf?.call();

    var sent = 0;
    for (final entry in _pending!.values.toList()) {
      if (ask != null && entry.owner != active) continue;
      if (ownerOf?.call() != startedAs) break;
      final key = _key(entry.owner, entry.itemId);
      try {
        if (!entry.positionSent) {
          await api.reportProgress(
            entry.itemId,
            ProgressUpdate(
              positionSeconds: entry.positionSeconds,
              durationSeconds: entry.durationSeconds,
            ),
          );
          entry.positionSent = true;
          changed = true;
        }
        if (entry.watched) {
          await api.setWatched(entry.itemId, WatchedUpdate(watched: true));
        }
        if (identical(_pending![key], entry)) {
          _pending!.remove(key);
          changed = true;
        }
        sent++;
      } on ApiException catch (e) {
        final verdict = _verdict(e);
        if (verdict == _Verdict.drop) {
          if (identical(_pending![key], entry)) {
            _pending!.remove(key);
            changed = true;
          }
        } else if (verdict == _Verdict.stop) {
          break;
        }
      } catch (_) {
        break; // Still offline.
      }
    }
    if (changed) await _persist();
    return sent;
  }

  /// Entries with no recorded owner (written before owners existed, or queued
  /// before this device knew its profile) belong to [active]: the profile that
  /// is active the first time the queue reaches the server, which is where they
  /// would have gone before owners were recorded. Returns whether any moved.
  bool _adoptUnowned(String active) {
    var moved = false;
    for (final entry in _pending!.values.toList()) {
      if (entry.owner != null) continue;
      _takeOverUnowned(active, entry.itemId);
      moved = true;
    }
    return moved;
  }

  /// An entry with no owner for [itemId] becomes [owner]'s, merged with any
  /// entry that owner already has for the item. Used wherever a position for
  /// the current owner is recorded or settled, so a legacy entry cannot sit
  /// behind it and later be sent over a newer position.
  void _takeOverUnowned(String? owner, String itemId) {
    if (owner == null) return;
    final unowned = _pending!.remove(_key(null, itemId));
    if (unowned == null) return;
    unowned.owner = owner;
    final key = _key(owner, itemId);
    final clash = _pending![key];
    _pending![key] = clash == null ? unowned : _PendingProgress.merge(clash, unowned);
  }

  static _Verdict _verdict(ApiException e) {
    // The generated client reports a dead connection as a 400 with the real
    // error inside, and a reply it could not decode as a 500 with the decode
    // error inside. Either way there is no verdict on the entry, so keep it.
    if (e.innerException != null || isTransientError(e)) return _Verdict.stop;
    return switch (e.code) {
      400 || 404 || 410 || 422 => _Verdict.drop,
      403 => _Verdict.skip,
      _ => _Verdict.stop,
    };
  }

  Future<void> _persisting = Future<void>.value();

  /// Writes are chained: they share one temp file, and a drain persisting while
  /// a report is being queued would otherwise race on the rename.
  Future<void> _persist() {
    final next = _persisting.catchError((_) {}).then((_) => _write());
    _persisting = next;
    return next;
  }

  Future<void> _write() async {
    final file = await _ensureFile();
    final snapshot = _pending!.values.map((e) => e.toJson()).toList();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(snapshot), flush: true);
    await tmp.rename(file.path);
  }
}

enum _Verdict { drop, stop, skip }
