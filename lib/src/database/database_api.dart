// SPDX-FileCopyrightText: 2019-Present, 2021 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:typed_data';

import '../../encryption/utils/olm_session.dart';
import '../../encryption/utils/outbound_group_session.dart';
import '../../encryption/utils/ssss_cache.dart';
import '../../encryption/utils/stored_inbound_group_session.dart';
import '../../matrix.dart';
import '../utils/queued_to_device_event.dart';

abstract class DatabaseApi {
  int get maxFileSize => 1 * 1000 * 1000;

  bool get supportsFileStoring => false;

  Future<Map<String, dynamic>?> getClient(String name);

  Future<void> storeClient({
    required String homeserverUrl,
    required String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    required UserId userId,
    DeviceId? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  });

  @Deprecated('Use storeClient() instead.')
  Future updateClient(
    String homeserverUrl,
    String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    UserId userId,
    DeviceId? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  ) => storeClient(
    homeserverUrl: homeserverUrl,
    token: token,
    tokenExpiresAt: tokenExpiresAt,
    refreshToken: refreshToken,
    userId: userId,
    deviceId: deviceId,
    deviceName: deviceName,
    prevBatch: prevBatch,
    olmAccount: olmAccount,
    oidcClientId: oidcClientId,
  );

  @Deprecated('Use storeClient() instead.')
  Future insertClient(
    String name,
    String homeserverUrl,
    String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    UserId userId,
    DeviceId? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  ) => storeClient(
    homeserverUrl: homeserverUrl,
    token: token,
    tokenExpiresAt: tokenExpiresAt,
    refreshToken: refreshToken,
    userId: userId,
    deviceId: deviceId,
    deviceName: deviceName,
    prevBatch: prevBatch,
    olmAccount: olmAccount,
    oidcClientId: oidcClientId,
  );

  Future<List<Room>> getRoomList(Client client);

  Future<Room?> getSingleRoom(
    Client client,
    RoomId roomId, {
    bool loadImportantStates = true,
  });

  Future<Map<String, BasicEvent>> getAccountData();

  /// Stores a RoomUpdate object in the database. Must be called inside of
  /// [transaction].
  Future<void> storeRoomUpdate(
    RoomId roomId,
    SyncRoomUpdate roomUpdate,
    Event? lastEvent,
    Client client,
  );

  Future<void> deleteTimelineForRoom(RoomId roomId);

  /// Stores an EventUpdate object in the database. Must be called inside of
  /// [transaction].
  Future<void> storeEventUpdate(
    RoomId roomId,
    StrippedStateEvent event,
    EventUpdateType type,
    Client client,
  );

  Future<Event?> getEventById(EventId eventId, Room room);

  Future<void> forgetRoom(RoomId roomId);

  Future<CachedProfileInformation?> getUserProfile(UserId userId);

  Future<void> storeUserProfile(
    UserId userId,
    CachedProfileInformation profile,
  );

  Future<void> markUserProfileAsOutdated(UserId userId);

  Future<void> clearCache();

  Future<void> clear();

  Future<User?> getUser(UserId userId, Room room);

  Future<List<User>> getUsers(Room room);

  Future<List<Event>> getEventList(
    Room room, {
    int start = 0,
    bool onlySending = false,
    int? limit,
  });

  Future<List<EventId>> getEventIdList(
    Room room, {
    int start = 0,
    bool includeSending = false,
    int? limit,
  });

  /// Get a file from the app's file cache which is usually an mxcUri. This is
  /// also used for caching not-yet-sent files. Those are cached under an Uri
  /// with this format:
  /// `cache://file/<TRANSACTION_ID>` or `cache://thumbnail/<TRANSACTION_ID>`
  Future<Uint8List?> getFile(Uri mxcUri);

  Future storeFile(Uri mxcUri, Uint8List bytes, int time);

  Future<bool> deleteFile(Uri mxcUri);

  Future storeSyncFilterId(String syncFilterId);

  Future storeAccountData(String type, Map<String, Object?> content);

  Future storeRoomAccountData(RoomId roomId, BasicEvent event);

  Future<Map<String, DeviceKeysList>> getUserDeviceKeys(Client client);

  Future<SSSSCache?> getSSSSCache(String type);

  Future<OutboundGroupSession?> getOutboundGroupSession(
    RoomId roomId,
    UserId userId,
  );

  Future<List<StoredInboundGroupSession>> getAllInboundGroupSessions();

  Future<List<StoredInboundGroupSession>> getInboundGroupSessionsByRoom(
    RoomId roomId,
  );

  Future<StoredInboundGroupSession?> getInboundGroupSession(
    RoomId roomId,
    String sessionId,
  );

  Future updateInboundGroupSessionIndexes(
    String indexes,
    RoomId roomId,
    String sessionId,
  );

