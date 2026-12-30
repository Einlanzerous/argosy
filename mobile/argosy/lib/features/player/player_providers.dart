import 'dart:async';

import 'package:argosy_api/api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/api_providers.dart';
import '../../platform/device_capabilities.dart';
import '../browse/media_card.dart';
import '../stow/stow_controller.dart';
import '../stow/stow_store.dart';
import '../stow/stowed_item.dart';
import 'playback_event_queue.dart';

/// Everything the player needs to start a session for an item, gathered up
/// front: catalog detail (title + duration), the playback decision, saved
/// progress, device preferences, subtitle tracks, and the device's HEVC
/// capability. The optional pieces degrade to null/empty rather than failing
/// the whole load.
typedef PlayerSetup = ({
  MediaItemDetail item,
  bool isTranscode,
  PlayState? progress,
  DevicePreferences? prefs,
  List<SubtitleTrack> subtitles,
  List<String> preferredLanguages,
  bool hevc,

  /// Whether the device has a hardware HEVC Main10 decoder at 4K (ARGY-179
  /// ruling 2); the server copies 10-bit 4K HEVC only when this is true.
  bool hevcHardware,

  /// The panel's active display-mode height, or null off Android or when the
  /// read failed. The TV player sends it as `minHeight = maxHeight` so the
  /// server encodes one rung at the output resolution; the phone sends nothing.
  int? displayModeHeight,

  /// Absolute path to a stowed copy of this item, when one is on the device
  /// (ARGY-49). Set means play from disk and never touch the network.
  String? localPath,

  /// Local WebVTT sidecars that came down with the stowed copy, keyed by the
  /// same track id the picker uses. Empty when playing online.
  List<({String id, String label, String language, String path})>
  localSubtitles,
});

/// How hard to try to read the saved position before giving up (ARGY-334).
/// Short and bounded: a bad link should cost a couple of seconds, not a queue
/// of retries. A request that hangs counts as a failure after [attemptTimeout].
class ProgressReadPolicy {
  const ProgressReadPolicy({
    this.attempts = 2,
    this.attemptTimeout = const Duration(seconds: 6),
    this.retryDelay = const Duration(seconds: 1),
  });

  final int attempts;
  final Duration attemptTimeout;
  final Duration retryDelay;
}

final progressReadPolicyProvider = Provider<ProgressReadPolicy>(
  (_) => const ProgressReadPolicy(),
);

/// Reads the saved position, telling "could not be read" from "none saved".
///
/// Returns null only when the server answered that there is nothing (an empty
/// body, or 404). Anything else that goes wrong throws an [ApiFailure], so the
/// caller can show the player's error state instead of starting at 0:00 and
/// overwriting the viewer's real place (ARGY-334). 401 and 403 are answers the
/// server will repeat, so they fail at once without a retry; timeouts, socket
/// errors and 5xx get one more try.
Future<PlayState?> readSavedProgress(
  LibraryApi lib,
  String itemId,
  ProgressReadPolicy policy,
) => _readBriefly(
  () => lib.getProgress(itemId),
  policy,
  timeout: policy.attemptTimeout,
  notFoundIsNull: true,
);

/// Runs [call] with the same short, bounded retry as the progress read.
///
/// The player setup turns Riverpod's automatic retry off (see
/// [playerSetupProvider]), so the reads that used to ride on it get this
/// instead: one more try after a brief pause for a transport failure, a timeout
/// or a 5xx, and none for a 401 or 403 the server will repeat. A 404 is
/// "nothing there" ([notFoundIsNull]) or a failure, as the caller decides.
Future<T?> _readBriefly<T>(
  Future<T?> Function() call,
  ProgressReadPolicy policy, {
  Duration? timeout,
  bool notFoundIsNull = false,
}) async {
  Object? last;
  for (var attempt = 0; attempt < policy.attempts; attempt++) {
    if (attempt > 0) await Future<void>.delayed(policy.retryDelay);
    try {
      final f = call();
      return await (timeout == null ? f : f.timeout(timeout));
    } on ApiException catch (e) {
      last = e;
      // The generated client reports a dead socket, TLS fault or aborted
      // request as ApiException(400) with the real error in innerException, so
      // the code only means something when there is no inner exception. A
      // transport failure is never "nothing saved" and is worth another try.
      // (A local check; stow_runner's isTransientStowError answers a similar
      // question. ARGY-335 is moving the shared classifier, join after both.)
      if (e.innerException == null) {
        if (e.code == 404 && notFoundIsNull) return null;
        if (e.code == 401 || e.code == 403 || e.code == 404) break;
      }
    } catch (e) {
      last = e;
    }
  }
  throw mapApiError(last ?? StateError('read failed'));
}

