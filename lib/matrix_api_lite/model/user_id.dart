// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../utils/identifier_validation.dart';

/// A Matrix user ID (`@localpart:server_name`).
extension type const UserId(String value) implements String {
  factory UserId.fromParts(String localpart, String domain) =>
      UserId('@$localpart:$domain');

  static UserId? tryParse(String? value) {
    if (value == null || !UserId(value).isValid) return null;
    return UserId(value);
  }

  bool get isValid =>
      isValidSigilIdentifier(value, sigil, serverNameRequired: true);

  String get sigil => '@';

  /// Localpart without leading sigil or server name.
  String get localpart => identifierLocalpart(value, sigil);

  String? get domain => identifierDomain(value);

  String toJson() => value;
}