  Future storeInboundGroupSession(
    RoomId roomId,
    String sessionId,
    String pickle,
    String content,
    String indexes,
    String allowedAtIndex,
    String senderKey,
    String senderClaimedKey,
  );

  Future markInboundGroupSessionAsUploaded(RoomId roomId, String sessionId);

  Future updateInboundGroupSessionAllowedAtIndex(
    String allowedAtIndex,
    RoomId roomId,
    String sessionId,
  );

  Future removeOutboundGroupSession(RoomId roomId);

  Future storeOutboundGroupSession(
    RoomId roomId,
    String pickle,
    String deviceIds,
    int creationTime,
  );

  Future updateClientKeys(String olmAccount);

  Future storeOlmSession(
    String identityKey,
    String sessionId,
    String pickle,
    int lastReceived,
  );

  Future setLastSentMessageUserDeviceKey(
    String lastSentMessage,
    UserId userId,
    DeviceId deviceId,
  );

  Future clearSSSSCache();

  /// Stores the details of a key bundle [senderId] sent us for [roomId]
  /// (MSC4268).
  Future<void> storeRoomKeyBundle(
    RoomId roomId,
    UserId senderId,
    Map<String, Object?> bundleInfo,
  );

  Future<Map<String, Object?>?> getRoomKeyBundle(
    RoomId roomId,
    UserId senderId,
  );

  Future<void> removeRoomKeyBundle(RoomId roomId, UserId senderId);

  /// Stores who invited us to [roomId] and when we accepted the invite, so
  /// that we can import their key bundle later (MSC4268).
  Future<void> storePendingRoomKeyBundle(
    RoomId roomId,
    Map<String, Object?> details,
  );

  /// Returns a map of room IDs to the details stored with
  /// [storePendingRoomKeyBundle].
  Future<Map<RoomId, Map<String, Object?>>> getPendingRoomKeyBundles();

  /// Like [getPendingRoomKeyBundles] for one room, but also sees what a
  /// running transaction stored.
  Future<Map<String, Object?>?> getPendingRoomKeyBundle(RoomId roomId);

  Future<void> removePendingRoomKeyBundle(RoomId roomId);

  Future storeSSSSCache(
    String type,
    String keyId,
    String ciphertext,
    String content,
  );

  Future markInboundGroupSessionsAsNeedingUpload();

  Future storePrevBatch(String prevBatch);

  Future deleteOldFiles(int savedAt);

  Future deleteFromToDeviceQueue(int id);

  Future removeEvent(EventId eventId, RoomId roomId);

  Future setRoomPrevBatch(String? prevBatch, RoomId roomId, Client client);

  Future<List<Event>> getUnimportantRoomEventStatesForRoom(
    List<String> events,
    Room room,
  );

  Future<List<OlmSession>> getOlmSessions(String identityKey, UserId userId);

  Future<Map<String, Map>> getAllOlmSessions();

  Future<List<OlmSession>> getOlmSessionsForDevices(
    List<String> identityKeys,
    UserId userId,
  );

  Future<List<QueuedToDeviceEvent>> getToDeviceEventQueue();

  /// Please do `jsonEncode(content)` in your code to stay compatible with
  /// auto generated methods here.
  Future insertIntoToDeviceQueue(String type, String txnId, String content);

  Future<void> removeLastSentMessageUserDeviceKey(
    UserId userId,
    DeviceId deviceId,
  );

  Future<List<String>> getLastSentMessageUserDeviceKey(
    UserId userId,
    DeviceId deviceId,
  );

  Future<List<StoredInboundGroupSession>> getInboundGroupSessionsToUpload();

  Future<void> addSeenDeviceId(
    UserId userId,
    DeviceId deviceId,
    String publicKeys,
  );

  Future<void> addSeenPublicKey(String publicKey, DeviceId deviceId);

  Future<String?> deviceIdSeen(UserId userId, DeviceId deviceId);

  Future<DeviceId?> publicKeySeen(String publicKey);

  Future<dynamic> close();

  Future<void> transaction(Future<void> Function() action);

  Future<String> exportDump();

  Future<bool> importDump(String export);

  Future<void> storePresence(UserId userId, CachedPresence presence);

  Future<CachedPresence?> getPresence(UserId userId);

  Future<void> cacheCustomObject(String cacheKey, Map<String, Object?> object);

  Future<({Map<String, Object?> content, DateTime savedAt})?>
  getCustomCacheObject(String cacheKey);

  /// Deletes the whole database. The database needs to be created again after
  /// this.
  Future<void> delete();

  Future<void> storeLatestReceiptState(
    RoomId roomId,
    LatestReceiptState receiptState,
  );

  Future<DeviceKeysList?> getDeviceKeysList(UserId userId, Client client);

  Future<void> storeDeviceKeysList(DeviceKeysList deviceKeysList);
}
