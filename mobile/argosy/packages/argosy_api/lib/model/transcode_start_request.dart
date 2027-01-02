//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class TranscodeStartRequest {
  /// Returns a new [TranscodeStartRequest] instance.
  TranscodeStartRequest({
    this.startAt,
    this.hevc,
    this.hevcHardware,
    this.minHeight,
    this.maxHeight,
    this.burnInSubtitle,
    this.quality,
    this.forceTranscode,
  });

  /// Seek offset in seconds (default 0).
  ///
  /// Please note: This property should have been non-nullable! Since the specification file
  /// does not include a default value (using the "default:" property), however, the generated
  /// source code must fall back to having a nullable type.
  /// Consider adding a "default:" property in the specification file to hide this note.
  ///
  double? startAt;

  /// Whether the client can play HEVC (H.265) in fMP4/MSE — detected via MediaSource.isTypeSupported. When true, an HEVC source is remuxed (copied) at native resolution including 4K instead of being re-encoded to H.264 1080p, and re-encodes of >1080p sources target HEVC. Defaults to false (H.264 only). 
  ///
  /// Please note: This property should have been non-nullable! Since the specification file
  /// does not include a default value (using the "default:" property), however, the generated
  /// source code must fall back to having a nullable type.
  /// Consider adding a "default:" property in the specification file to hide this note.
  ///
  bool? hevc;

  /// Whether this client decodes 10-bit HEVC (Main 10) at 2160p in hardware. Two kinds of client assert it, and they mean different things. A browser sends MediaCapabilities.decodingInfo's view — both `smooth` and `powerEfficient` — which is asymmetric: false is meaningful (the device has recorded decode stats and they are bad), while true is weak, because browsers report any supported configuration as smooth and powerEfficient until stats have been recorded on the device. A native client (Android phone or TV) sends MediaCodecInfo's answer — a hardware-accelerated HEVC decoder that lists Main 10 and supports 3840×2160 — which is a strong signal; iOS has no equivalent query in the app and sends false. The server's reading is the same for both: true permits a 10-bit HEVC source to keep its bit depth and HDR above 1080p as a copy at native resolution (ARGY-178), and absent or false re-encodes to 8-bit, which is the pre-ARGY-178 behaviour. 
  ///
  /// Please note: This property should have been non-nullable! Since the specification file
  /// does not include a default value (using the "default:" property), however, the generated
  /// source code must fall back to having a nullable type.
  /// Consider adding a "default:" property in the specification file to hide this note.
  ///
  bool? hevcHardware;

  /// Lowest ladder rung the client wants, in pixels of height. Rungs below it are not encoded or advertised, unless nothing at or above it survives the cap, in which case the highest surviving rung is kept — so minHeight is a soft floor and the result is never empty. Omit for the full ladder; either hint may be sent alone (a TV sends both equal to its display mode height). Ignored on a remux, which copies one variant, and ignored when a quality level is set. A present value that is not a positive integer is a 400, as is minHeight greater than maxHeight. (ARGY-179) 
  ///
  /// Minimum value: 1
  ///
  /// Please note: This property should have been non-nullable! Since the specification file
  /// does not include a default value (using the "default:" property), however, the generated
  /// source code must fall back to having a nullable type.
  /// Consider adding a "default:" property in the specification file to hide this note.
  ///
  int? minHeight;

  /// Highest rung the client can display, in pixels of height. Rungs above it are not encoded or advertised (a 1080p output never receives a 2160 rung), except that the lowest rung available for the source is always kept, so a cap below the ladder still receives that rung — the one case the client gets more than it asked for, because nothing smaller exists. A cap between two rungs resolves to the rung just below it. Omit for no cap. Ignored on a remux, and ignored when a quality level is set. A present value that is not a positive integer is a 400. (ARGY-179) 
  ///
  /// Minimum value: 1
  ///
  /// Please note: This property should have been non-nullable! Since the specification file
  /// does not include a default value (using the "default:" property), however, the generated
  /// source code must fall back to having a nullable type.
  /// Consider adding a "default:" property in the specification file to hide this note.
  ///
  int? maxHeight;

  /// Id of an image-based subtitle track (a SubtitleTrack with burnIn true, e.g. \"burn:6\") to draw into the video frames. Image subtitles are bitmaps, so there is no WebVTT to hand a <track> element and the only way to show them is to paint them into the picture during the encode (ARGY-59). Doing so forces a full re-encode — the video stream can no longer be copied — and the result cannot be switched off without restarting the session, so send it only when the viewer picks such a track explicitly. Unset (the default) burns in nothing. An id that isn't an image subtitle stream of this item is a 400. 
  ///
  /// Please note: This property should have been non-nullable! Since the specification file
  /// does not include a default value (using the "default:" property), however, the generated
  /// source code must fall back to having a nullable type.
  /// Consider adding a "default:" property in the specification file to hide this note.
  ///
  String? burnInSubtitle;

  /// Quality level (ARGY-235). Absent, null and \"auto\" all mean auto: the server decides as it always has, which may be an untouched copy at the source bitrate. \"medium\" and \"low\" ask for a smaller stream and force a re-encode to one H.264 rung whatever the source is and whatever `hevc` says: medium is 720p at about 3 Mbps, low is 360p at about 0.7 Mbps with 64 kbps audio. A source shorter than the level gets its own height, never an upscale. minHeight and maxHeight are still validated but ignored for a level, and the session's `rungs` reports the height that will be encoded. Any other value is a 400. Low needs about 0.85 Mbps of link once the audio and container overhead are counted. 
  TranscodeStartRequestQualityEnum? quality;

  /// Re-encode the video even when it could be copied. Sent by a client that could not buffer the copied stream: a copy cuts segments only on the source's keyframes, so a long GOP at a high bitrate yields a segment larger than a browser's media buffer accepts, and the player would fetch it forever (ARGY-355). The re-encode uses the automatic ladder for this client, so `hevc`, `minHeight` and `maxHeight` apply as on any transcode. No effect with a quality level or `burnInSubtitle`, which already re-encode. Absent, null and false all leave the decision to the server. 
  ///
  /// Please note: This property should have been non-nullable! Since the specification file
  /// does not include a default value (using the "default:" property), however, the generated
  /// source code must fall back to having a nullable type.
  /// Consider adding a "default:" property in the specification file to hide this note.
  ///
  bool? forceTranscode;

  @override
  bool operator ==(Object other) => identical(this, other) || other is TranscodeStartRequest &&
    other.startAt == startAt &&
    other.hevc == hevc &&
    other.hevcHardware == hevcHardware &&
    other.minHeight == minHeight &&
    other.maxHeight == maxHeight &&
    other.burnInSubtitle == burnInSubtitle &&
    other.quality == quality &&
    other.forceTranscode == forceTranscode;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (startAt == null ? 0 : startAt!.hashCode) +
    (hevc == null ? 0 : hevc!.hashCode) +
    (hevcHardware == null ? 0 : hevcHardware!.hashCode) +
    (minHeight == null ? 0 : minHeight!.hashCode) +
    (maxHeight == null ? 0 : maxHeight!.hashCode) +
    (burnInSubtitle == null ? 0 : burnInSubtitle!.hashCode) +
    (quality == null ? 0 : quality!.hashCode) +
    (forceTranscode == null ? 0 : forceTranscode!.hashCode);

  @override
  String toString() => 'TranscodeStartRequest[startAt=$startAt, hevc=$hevc, hevcHardware=$hevcHardware, minHeight=$minHeight, maxHeight=$maxHeight, burnInSubtitle=$burnInSubtitle, quality=$quality, forceTranscode=$forceTranscode]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
    if (this.startAt != null) {
      json[r'startAt'] = this.startAt;
    } else {
      json[r'startAt'] = null;
    }
    if (this.hevc != null) {
      json[r'hevc'] = this.hevc;
    } else {
      json[r'hevc'] = null;
    }
    if (this.hevcHardware != null) {
      json[r'hevcHardware'] = this.hevcHardware;
    } else {
      json[r'hevcHardware'] = null;
    }
    if (this.minHeight != null) {
      json[r'minHeight'] = this.minHeight;
    } else {
      json[r'minHeight'] = null;
    }
    if (this.maxHeight != null) {
      json[r'maxHeight'] = this.maxHeight;
    } else {
      json[r'maxHeight'] = null;
    }
    if (this.burnInSubtitle != null) {
      json[r'burnInSubtitle'] = this.burnInSubtitle;
    } else {
      json[r'burnInSubtitle'] = null;
    }
    if (this.quality != null) {
      json[r'quality'] = this.quality;
    } else {
      json[r'quality'] = null;
    }
    if (this.forceTranscode != null) {
      json[r'forceTranscode'] = this.forceTranscode;
    } else {
      json[r'forceTranscode'] = null;
    }
    return json;
  }

  /// Returns a new [TranscodeStartRequest] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static TranscodeStartRequest? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        return true;
      }());

      return TranscodeStartRequest(
        startAt: mapValueOfType<double>(json, r'startAt'),
        hevc: mapValueOfType<bool>(json, r'hevc'),
        hevcHardware: mapValueOfType<bool>(json, r'hevcHardware'),
        minHeight: mapValueOfType<int>(json, r'minHeight'),
        maxHeight: mapValueOfType<int>(json, r'maxHeight'),
        burnInSubtitle: mapValueOfType<String>(json, r'burnInSubtitle'),
        quality: TranscodeStartRequestQualityEnum.fromJson(json[r'quality']),
        forceTranscode: mapValueOfType<bool>(json, r'forceTranscode'),
      );
    }
    return null;
  }

  static List<TranscodeStartRequest> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <TranscodeStartRequest>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = TranscodeStartRequest.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, TranscodeStartRequest> mapFromJson(dynamic json) {
    final map = <String, TranscodeStartRequest>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = TranscodeStartRequest.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of TranscodeStartRequest-objects as value to a dart map
  static Map<String, List<TranscodeStartRequest>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<TranscodeStartRequest>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = TranscodeStartRequest.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
  };
}

