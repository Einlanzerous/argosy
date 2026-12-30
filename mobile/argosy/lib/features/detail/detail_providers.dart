import 'package:argosy_api/api.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import '../../api/api_providers.dart';
import '../../api/transient_error.dart';
import '../../router/app_router.dart';
import '../auth/profile_scope.dart';

/// A movie's detail plus its saved play state (for Resume vs Play).
typedef MovieDetailData = ({MediaItemDetail detail, PlayState? progress});

/// The last saved position each film page read, by profile and item, so a
/// reload in which only the progress call fails keeps Resume instead of turning
/// it into Play (ARGY-349). The key carries the profile epoch, which moves on
/// every profile switch, so one profile's position is never shown as another's.
final _lastProgressProvider = Provider<Map<String, PlayState>>((ref) => {});

// Riverpod's retry is off on the detail providers (ARGY-351), as on Home.
final movieDetailProvider =
    FutureProvider.autoDispose
        .family<MovieDetailData, String>(retry: (_, _) => null, (ref, id) async {
  final api = ref.watch(libraryApiProvider);
  final known = ref.read(_lastProgressProvider);
  final key = '${ref.read(profileEpochProvider)}/$id';
  final detail = await api.getMediaItem(id);
  if (detail == null) throw const ApiFailure('Not found.', statusCode: 404);
  PlayState? progress;
  try {
    progress = await api.getProgress(id);
    if (progress == null) {
      known.remove(key);
    } else {
      known[key] = progress;
    }
  } catch (e) {
    // A failure to reach the server says nothing about the position, so the
    // last one read stays. Any other answer, a 404 for "never played" among
    // them, is the server's word and the page shows no progress.
    if (isTransientError(e)) {
      progress = known[key];
    } else {
      known.remove(key);
    }
  }
  return (detail: detail, progress: progress);
});

final seriesDetailProvider =
    FutureProvider.autoDispose
        .family<SeriesDetail, String>(retry: (_, _) => null, (ref, id) async {
  final detail = await ref.watch(libraryApiProvider).getSeries(id);
  if (detail == null) throw const ApiFailure('Not found.', statusCode: 404);
  return detail;
});

/// Opens the player over a detail screen and refetches [detail] when it pops
/// (ARGY-266). The detail route stays mounted beneath the full-screen player, so
/// without this its autoDispose provider is never re-read and episodes you just
/// watched keep showing as unwatched.
///
/// The invalidate happens after the player pops, and the screens render with
/// `AsyncView(keepStale: true)`, so the existing content stays up while the
/// refetch runs. Uses the container, not a `WidgetRef`: the screen may have been
/// disposed while the player was open, and the container outlives it.
Future<void> openPlayerThenRefresh(
  BuildContext context,
  ProviderOrFamily detail,
  String itemId, {
  bool resume = false,
  bool startOver = false,
}) async {
  final container = ProviderScope.containerOf(context);
  await openPlayer(context, itemId, resume: resume, startOver: startOver);
  container.invalidate(detail);
}
