// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../utils/identifier_validation.dart';

/// A Matrix room alias (`#localpart:server_name`).
extension type const RoomAlias(String value) implements String {
  factory RoomAlias.fromParts(String localpart, String domain) =>
      RoomAlias('#$localpart:$domain');

  static RoomAlias? tryParse(String? value) {
    if (value == null || !RoomAlias(value).isValid) return null;
    return RoomAlias(value);
  }

  bool get isValid =>
      isValidSigilIdentifier(value, sigil, serverNameRequired: true);

  String get sigil => '#';

  /// Localpart without leading sigil or server name.
  String get localpart => identifierLocalpart(value, sigil);

  String? get domain => identifierDomain(value);

  String toJson() => value;
}
