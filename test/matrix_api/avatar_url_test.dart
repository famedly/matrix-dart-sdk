// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/matrix_api_lite.dart';
import 'package:test/test.dart';

void main() {
  test('an avatar that is no mxc URI does not fail the whole response', () {
    for (final avatar in ['', 'https://example.org/avatar.png']) {
      final response = SearchUserDirectoryResponse.fromJson({
        'limited': false,
        'results': [
          {'user_id': '@alice:example.org', 'avatar_url': avatar},
          {'user_id': '@bob:example.org'},
        ],
      });
      expect(response.results, hasLength(2));

      final profile = ProfileInformation.fromJson({'avatar_url': avatar});
      expect(profile.avatarUrl, Uri.parse(avatar));
    }
  });
}
