// The silence-limit table (ARGY-348) against the API contract: every operation
// in proto/openapi/argosy.yaml is classified by method and path, and the named
// classes are exactly the ones the plan lists.

import 'dart:io';

import 'package:argosy/api/request_limits.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

const _methods = ['get', 'post', 'put', 'patch', 'delete'];

/// operationId -> (method, a concrete path for its template).
Map<String, (String, String)> _operations() {
  final spec = loadYaml(
    File('../../proto/openapi/argosy.yaml').readAsStringSync(),
  ) as YamlMap;
  final ops = <String, (String, String)>{};
  (spec['paths'] as YamlMap).forEach((path, item) {
    for (final method in _methods) {
      final op = (item as YamlMap)[method];
      if (op == null) continue;
      final id = (op as YamlMap)['operationId'] as String?;
      if (id == null) throw StateError('$method $path has no operationId');
      final concrete = (path as String).replaceAll(RegExp(r'\{[^}]+\}'), 'abc');
      if (ops.containsKey(id)) throw StateError('duplicate $id');
      ops[id] = (method.toUpperCase(), concrete);
    }
  });
  return ops;
}

void main() {
  final ops = _operations();
  RequestClass classOf(String id) {
    final (method, path) = ops[id]!;
    return classifyRequest(method, path);
  }

  test('the contract is read in full', () {
    expect(ops.length, greaterThanOrEqualTo(77));
    for (final id in [
      'ping', 'getHealth', 'startTranscode', 'getSubtitle', 'listSubtitles',
      'stowItem', 'listStowJobs', 'getStowJob', 'deleteStowJob', 'getStowFile',
      'beaconStream', 'streamItem', 'getTranscodeFile',
    ]) {
      expect(ops.containsKey(id), isTrue, reason: '$id missing from the spec');
    }
  });

  test('exactly eight operations have no limit', () {
    final unlimited = ops.keys
        .where((id) => classOf(id) == RequestClass.unlimited)
        .toSet();
    expect(unlimited, {
      'stowItem', 'listStowJobs', 'getStowJob', 'deleteStowJob',
      'getStowFile', 'beaconStream', 'streamItem', 'getTranscodeFile',
    });
  });

  test('the named classes', () {
    expect(classOf('ping'), RequestClass.probe);
    expect(classOf('getHealth'), RequestClass.probe);
    expect(classOf('startTranscode'), RequestClass.sessionStart);
    expect(classOf('getSubtitle'), RequestClass.subtitleFetch);
    expect(classOf('listSubtitles'), RequestClass.subtitleList);
    // Neighbours that share a prefix with a named one fall to the defaults.
    expect(classOf('listTranscodeSessions'), RequestClass.catalog);
    expect(classOf('getTranscodeCapabilities'), RequestClass.catalog);
    expect(classOf('stopTranscode'), RequestClass.write);
    expect(classOf('getMediaItem'), RequestClass.catalog);
    expect(classOf('getPlaybackInfo'), RequestClass.catalog);
    expect(classOf('getProgress'), RequestClass.catalog);
    expect(classOf('reportProgress'), RequestClass.write);
  });

  test('every other GET is catalog, every other method a write', () {
    const named = {
      'ping', 'getHealth', 'startTranscode', 'getSubtitle', 'listSubtitles',
      'stowItem', 'listStowJobs', 'getStowJob', 'deleteStowJob',
      'getStowFile', 'beaconStream', 'streamItem', 'getTranscodeFile',
    };
    for (final entry in ops.entries) {
      if (named.contains(entry.key)) continue;
      final (method, _) = entry.value;
      expect(
        classOf(entry.key),
        method == 'GET' ? RequestClass.catalog : RequestClass.write,
        reason: entry.key,
      );
    }
  });

  test('production limits', () {
    const l = RequestLimits.production;
    expect(l.forClass(RequestClass.probe), const Duration(seconds: 3));
    expect(l.forClass(RequestClass.sessionStart), const Duration(seconds: 30));
    expect(
      l.forClass(RequestClass.subtitleFetch),
      const Duration(seconds: 120),
    );
    expect(l.forClass(RequestClass.subtitleList), const Duration(seconds: 30));
    expect(l.forClass(RequestClass.unlimited), isNull);
    expect(l.forClass(RequestClass.write), const Duration(seconds: 10));
    expect(l.forClass(RequestClass.catalog), const Duration(seconds: 8));
  });

  test('a server mounted under a prefix classifies the same', () {
    expect(
      classifyRequest('GET', '/media/api/v1/ping'),
      RequestClass.probe,
    );
    expect(
      classifyRequest('GET', '/media/api/v1/items/x/stream'),
      RequestClass.unlimited,
    );
  });
}