/// The player's setup is keyed by item and by whether the saved position is
/// needed: an explicit "start over" never reads it, so it can neither be held
/// up nor failed by a bad connection.
typedef PlayerSetupKey = ({String itemId, bool needsProgress});

/// Riverpod's own retry is off for this provider (`retry: null`). Its default
/// re-runs a provider that throws an Exception up to 10 times over ~38 s, and
/// holds the state at loading meanwhile, so the screen showed a spinner for the
/// better part of a minute before its Retry button appeared, and the "brief
/// retry" below became eleven passes. The reads here retry briefly themselves
/// and then fail to the screen's error state. App-wide policy is ARGY-232's.
final playerSetupProvider = FutureProvider.autoDispose
    .family<PlayerSetup, PlayerSetupKey>(retry: (_, _) => null, (ref, key) async {
  final itemId = key.itemId;
  final policy = ref.read(progressReadPolicyProvider);
  final lib = ref.watch(libraryApiProvider);
  final auth = ref.watch(authApiProvider);

  // A stowed copy short-circuits everything the network would otherwise be
  // asked for. This is checked first, and deliberately not merged into the
  // concurrent fetch below: on a plane those requests don't fail fast, they
  // hang until they time out, and the player would sit on a spinner for a file
  // already sitting on the device.
  final store = ref.watch(stowStoreProvider);
  await store.load();
  final stowed = store.get(itemId);
  if (stowed != null) {
    return await _offlineSetup(ref, store, stowed, itemId);
  }

  final item = await _readBriefly(
    () => lib.getMediaItem(itemId),
    policy,
    notFoundIsNull: true,
  );
  if (item == null) throw const ApiFailure('Not found.', statusCode: 404);

  // Kick the rest off concurrently before awaiting any of them.
  final playbackF = _readBriefly(() => lib.getPlaybackInfo(itemId), policy)
    ..ignore();
  // A failed read is NOT "no history": it rejects, and the setup fails with it
  // (the screen shows its error state with Retry) rather than starting at 0:00
  // and writing over the viewer's real place (ARGY-334).
  final Future<PlayState?> progressF = key.needsProgress
      ? readSavedProgress(lib, itemId, policy)
      : Future.value();
  progressF.ignore();
  final prefsF = auth
      .getDevicePreferences()
      .then<DevicePreferences?>((p) => p)
      .catchError((_) => null);
  // Image subtitles (burnIn) are dropped here rather than shown and refused
  // later: the phone and TV players have no burn-in flow yet, and every path
  // below this line — the track sheet, the saved-language auto-select, the
  // offline stow — would treat one as a WebVTT track and fetch a URL the server
  // declines by design. Web offers them; ARGY-59 tracks the mobile half.
  final subsF = lib
      .listSubtitles(itemId)
      .then<List<SubtitleTrack>?>(
        (s) => s?.where((t) => t.burnIn != true).toList(),
      )
      .catchError((_) => null);
  final hevcF = DeviceCapabilities.supportsHevc4k();
  final hevcHardwareF = DeviceCapabilities.hevcHardware();
  // Read once per setup and carried into the controller's final fields, so a
  // mid-session display-mode change (an AFR refresh switch) cannot alter the
  // hints a restart sends or re-key the session.
  final displayModeHeightF = DeviceCapabilities.displayModeHeight();

  final playback = await playbackF;
  return (
    item: item,
    // No playback info (or it says direct) → direct play; else transcode.
    isTranscode: playback != null && !playback.directPlay,
    progress: await progressF,
    prefs: await prefsF,
    subtitles: await subsF ?? const [],
    // Household preferred languages (ARGY-154): the track sheet shows matching
    // tracks by default and folds the rest behind "More options".
    preferredLanguages: playback?.preferredLanguages ?? const [],
    hevc: await hevcF,
    hevcHardware: await hevcHardwareF,
    displayModeHeight: await displayModeHeightF,
    localPath: null,
    localSubtitles:
        const <({String id, String label, String language, String path})>[],
  );
});

