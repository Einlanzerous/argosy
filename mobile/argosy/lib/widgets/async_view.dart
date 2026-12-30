import 'package:argosy_api/api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_providers.dart';
import '../api/link_health.dart';
import '../api/transient_error.dart';
import '../features/auth/profile_scope.dart';
import '../theme/argosy_colors.dart';

/// Renders an [AsyncValue]: a centered brass spinner while loading, a friendly
/// error panel (with an optional Retry) on failure, and [builder] on data.
/// Centralizes the loading/error chrome so every async screen reads the same.
class AsyncView<T> extends ConsumerStatefulWidget {
  const AsyncView({
    super.key,
    required this.value,
    required this.builder,
    this.onRetry,
    this.keepStale = false,
  });

  final AsyncValue<T> value;
  final Widget Function(T data) builder;
  final VoidCallback? onRetry;

  /// Keep showing the previous data while a refresh is in flight instead of
  /// swapping the screen for the spinner (ARGY-266). A screen that refetches on
  /// return from the player would otherwise flash a spinner and drop D-pad focus.
  ///
  /// It also keeps the previous data when a refresh *fails* (ARGY-291). Screens
  /// now refetch silently on app resume and on other devices' progress, and a
  /// phone that resumes offline would otherwise trade the page it was showing
  /// for "Couldn't load". A first load that fails still shows the error.
  ///
  /// Only within one profile. After a profile switch the previous data belongs
  /// to someone else, so it is dropped: the spinner while the new load runs, and
  /// the error panel if it fails (ARGY-342).
  final bool keepStale;

  @override
  ConsumerState<AsyncView<T>> createState() => _AsyncViewState<T>();
}

class _AsyncViewState<T> extends ConsumerState<AsyncView<T>> {
  /// The settled data this view last accepted, and the profile epoch it first
  /// saw it under. Data counts as current only for the epoch it first appeared
  /// in: a value first seen under an old epoch never becomes current by this
  /// view merely rebuilding under a new one, whatever order the parent and this
  /// view rebuild in (both are paused while a route covers them).
  AsyncValue<T>? _settled;
  int? _settledAt;

  @override
  Widget build(BuildContext context) {
    final epoch = ref.watch(profileEpochProvider);
    var value = widget.value;
    if (value is AsyncData<T> && !value.isLoading) {
      if (!identical(value, _settled)) {
        _settled = value;
        _settledAt = epoch;
      }
      // Data from before the switch, handed to us again: not this profile's.
      if (_settledAt != epoch) value = AsyncLoading<T>();
    } else if (_settledAt != epoch) {
      // Drop what the previous profile left behind. A failure it carries is
      // kept: it is this profile's, and it is what a first load shows while
      // Riverpod retries.
      value = value.isLoading && value.hasError
          ? AsyncError<T>(value.error!, value.stackTrace!)
          : value.unwrapPrevious();
    }
    final keepStale = widget.keepStale;
    final retry = widget.onRetry;
    // A tap on Retry also probes the link at once when it is degraded
    // (ARGY-349), so the app does not wait out the probe timer for a user who
    // is looking at the panel.
    final onRetry = retry == null
        ? null
        : () {
            ref.read(linkHealthProvider).probeNow();
            retry();
          };
    return value.when(
      skipLoadingOnReload: keepStale,
      skipError: keepStale,
      data: widget.builder,
      loading: () => const _Spinner(),
      // A load is in flight (1) that Riverpod did not start by itself (2): the
      // panel gives way to the spinner until that attempt ends, so a tap on
      // Retry, or a reload the app starts after the link returns, shows
      // something at once. Tests 1 and 2 read the incoming value on purpose: for
      // a view that has not shown data the staleness step above builds a plain
      // AsyncError, which is never loading. Test 3 is this branch itself, the
      // panel being what would render, not `hasValue`: a Library whose load for
      // a new filter failed still holds the old grid as its value but shows the
      // panel (ARGY-351).
      error: (err, _) => widget.value.isLoading && !widget.value.retrying
          ? const _Spinner()
          : _ErrorPanel(
              message: _errorMessage(err),
              onRetry: onRetry,
            ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) => const Center(
        child: CircularProgressIndicator(color: ArgosyColors.accent),
      );
}

/// The panel's line for [err]. A failure the API layer already worded keeps its
/// words; a raw [ApiException] or a transport error that `isTransientError`
/// accepts is worded by [mapApiError], so a dead link reads "Couldn't reach the
/// server" and a 500 "The server had a problem" (ARGY-348). Anything else keeps
/// the generic line.
String _errorMessage(Object err) {
  if (err is ApiFailure) return err.message;
  if (err is ApiException || isTransientError(err)) {
    return mapApiError(err).message;
  }
  return "Something went wrong. Couldn't load this.";
}

class _ErrorPanel extends StatelessWidget {
  const _ErrorPanel({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined,
                size: 48, color: ArgosyColors.faint),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 20),
              OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
            ],
          ],
        ),
      ),
    );
  }
}
