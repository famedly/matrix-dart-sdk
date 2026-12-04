// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../utils/identifier_validation.dart';

/// A Matrix device ID.
extension type const DeviceId(String value) implements String {
  static DeviceId? tryParse(String? value) {
    if (value == null || !DeviceId(value).isValid) return null;
    return DeviceId(value);
  }

  bool get isValid => isValidOpaqueIdentifier(value);

  String toJson() => value;
}
