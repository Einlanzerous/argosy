// The device's remembered profile follows the server, and never an answer meant
// for a previous token (ARGY-343).

import 'dart:async';
import 'dart:io';

import 'package:argosy/api/api_providers.dart';
import 'package:argosy/api/token_store.dart';
import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy/features/stow/stow_controller.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends TokenStore {
  _Store() : super(const FlutterSecureStorage());
  String? _t;
  String? _p;

  @override
  String? get token => _t;
  @override
  String? get profileId => _p;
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

/// Answers `/auth/session` from a queue of completers, so a test decides which
/// request is answered when.
class _Auth extends AuthApi {
  _Auth() : super(ApiClient());
  final pending = <Completer<Session?>>[];
  Session? immediate;

  @override
  Future<Session?> getCurrentSession({Future<void>? abortTrigger}) {
    final i = immediate;
    if (i != null) return Future.value(i);
    final c = Completer<Session?>();
    pending.add(c);
    return c.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a late answer for the old token does not label the new pairing', () async {
    final store = _Store();
    final auth = _Auth();
    final c = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(store),
        authApiProvider.overrideWithValue(auth),
      ],
    );
    addTearDown(c.dispose);
    final ctl = c.read(authControllerProvider.notifier);

    await ctl.adoptToken('t1'); // asks who this is; not answered yet
    await ctl.signOut();
    await ctl.adoptToken('t2'); // asks again
    expect(auth.pending.length, 2);

    auth.pending[0].complete(_session('alice')); // for t1, arrives late
    await Future<void>.delayed(Duration.zero);
    expect(store.profileId, isNot('alice'));

    auth.pending[1].complete(_session('bob'));
    await Future<void>.delayed(Duration.zero);
    expect(store.profileId, 'bob');
  });

  test('a drain stores the profile the server says is active', () async {
    final dir = await Directory.systemTemp.createTemp('argosy-sync-test');
    addTearDown(() => dir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );
    final store = _Store().._p = 'alice';
    final auth = _Auth()..immediate = _session('bob');
    final c = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(store),
        authApiProvider.overrideWithValue(auth),
      ],
    );
    addTearDown(c.dispose);

    final q = c.read(offlineProgressQueueProvider);
    await q.enqueue(itemId: 'film', positionSeconds: 5); // as alice
    await q.flush(c.read(libraryApiProvider));
    expect(store.profileId, 'bob', reason: 'new entries must not keep Alice');
  });
}
