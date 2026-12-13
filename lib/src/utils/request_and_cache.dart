// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../matrix.dart' hide Result;

extension RequestAndCache on Client {
  Future<T> requestAndCache<T>(
    Future<T> Function() requestFunc, {
    required T Function(Map<String, Object?> json) fromJson,
    required Map<String, Object?> Function(T) toJson,
    required String cacheKey,
    required Duration cacheLifetime,
    required bool throwOnUpdateFailure,
  }) async {
    if (!isLogged()) return requestFunc();

    ({Map<String, Object?> content, DateTime savedAt})? cachedResponse;
    try {
      cachedResponse = await database.getCustomCacheObject(cacheKey);
    } catch (e, s) {
      Logs().w('Unable to read $cacheKey from the cache', e, s);
    }
    if (cacheLifetime > Duration.zero &&
        cachedResponse != null &&
        cachedResponse.savedAt.add(cacheLifetime).isAfter(DateTime.now())) {
      return fromJson(cachedResponse.content);
    }

    try {
      final content = await requestFunc();
      try {
        await database.cacheCustomObject(cacheKey, toJson(content));
      } catch (e, s) {
        Logs().w('Unable to store $cacheKey in the cache', e, s);
      }
      return content;
    } catch (error) {
      Logs().v('Unable to fetch $cacheKey', error);

      if (!throwOnUpdateFailure && cachedResponse != null) {
        return fromJson(cachedResponse.content);
      }
      rethrow;
    }
  }
}
