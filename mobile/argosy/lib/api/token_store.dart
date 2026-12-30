import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Compile-time default server address, e.g.
/// `flutter run --dart-define=ARGOSY_BASE_URL=http://10.0.0.20:8097`. Empty in
/// release builds, where pairing is the only source.
const kEnvBaseUrl = String.fromEnvironment('ARGOSY_BASE_URL');

/// The address to talk to: what pairing stored, else the compile-time default.
///
/// Shared rather than restated, because more than one isolate needs the same
/// answer. The download service resolving this differently from the UI is not a
/// theoretical drift — it shipped: the service read the stored value alone and
/// failed every stow with "this device is not paired with a server" on a device
/// that was paired and working, because its address came from the dart-define
/// (ARGY-201).
String resolveBaseUrl(String? stored) =>
    (stored != null && stored.isNotEmpty) ? stored : kEnvBaseUrl;

/// Persists the device bearer token + the household server base URL, with an
/// in-memory cache so they can be read synchronously.
///
/// The sync [token] getter matters: the generated client's bearer auth takes a
/// `String Function()` provider that runs per-request, so the live token has to
/// be readable without awaiting. Call [load] once at startup to hydrate the
/// cache from secure storage.
class TokenStore {
  TokenStore(this._storage);

  final FlutterSecureStorage _storage;

  static const _kToken = 'argosy.deviceToken';
  static const _kBaseUrl = 'argosy.baseUrl';
  static const _kInstallId = 'argosy.installId';
  static const _kProfileId = 'argosy.profileId';

  String? _token;
  String? _baseUrl;
  String? _installId;
  String? _profileId;

  /// Current device token, or null when signed out. Synchronous (cached).
  String? get token => _token;

  /// Household server base URL (scheme + host[:port], no `/api/v1`), or null.
  String? get baseUrl => _baseUrl;

  /// The profile this device last knew itself to be acting as (ARGY-343), or
  /// null when it has not learned one. The server decides; this is what the
  /// device knows while it cannot ask, e.g. to say whose offline progress an
  /// entry is.
  String? get profileId => _profileId;

  bool get hasToken => _token != null && _token!.isNotEmpty;

  /// Hydrate the in-memory cache from secure storage. Call once at startup.
  Future<void> load() async {
    _token = await _storage.read(key: _kToken);
    _baseUrl = await _storage.read(key: _kBaseUrl);
    _installId = await _storage.read(key: _kInstallId);
    _profileId = await _storage.read(key: _kProfileId);
  }

  /// A stable per-install id, minted once and persisted across re-pairs (and
  /// sign-outs — [clearToken] never touches it) so re-registering this device
  /// updates its existing Fleet row instead of spawning a duplicate (ARGY-99).
  Future<String> ensureInstallId() async {
    final existing = _installId;
    if (existing != null && existing.isNotEmpty) return existing;
    final id = _randomUuidV4();
    _installId = id;
    await _storage.write(key: _kInstallId, value: id);
    return id;
  }

  Future<void> setToken(String? token) async {
    _token = token;
    if (token == null || token.isEmpty) {
      await _storage.delete(key: _kToken);
    } else {
      await _storage.write(key: _kToken, value: token);
    }
  }

  /// Moves each time the remembered profile changes, so an answer to "who am
  /// I?" that was asked before a change can tell it has been overtaken.
  int profileGeneration = 0;

  Future<void> setProfileId(String? id) async {
    if (id == _profileId) return;
    _profileId = id;
    profileGeneration++;
    if (id == null || id.isEmpty) {
      await _storage.delete(key: _kProfileId);
    } else {
      await _storage.write(key: _kProfileId, value: id);
    }
  }

  Future<void> setBaseUrl(String? baseUrl) async {
    _baseUrl = baseUrl;
    if (baseUrl == null || baseUrl.isEmpty) {
      await _storage.delete(key: _kBaseUrl);
    } else {
      await _storage.write(key: _kBaseUrl, value: baseUrl);
    }
  }

  /// Clear the token (sign-out). The server base URL and install id are
  /// intentionally kept — both outlive a single session.
  Future<void> clearToken() => setToken(null);
}

/// A random RFC-4122 v4 UUID built from [Random.secure]; avoids pulling in a
/// uuid package just for an opaque install id.
String _randomUuidV4() {
  final rng = Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