/// Quality level (ARGY-235). Absent, null and \"auto\" all mean auto: the server decides as it always has, which may be an untouched copy at the source bitrate. \"medium\" and \"low\" ask for a smaller stream and force a re-encode to one H.264 rung whatever the source is and whatever `hevc` says: medium is 720p at about 3 Mbps, low is 360p at about 0.7 Mbps with 64 kbps audio. A source shorter than the level gets its own height, never an upscale. minHeight and maxHeight are still validated but ignored for a level, and the session's `rungs` reports the height that will be encoded. Any other value is a 400. Low needs about 0.85 Mbps of link once the audio and container overhead are counted. 
class TranscodeStartRequestQualityEnum {
  /// Instantiate a new enum with the provided [value].
  const TranscodeStartRequestQualityEnum._(this.value);

  /// The underlying value of this enum member.
  final String value;

  @override
  String toString() => value;

  String toJson() => value;

  static const auto = TranscodeStartRequestQualityEnum._(r'auto');
  static const medium = TranscodeStartRequestQualityEnum._(r'medium');
  static const low = TranscodeStartRequestQualityEnum._(r'low');

  /// List of all possible values in this [enum][TranscodeStartRequestQualityEnum].
  static const values = <TranscodeStartRequestQualityEnum>[
    auto,
    medium,
    low,
  ];