/// Builds the setup for a stowed item, using only what is on the device.
///
/// Everything optional degrades rather than failing: saved progress and device
/// preferences are attempted (they may be cached, or the device may in fact be
/// online), but a failure just means resuming from the start with default
/// captions — never a player that refuses to open a file it already has.
Future<PlayerSetup> _offlineSetup(
  Ref ref,
  StowStore store,
  StowedItem stowed,
  String itemId,
) async {
  final lib = ref.read(libraryApiProvider);
  final auth = ref.read(authApiProvider);

  // Rebuild the picker's track list from the sidecars on disk, keeping each
  // track's original id. That id is what the caption preference is saved
  // against, so a viewer's "English, on" choice survives going offline.
  final localSubs =
      <({String id, String label, String language, String path})>[];
  final localTracks = <SubtitleTrack>[];
  for (final track in stowed.subtitles) {
    localSubs.add((
      id: track.id,
      label: track.label,
      language: track.language,
      path: await store.subtitlePath(stowed, track),
    ));
    localTracks.add(
      SubtitleTrack(
        id: track.id,
        source_: SubtitleTrackSource_Enum.embedded,
        language: track.language,
        label: track.label,
        forced: false,
        default_: false,
      ),
    );
  }

  // Saved progress and device preferences are worth having when the server
  // happens to be reachable, but a stowed file must never wait on them: these
  // run concurrently and time out fast, because the failure that matters is not
  // airplane mode (which errors immediately) but connected-with-no-server —
  // hotel and plane Wi-Fi — where a request hangs instead of failing. Missing
  // either just means starting from the top with default captions.
  const settleWait = Duration(seconds: 4);
  final progressF = lib
      .getProgress(itemId)
      .timeout(settleWait)
      .then<PlayState?>((p) => p)
      .catchError((_) => null);
  final prefsF = auth
      .getDevicePreferences()
      .timeout(settleWait)
      .then<DevicePreferences?>((p) => p)
      .catchError((_) => null);
  final progress = await progressF;
  final prefs = await prefsF;

  return (
    // A stowed item still needs catalog-shaped detail for the title bar and the
    // scrub bar's domain; it is reconstructed from the index rather than
    // fetched, since the server may be unreachable.
    item: MediaItemDetail(
      id: stowed.itemId,
      // The catalog's own vocabulary: a playable row is a movie or an episode.
      kind: stowed.kind == MediaKind.series ? 'episode' : 'movie',
      title: stowed.title,
      filePath: stowed.fileName,
      durationSeconds: stowed.durationSeconds,
      posterUrl: stowed.posterUrl,
      reviewRequired: false,
      seasonNumber: stowed.seasonNumber,
      episodeNumber: stowed.episodeNumber,
    ),
    // A local file is played directly; there is no session to transcode.
    isTranscode: false,
    progress: progress,
    prefs: prefs,
    subtitles: localTracks,
    preferredLanguages: const <String>[],
    // A stowed copy plays from disk and never starts a transcode, so nothing
    // here is ever sent.
    hevc: false,
    hevcHardware: false,
    displayModeHeight: null,
    localPath: await store.videoPath(stowed),
    localSubtitles: localSubs,
  );
}

/// Stall reports waiting for the server to accept them, shared by every player
/// so two controllers overlapping on auto-advance never write the same file
/// (ARGY-331).
final playbackEventQueueProvider = Provider<PlaybackEventQueue>(
  (ref) => PlaybackEventQueue(),
);

/// Sends stall reports left over from a bad link or an earlier run. Called once
/// the server has answered after sign-in, so they land without waiting for the
/// next play. Never throws.
Future<void> flushPlaybackEvents(Ref ref) async {
  try {
    await ref
        .read(playbackEventQueueProvider)
        .flush(ref.read(libraryApiProvider).reportPlaybackEvent);
  } catch (_) {}
}
