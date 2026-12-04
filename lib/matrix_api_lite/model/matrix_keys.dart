// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../matrix_api_lite.dart';

abstract class MatrixSignableKey {
  UserId userId;

  String? get identifier;

  Map<String, String> keys;
  Map<String, Map<String, String>>? signatures;
  Map<String, Object?>? unsigned;

  MatrixSignableKey(this.userId, this.keys, this.signatures, {this.unsigned});

  // This object is used for signing so we need the raw json too
  Map<String, Object?>? _json;

  MatrixSignableKey.fromJson(Map<String, Object?> json)
    : _json = json,
      userId = json['user_id'] as UserId,
      keys = Map<String, String>.from(json['keys'] as Map<String, Object?>),
      // we need to manually copy to ensure that our map is Map<String, Map<String, String>>
      signatures = (() {
        final orig = json.tryGetMap<String, Object?>('signatures');
        final res = <String, Map<String, String>>{};
        for (final entry in (orig?.entries ?? <MapEntry<String, Object?>>[])) {
          final deviceSigs = entry.value;
          if (deviceSigs is Map<String, Object?>) {
            for (final nestedEntry in deviceSigs.entries) {
              final nestedValue = nestedEntry.value;
              if (nestedValue is String) {
                (res[entry.key] ??= <String, String>{})[nestedEntry.key] =
                    nestedValue;
              }
            }
          }
        }
        return res;
      }()),
      unsigned = json.tryGetMap<String, Object?>('unsigned')?.copy();

  Map<String, Object?> toJson() {
    final data = _json ?? <String, Object?>{};
    data['user_id'] = userId;
    data['keys'] = keys;

    if (signatures != null) {
      data['signatures'] = signatures;
    }
    if (unsigned != null) {
      data['unsigned'] = unsigned;
    }
    return data;
  }
}

class MatrixCrossSigningKey extends MatrixSignableKey {
  List<String> usage;

  String? get publicKey => identifier;

  MatrixCrossSigningKey(
    super.userId,
    this.usage,
    super.keys,
    Map<String, Map<String, String>> super.signatures, {
    super.unsigned,
  });

  @override
  String? get identifier => keys.values.first;

  MatrixCrossSigningKey.fromJson(super.json)
    : usage = json.tryGetList<String>('usage') ?? [],
      super.fromJson();

  @override
  Map<String, Object?> toJson() {
    final data = super.toJson();
    data['usage'] = usage;
    return data;
  }
}

class MatrixDeviceKeys extends MatrixSignableKey {
  DeviceId deviceId;
  List<String> algorithms;

  String? get deviceDisplayName =>
      unsigned?.tryGet<String>('device_display_name');

  MatrixDeviceKeys(
    super.userId,
    this.deviceId,
    this.algorithms,
    super.keys,
    Map<String, Map<String, String>> super.signatures, {
    super.unsigned,
  });

  @override
  String? get identifier => deviceId;

  MatrixDeviceKeys.fromJson(super.json)
    : algorithms = json.tryGetList<String>('algorithms') ?? [],
      deviceId = json['device_id'] as DeviceId,
      super.fromJson();

  @override
  Map<String, Object?> toJson() {
    final data = super.toJson();
    data['device_id'] = deviceId;
    data['algorithms'] = algorithms;
    return data;
  }
}
