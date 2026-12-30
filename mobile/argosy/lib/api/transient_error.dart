import 'dart:async';
import 'dart:io';

import 'package:argosy_api/api.dart';
import 'package:http/http.dart' as http;

import '../features/stow/downloader.dart';

/// Shared by the stow runner and the offline progress queue (ARGY-335): one
/// answer to "was that the connection, or the server's verdict?".
///
/// Whether [error] is the kind of failure another attempt could get past.
///
/// The subtle case is [ApiException]. The generated client reports *transport*
/// failures as `ApiException(400)` — a dead socket, a TLS fault, a refused
/// connection all arrive wearing a 4xx, with the real error tucked into
/// `innerException` (`packages/argosy_api/lib/api_client.dart`). Classifying on
/// the code alone therefore reads every dropped link as a client error and
/// fails the job on the spot, which is precisely the bug this exists to fix.
/// The inner exception is the truth; the code is only trustworthy without one.
bool isTransientError(Object error) {
  if (error is TimeoutException) return true;
  if (error is SocketException || error is TlsException) return true;
  if (error is http.ClientException) return true;
  if (error is DownloadHttpException) {
    return worthAnotherTry(error.statusCode);
  }
  // A transfer that ended without the bytes it promised.
  if (error is HttpException) return true;
  if (error is ApiException) {
    final inner = error.innerException;
    return inner != null
        ? isTransientError(inner)
        : worthAnotherTry(error.code);
  }
  // Everything the runner raises itself is an [ApiFailure], and every one of
  // them is permanent by construction: a package the server says failed, a job
  // it has lost, a plan with nowhere to download from, a device with no room.
  // Another pass re-runs an encode that has already refused.
  return false;
}

bool worthAnotherTry(int status) =>
    status >= HttpStatus.internalServerError ||
    status == HttpStatus.requestTimeout ||
    status == HttpStatus.tooManyRequests;
