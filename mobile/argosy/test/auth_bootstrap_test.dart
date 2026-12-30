// Launch opens on a saved sign-in without waiting for the session check, and a
// late answer is held to the token and profile it was asked with (ARGY-350).

import 'dart:async';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/token_store.dart';
import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends TokenStore {
  _Store({String? token, String? profile}) : super(const FlutterSecureStorage()) {
    _t = token;
    _p = profile;
  }
  String? _t;
  String? _p;

  @override
  String? get token => _t;
  @override
  String? get profileId => _p;
  @override
  String? get baseUrl => null;
  @override
  bool get hasToken => _t != null && _t!.isNotEmpty;
  @override
  Future<void> load() async {}
  @override
  Future<void> setToken(String? token) async => _t = token;
  @override
  Future<void> clearToken() async => _t = null;
  @override
  Future<void> setProfileId(String? id) async {
    if (id == _p) return;
    _p = id;
    profileGeneration++;
  }
}

Session _session(String user) => Session(
  accountId: 'acc',
  userId: user,
  deviceId: 'dev',
  role: Role.viewer,
  isOwner: false,
);

class _Auth extends AuthApi {
  _Auth() : super(ApiClient());
  final pending = <Completer<Session?>>[];

  @override
  Future<Session?> getCurrentSession({Future<void>? abortTrigger}) {
    final c = Completer<Session?>();
    pending.add(c);
    return c.future;
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

({ProviderContainer c, _Store store, _Auth auth}) _boot({
  String? token = 't1',
  String? profile,
}) {
  final store = _Store(token: token, profile: profile);
  final auth = _Auth();
  final c = ProviderContainer(
    overrides: [
      tokenStoreProvider.overrideWithValue(store),
      authApiProvider.overrideWithValue(auth),
    ],
  );
  addTearDown(c.dispose);
  c.listen(authControllerProvider, (_, _) {});
  return (c: c, store: store, auth: auth);
}

void main() {
  test('a saved sign-in is authenticated before the check answers', () async {
    final t = _boot(profile: 'alice');
    expect(t.c.read(authControllerProvider), AuthStatus.unknown);
    await _settle();
    expect(t.c.read(authControllerProvider), AuthStatus.authenticated);
    expect(t.auth.pending.length, 1, reason: 'the check is still pending');
  });

  test('no saved token goes to pairing without asking the server', () async {
    final t = _boot(token: null);
    await _settle();
    expect(t.c.read(authControllerProvider), AuthStatus.unauthenticated);
    expect(t.auth.pending, isEmpty);
  });

  test('the answer stores the profile and stays signed in', () async {
    final t = _boot(); // no stored profile: an install from before 0.40.1
    await _settle();
    t.auth.pending[0].complete(_session('bob'));
    await _settle();
    expect(t.store.profileId, 'bob');
    expect(t.c.read(authControllerProvider), AuthStatus.authenticated);
  });

  test('a late answer does not overwrite a profile switched meanwhile', () async {
    final t = _boot(profile: 'alice');
    await _settle();
    await t.store.setProfileId('carol'); // in-place switch, same token
    t.auth.pending[0].complete(_session('alice'));
    await _settle();
    expect(t.store.profileId, 'carol');
  });

  test('a late answer for a replaced token stores nothing', () async {
    final t = _boot(profile: 'alice');
    await _settle();
    await t.c.read(authControllerProvider.notifier).signOut();
    await t.store.setToken('t2');
    t.auth.pending[0].complete(_session('alice'));
    await _settle();
    expect(t.store.profileId, isNull);
    expect(t.c.read(authControllerProvider), AuthStatus.unauthenticated);
  });

  test('a 401 for the current token signs the device out', () async {
    final t = _boot(profile: 'alice');
    await _settle();
    t.auth.pending[0].completeError(ApiException(401, 'nope'));
    await _settle();
    expect(t.store.token, isNull);
    expect(t.c.read(authControllerProvider), AuthStatus.unauthenticated);
  });

  test('a late 401 for a replaced token does not sign out the new pairing', () async {
    final t = _boot(profile: 'alice');
    await _settle();
    await t.store.setToken('t2'); // paired again while the check was pending
    t.auth.pending[0].completeError(ApiException(401, 'nope'));
    await _settle();
    expect(t.store.token, 't2');
    expect(t.c.read(authControllerProvider), AuthStatus.authenticated);
  });

  test('a late 401 after a profile switch still signs out the same token', () async {
    final t = _boot(profile: 'alice');
    await _settle();
    await t.store.setProfileId('carol');
    t.auth.pending[0].completeError(ApiException(401, 'nope'));
    await _settle();
    expect(t.store.token, isNull);
    expect(t.c.read(authControllerProvider), AuthStatus.unauthenticated);
  });

  test('a connection failure or a 5xx leaves the device signed in', () async {
    final t = _boot(profile: 'alice');
    await _settle();
    t.auth.pending[0].completeError(ApiException(503, 'down'));
    await _settle();
    expect(t.store.token, 't1');
    expect(t.store.profileId, 'alice');
    expect(t.c.read(authControllerProvider), AuthStatus.authenticated);
  });
}