  static TranscodeStartRequestQualityEnum? fromJson(dynamic value) => TranscodeStartRequestQualityEnumTypeTransformer().decode(value);

  static List<TranscodeStartRequestQualityEnum> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <TranscodeStartRequestQualityEnum>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = TranscodeStartRequestQualityEnum.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }
}

/// Transformation class that can [encode] an instance of [TranscodeStartRequestQualityEnum] to String,
/// and [decode] dynamic data back to [TranscodeStartRequestQualityEnum].
class TranscodeStartRequestQualityEnumTypeTransformer {
  factory TranscodeStartRequestQualityEnumTypeTransformer() => _instance ??= const TranscodeStartRequestQualityEnumTypeTransformer._();

  const TranscodeStartRequestQualityEnumTypeTransformer._();

  String encode(TranscodeStartRequestQualityEnum data) => data.value;

  /// Decodes a [dynamic value][data] to a TranscodeStartRequestQualityEnum.
  ///
  /// If [allowNull] is true and the [dynamic value][data] cannot be decoded successfully,
  /// then null is returned. However, if [allowNull] is false and the [dynamic value][data]
  /// cannot be decoded successfully, then an [UnimplementedError] is thrown.
  ///
  /// The [allowNull] is very handy when an API changes and a new enum value is added or removed,
  /// and users are still using an old app with the old code.
  TranscodeStartRequestQualityEnum? decode(dynamic data, {bool allowNull = true}) {
    if (data != null) {
      switch (data) {
        case r'auto': return TranscodeStartRequestQualityEnum.auto;
        case r'medium': return TranscodeStartRequestQualityEnum.medium;
        case r'low': return TranscodeStartRequestQualityEnum.low;
        default:
          if (!allowNull) {
            throw ArgumentError('Unknown enum value to decode: $data');
          }
      }
    }
    return null;
  }

  /// Singleton [TranscodeStartRequestQualityEnumTypeTransformer] instance.
  static TranscodeStartRequestQualityEnumTypeTransformer? _instance;
}


