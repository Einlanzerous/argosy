import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/account_providers.dart';
import '../beacon/beacon_providers.dart';
import '../detail/detail_providers.dart';
import '../home/home_providers.dart';
import '../library/library_controller.dart';
import '../player/player_providers.dart';
import '../search/search_providers.dart';
import '../settings/settings_controller.dart';

/// Which profile this device is acting as, as a counter: it moves every time the
/// device's profile binding may have changed (an in-place switch, sign-out, a
/// new pairing). The value means nothing; only a change does.
///
/// `AsyncView` reads it to tell a refresh within one profile, whose previous
/// data is still the right thing to show, from a reload after a switch, whose
/// previous data belongs to someone else (ARGY-342).
class ProfileEpoch extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final profileEpochProvider = NotifierProvider<ProfileEpoch, int>(
  ProfileEpoch.new,
);

/// The device's profile binding changed: forget everything keyed to the old one.
///
/// Moves [profileEpochProvider] and invalidates every provider that holds
/// per-profile data. An invalidated provider rebuilds and an answer still in
/// flight for the old build is discarded, so a slow request from before the
/// switch cannot land in the new profile's screens. A provider that holds
/// per-profile data belongs in this list.
void resetProfileScopedData(Ref ref) {
  ref.read(profileEpochProvider.notifier).bump();
  ref.invalidate(homeDataProvider);
  ref.invalidate(seriesDetailProvider);
  ref.invalidate(movieDetailProvider);
  ref.invalidate(libraryResultsProvider);
  ref.invalidate(libraryFacetsProvider);
  ref.invalidate(searchResultsProvider);
  ref.invalidate(playerSetupProvider);
  ref.invalidate(settingsControllerProvider);
  ref.invalidate(currentSessionProvider);
  ref.invalidate(accountProfilesProvider);
  ref.invalidate(fleetDevicesProvider);
  ref.invalidate(selfDeviceIdProvider);
}
