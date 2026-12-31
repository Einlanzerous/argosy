import 'package:argosy/features/player/playback_event_queue.dart';
import 'package:argosy/features/stow/offline_progress_queue.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_test/flutter_test.dart';

/// Remembers the queue calls the player makes without awaiting them, so a test
/// can wait for the work itself instead of for an amount of time (ARGY-353).
class _Calls {
  final _open = <Future<void>>[];

  Future<T> add<T>(Future<T> call) {
    _open.add(call.then<void>((_) {}, onError: (_) {}));
    return call;
  }

  /// Completes once no call is open and nothing has started another.
  Future<void> idle() async {
    await pumpEventQueue();
    while (_open.isNotEmpty) {
      final batch = [..._open];
      _open.clear();
      await Future.wait(batch);
      await pumpEventQueue();
    }
  }
}

class TrackedProgressQueue extends OfflineProgressQueue {
  TrackedProgressQueue({super.file});

  final _calls = _Calls();
  Future<void> idle() => _calls.idle();

  @override
  Future<void> enqueue({
    required String itemId,
    required double positionSeconds,
    double? durationSeconds,
    bool watched = false,
  }) => _calls.add(
    super.enqueue(
      itemId: itemId,
      positionSeconds: positionSeconds,
      durationSeconds: durationSeconds,
      watched: watched,
    ),
  );

  @override
  Future<void> settled({
    required String itemId,
    required double positionSeconds,
  }) => _calls.add(
    super.settled(itemId: itemId, positionSeconds: positionSeconds),
  );

  @override
  Future<int> flush(LibraryApi api) => _calls.add(super.flush(api));
}

class TrackedEventQueue extends PlaybackEventQueue {
  TrackedEventQueue({super.file, super.minGap, super.sendTimeout});

  final _calls = _Calls();
  Future<void> idle() => _calls.idle();

  @override
  Future<void> enqueue(String itemId, PlaybackEvent event) =>
      _calls.add(super.enqueue(itemId, event));

  @override
  Future<int> flush(PlaybackEventSender send) => _calls.add(super.flush(send));
}
