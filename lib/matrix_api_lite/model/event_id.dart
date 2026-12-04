// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../utils/identifier_validation.dart';

/// A Matrix event ID (`$opaque_id` or historical `$localpart:server_name`).
extension type const EventId(String value) implements String {
  factory EventId.fromParts(String localpart, [String? domain]) {
    final str = domain == null ? '\$$localpart' : '\$$localpart:$domain';
    return EventId(str);
  }

  static EventId? tryParse(String? value) {
    if (value == null || !EventId(value).isValid) return null;
    return EventId(value);
  }

  bool get isValid =>
      isValidSigilIdentifier(value, sigil, serverNameRequired: false);

  String get sigil => r'$';

  /// Localpart without leading sigil or server name.
  String get localpart => identifierLocalpart(value, sigil);

  /// Server name, or `null` for modern room v3+ event IDs.
  String? get domain => identifierDomain(value);

  String toJson() => value;
}
