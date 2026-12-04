// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../../matrix_api_lite.dart';

class DehydratedDevice {
  DeviceId deviceId;
  Map<String, dynamic>? deviceData;

  DehydratedDevice({required this.deviceId, this.deviceData});

  DehydratedDevice.fromJson(Map<String, dynamic> json)
    : deviceId = json['device_id'] as DeviceId,
      deviceData = (json['device_data'] as Map<String, dynamic>?)?.copy();

  Map<String, dynamic> toJson() {
    return {
      'device_id': deviceId,
      if (deviceData != null) 'device_data': deviceData,
    };
  }
}
