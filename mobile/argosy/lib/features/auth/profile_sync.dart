import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/api_providers.dart';

/// Asks the server which profile this device is acting as, remembers the answer
/// in the token store, and returns it (ARGY-343).
///
/// The answer is stored only if the device still holds the token the question
/// was asked with and the remembered profile has not moved since (an in-place
/// switch that completed meanwhile is newer than this answer). A sign-out and new pairing while the request was in flight
/// would otherwise label the new pairing with the previous profile. The answer
/// is returned either way, for a caller that wants it for its own request.
Future<String?> fetchAndStoreProfile(Ref ref) async {
  final store = ref.read(tokenStoreProvider);
  final token = store.token;
  final generation = store.profileGeneration;
  final session = await ref.read(authApiProvider).getCurrentSession();
  final id = session?.userId;
  if (store.token == token && store.profileGeneration == generation) {
    await store.setProfileId(id);
  }
  return id;
}
