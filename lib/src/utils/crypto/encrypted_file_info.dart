// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../../matrix_api_lite.dart';

// TODO: Also use this for attachments and thumbnails in Room and Event.
/// The `EncryptedFile` JSON object of the Matrix spec, which describes an
/// uploaded file encrypted with [encryptFile].
class EncryptedFileInfo {
  final Uri url;
  final String k;
  final String iv;
  final String sha256;

  const EncryptedFileInfo({
    required this.url,
    required this.k,
    required this.iv,
    required this.sha256,
  });

  /// Returns null if [json] is incomplete or has no mxc URL.
  static EncryptedFileInfo? tryFromJson(Map<String, Object?> json) {
    final url = Uri.tryParse(json.tryGet<String>('url') ?? '');
    final k = json.tryGetMap<String, Object?>('key')?.tryGet<String>('k');
    final iv = json.tryGet<String>('iv');
    final sha256 = json
        .tryGetMap<String, Object?>('hashes')
        ?.tryGet<String>('sha256');
    if (url == null ||
        !url.isScheme('mxc') ||
        k == null ||
        iv == null ||
        sha256 == null) {
      return null;
    }
    return EncryptedFileInfo(url: url, k: k, iv: iv, sha256: sha256);
  }

  Map<String, Object?> toJson() => {
    'url': url.toString(),
    'v': 'v2',
    'key': {
      'alg': 'A256CTR',
      'ext': true,
      'k': k,
      'key_ops': ['encrypt', 'decrypt'],
      'kty': 'oct',
    },
    'iv': iv,
    'hashes': {'sha256': sha256},
  };
}
