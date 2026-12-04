// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../utils/identifier_validation.dart';

/// A Matrix room ID (`!localpart:server_name` or domainless `!opaque_id`).
extension type const RoomId(String value) implements String {
  factory RoomId.fromParts(String localpart, [String? domain]) {
    final str = domain == null ? '!$localpart' : '!$localpart:$domain';
    return RoomId(str);
  }

  static RoomId? tryParse(String? value) {
    if (value == null || !RoomId(value).isValid) return null;
    return RoomId(value);
  }

  bool get isValid =>
      isValidSigilIdentifier(value, sigil, serverNameRequired: false);

  String get sigil => '!';

  /// Localpart without leading sigil or server name.
  String get localpart => identifierLocalpart(value, sigil);

  /// Server name, or `null` for domainless room IDs (room v12).
  String? get domain => identifierDomain(value);

  String toJson() => value;
}
