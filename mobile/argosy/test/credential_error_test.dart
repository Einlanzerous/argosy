import 'dart:io';

import 'package:argosy/features/auth/auth_controller.dart';
import 'package:argosy_api/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a 401 from a credential endpoint is a wrong password, not an expiry', () {
    final failure = AuthController.mapCredentialError(
      ApiException(401, 'invalid credentials'),
    );
    expect(failure.message, 'Incorrect email or password.');
    expect(failure.statusCode, 401);
  });

  test('other failures keep the generic mapping', () {
    final failure = AuthController.mapCredentialError(ApiException(500, 'x'));
    expect(failure.message, 'The server had a problem. Try again shortly.');
  });

  test('a wrong admin password on profile switch reads as a wrong password', () {
    final failure = AuthController.mapSwitchProfileError(
      ApiException(403, 'forbidden'),
    );
    expect(failure.message, 'Incorrect password.');
    expect(failure.statusCode, 403);
  });

  test('other profile-switch failures keep the generic mapping', () {
    final failure = AuthController.mapSwitchProfileError(ApiException(500, 'x'));
    expect(failure.message, 'The server had a problem. Try again shortly.');
  });

  test('a dropped connection is not a server answer', () {
    final failure = AuthController.mapCredentialError(
      ApiException.withInner(
        400,
        'Socket operation failed: POST /x',
        const SocketException('refused'),
        StackTrace.empty,
      ),
    );
    expect(failure.message, startsWith("Couldn't reach the server"));
    expect(failure.statusCode, isNull);
  });

  test('a reply the client could not decode is a server problem', () {
    final failure = AuthController.mapCredentialError(
      ApiException.withInner(
        500,
        'Exception during deserialization.',
        const FormatException('bad'),
        StackTrace.empty,
      ),
    );
    expect(failure.message, 'The server had a problem. Try again shortly.');
    expect(failure.statusCode, 500);
  });
}
