// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../matrix_api_lite.dart';
import 'models.dart';

/// Endpoints related to MSC4186, simplified sliding sync.
/// https://github.com/matrix-org/matrix-spec-proposals/pull/4186
extension SimplifiedSlidingSyncMatrixApi on MatrixApi {
  /// Whether the homeserver advertises `org.matrix.simplified_msc3575`.
  Future<bool> supportsSimplifiedSlidingSync() async {
    final versions = await getVersions();
    return versions.unstableFeatures?['org.matrix.simplified_msc3575'] == true;
  }

  /// Runs one sliding sync request. [pos] is the token of the previous
  /// response and [timeout] the long-poll time in milliseconds; both are sent
  /// as query parameters, as Synapse expects.
  Future<SlidingSyncResponse> slidingSync(
    SlidingSyncRequest body, {
    String? pos,
    int? timeout,
  }) async {
    final response = await request(
      RequestType.POST,
      '/client/unstable/org.matrix.simplified_msc3575/sync',
      query: {'pos': ?pos, if (timeout != null) 'timeout': timeout.toString()},
      data: body.toJson(),
    );
    return SlidingSyncResponse.fromJson(response);
  }
}
