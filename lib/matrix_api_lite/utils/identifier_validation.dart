// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

final _serverNamePattern = RegExp(
  r'^(?:\[([0-9A-Fa-f:.]{2,45})\]|([A-Za-z0-9.-]+))(?::[0-9]{1,5})?$',
);
final _digits = RegExp(r'^[0-9]+$');

bool isValidServerName(String serverName) {
  if (serverName.isEmpty) return false;
  final match = _serverNamePattern.firstMatch(serverName);
  if (match == null) return false;
  final ipv6 = match.group(1);
  if (ipv6 != null) {
    try {
      Uri.parseIPv6Address(ipv6);
      return true;
    } on FormatException {
      return false;
    } on IndexError {
      // Dart throws this instead of FormatException for some overfull literals.
      return false;
    }
  }
  final octets = match.group(2)!.split('.');
  if (octets.length == 4 && octets.every(_digits.hasMatch)) {
    return octets.every(
      (octet) => octet.length <= 3 && int.parse(octet) <= 255,
    );
  }
  return true;
}

bool isValidOpaqueIdentifier(String value) {
  if (value.isEmpty || value.length > 255) return false;
  // `runes` merges valid surrogate pairs, so only unpaired ones land in range.
  if (value.runes.any(
    (rune) => rune == 0 || (rune >= 0xD800 && rune <= 0xDFFF),
  )) {
    return false;
  }
  return utf8.encode(value).length <= 255;
}

bool isValidSigilIdentifier(
  String value,
  String sigil, {
  required bool serverNameRequired,
}) {
  if (!isValidOpaqueIdentifier(value) || !value.startsWith(sigil)) return false;
  final colonIndex = value.indexOf(':');
  if (colonIndex != -1) {
    return isValidServerName(value.substring(colonIndex + 1));
  }
  return !serverNameRequired && value.length > sigil.length;
}

String identifierLocalpart(String value, String sigil) {
  final start = value.startsWith(sigil) ? sigil.length : 0;
  final colonIndex = value.indexOf(':', start);
  return colonIndex == -1
      ? value.substring(start)
      : value.substring(start, colonIndex);
}

String? identifierDomain(String value) {
  final colonIndex = value.indexOf(':');
  if (colonIndex == -1 || colonIndex == value.length - 1) return null;
  return value.substring(colonIndex + 1);
}
