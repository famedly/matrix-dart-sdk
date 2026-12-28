// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import '../matrix.dart';
import '../src/utils/run_in_root.dart';
import 'encryption.dart';
import 'utils/base64_unpadded.dart';
import 'utils/outbound_group_session.dart';
import 'utils/pickle_key.dart';
import 'utils/session_key.dart';
import 'utils/stored_inbound_group_session.dart';

const megolmKey = EventTypes.MegolmBackup;

class KeyManager {
  final Encryption encryption;

  Client get client => encryption.client;
  final outgoingShareRequests = <String, KeyManagerKeyShareRequest>{};
  final incomingShareRequests = <String, KeyManagerKeyShareRequest>{};
  final _inboundGroupSessions = <String, Map<String, SessionKey>>{};
  final _outboundGroupSessions = <String, OutboundGroupSession>{};
  final Set<String> _loadedOutboundGroupSessions = <String>{};
  final Map<String, Completer<void>> _requestedSessionIdCompleters =
      <String, Completer<void>>{};

  /// The online backup's etag when a finished backup-only key request found no
  /// key, per request ident. Only keys added to the backup change it, so the
  /// request is not repeated before.
  final Map<String, String> _keyRequestMissedAtEtag = {};

  KeyManager(this.encryption) {
    encryption.ssss.setValidator(megolmKey, (String secret) async {
      try {
        final keyObj = vod.PkDecryption.fromSecretKey(
          vod.Curve25519PublicKey.fromBase64(secret),
        );
        final info = await getRoomKeysBackupInfo(false);
        if (info.algorithm !=
            BackupAlgorithm.mMegolmBackupV1Curve25519AesSha2) {
          return false;
        }
        return keyObj.publicKey == info.authData['public_key'];
      } catch (_) {
        return false;
      }
    });
    encryption.ssss.setCacheCallback(megolmKey, (String secret) {
      // we got a megolm key cached, clear our requested keys and try to re-decrypt
      // last events
      _requestedSessionIdCompleters.clear();
      _keyRequestMissedAtEtag.clear();
      for (final room in client.rooms) {
        final lastEvent = room.lastEvent;
        if (lastEvent != null && lastEvent.canRequestSessionKey) {
          final sessionId = lastEvent.content.tryGet<String>('session_id');
          final senderKey = lastEvent.content.tryGet<String>('sender_key');
          if (sessionId != null && senderKey != null) {
            maybeAutoRequest(room, sessionId, senderKey);
          }
        }
      }
    });
  }

  bool get enabled => encryption.ssss.isSecret(megolmKey);

  /// clear all cached inbound group sessions. useful for testing
  @visibleForTesting
  void clearInboundGroupSessions() {
    _inboundGroupSessions.clear();
    _requestedSessionIdCompleters.clear();
    _keyRequestMissedAtEtag.clear();
  }

  Future<void> setInboundGroupSession(
    RoomId roomId,
    String sessionId,
    String senderKey,
    Map<String, dynamic> content, {
    bool forwarded = false,
    Map<String, String>? senderClaimedKeys,
    bool uploaded = false,
    Map<String, Map<String, int>>? allowedAtIndex,
  }) async {
    final senderClaimedKeys_ = senderClaimedKeys ?? <String, String>{};
    final allowedAtIndex_ = allowedAtIndex ?? <String, Map<String, int>>{};
    final userId = client.userID;
    if (userId == null) return Future.value();

    if (!senderClaimedKeys_.containsKey('ed25519')) {
      final device = client.getUserDeviceKeysByCurve25519Key(senderKey);
      if (device != null && device.ed25519Key != null) {
        senderClaimedKeys_['ed25519'] = device.ed25519Key!;
      }
    }
    final oldSession = await loadInboundGroupSession(roomId, sessionId);
    if (content['algorithm'] != AlgorithmTypes.megolmV1AesSha2) {
      return;
    }
    late vod.InboundGroupSession inboundGroupSession;
    try {
      if (forwarded) {
        inboundGroupSession = vod.InboundGroupSession.import(
          content['session_key'],
        );
      } else {
        inboundGroupSession = vod.InboundGroupSession(content['session_key']);
      }
    } catch (e, s) {
      Logs().e('[Vodozemac] Could not create new InboundGroupSession', e, s);
      return Future.value();
    }
    final newSession = SessionKey(
      content: content,
      inboundGroupSession: inboundGroupSession,
      indexes: {},
      roomId: roomId,
      sessionId: sessionId,
      key: userId,
      senderKey: senderKey,
      senderClaimedKeys: senderClaimedKeys_,
      allowedAtIndex: allowedAtIndex_,
    );
    final oldFirstIndex = oldSession?.inboundGroupSession?.firstKnownIndex ?? 0;
    final newFirstIndex = newSession.inboundGroupSession!.firstKnownIndex;
    if (oldSession == null ||
        newFirstIndex < oldFirstIndex ||
        (oldFirstIndex == newFirstIndex &&
            newSession.forwardingCurve25519KeyChain.length <
                oldSession.forwardingCurve25519KeyChain.length)) {
      // use new session
    } else {
      // we are gonna keep our old session
      return;
    }

    final roomInboundGroupSessions = _inboundGroupSessions[roomId] ??=
        <String, SessionKey>{};
    roomInboundGroupSessions[sessionId] = newSession;
    if (!client.isLogged() || client.encryption == null) {
      return;
    }

    final storeFuture = client.database
        .storeInboundGroupSession(
          roomId,
          sessionId,
          inboundGroupSession.toPickleEncrypted(userId.toPickleKey()),
          json.encode(content),
          json.encode({}),
          json.encode(allowedAtIndex_),
          senderKey,
          json.encode(senderClaimedKeys_),
        )
        .then((_) async {
          if (!client.isLogged() || client.encryption == null) {
            return;
          }
          if (uploaded) {
            await client.database.markInboundGroupSessionAsUploaded(
              roomId,
              sessionId,
            );
          }
        });
    final room = client.getRoomById(roomId);
    if (room != null) {
      // attempt to decrypt the last event
      final event = room.lastEvent;
      if (event != null &&
          event.type == EventTypes.Encrypted &&
          event.content['session_id'] == sessionId) {
        final decrypted = encryption.decryptRoomEventSync(event);
        if (decrypted.type != EventTypes.Encrypted) {
          // Update the last event in memory first
          room.lastEvent = decrypted;

          // To persist it in database and trigger UI updates:
          await client.database.transaction(() async {
            await client.handleSync(
              SyncUpdate(
                nextBatch: '',
                rooms: switch (room.membership) {
                  Membership.join => RoomsUpdate(
                    join: {room.id: JoinedRoomUpdate()},
                  ),
                  Membership.ban || Membership.leave => RoomsUpdate(
                    leave: {room.id: LeftRoomUpdate()},
                  ),
                  Membership.invite => RoomsUpdate(
                    invite: {room.id: InvitedRoomUpdate()},
                  ),
                  Membership.knock => RoomsUpdate(
                    knock: {room.id: KnockRoomUpdate()},
                  ),
                },
              ),
            );
          });
        }
      }
      // and finally broadcast the new session
      room.onSessionKeyReceived.add(sessionId);
    }

    return storeFuture;
  }

  SessionKey? getInboundGroupSession(RoomId roomId, String sessionId) {
    final sess = _inboundGroupSessions[roomId]?[sessionId];
    if (sess != null) {
      if (sess.sessionId != sessionId && sess.sessionId.isNotEmpty) {
        return null;
      }
      return sess;
    }
    return null;
  }

  /// Attempt auto-request for a key
  FutureOr<void> maybeAutoRequest(
    Room room,
    String sessionId,
    String? senderKey, {
    bool tryOnlineBackup = true,
    bool onlineKeyBackupOnly = true,
    bool awaitRequest = false,
  }) async {
    if (!onlineKeyBackupOnly && client.isUnknownSession) return;

    final requestIdent = '${room.id}|$sessionId';
    final existingReqCompleter = _requestedSessionIdCompleters[requestIdent];
    final missedAtEtag = _keyRequestMissedAtEtag[requestIdent];
    // The version info the SDK fetched last (refreshed by its own backup
    // requests): no request just for this check.
    final backupEtag = _roomKeysVersionCache?.etag;
    if (existingReqCompleter != null &&
        (missedAtEtag == null ||
            backupEtag == null ||
            missedAtEtag == backupEtag)) {
      if (awaitRequest) {
        await existingReqCompleter.future;
      }
      // return if already exists (after awaiting completion if required)
      return;
    }

    Future<void> requestFn() async {
      final completer = Completer<void>();
      _requestedSessionIdCompleters[requestIdent] = completer;
      // Concurrent callers wait for this retry instead of starting their own.
      _keyRequestMissedAtEtag.remove(requestIdent);
      try {
        await request(
          room,
          sessionId,
          senderKey,
          tryOnlineBackup: tryOnlineBackup,
          onlineKeyBackupOnly: onlineKeyBackupOnly,
        );
        // Only the backup can have the key later; a to-device request is not
        // repeated.
        final etag = _roomKeysVersionCache?.etag;
        if (onlineKeyBackupOnly &&
            etag != null &&
            getInboundGroupSession(room.id, sessionId) == null) {
          _keyRequestMissedAtEtag[requestIdent] = etag;
        }
      } catch (_) {
        // A failed attempt must not block a later retry for this session.
        _requestedSessionIdCompleters.remove(requestIdent);
        rethrow;
      } finally {
        completer.complete();
      }
    }

    if (awaitRequest) {
      await requestFn();
    } else {
      runInRoot(requestFn);
    }
  }

  /// Loads an inbound group session
  Future<SessionKey?> loadInboundGroupSession(
    RoomId roomId,
    String sessionId,
  ) async {
    final sess = _inboundGroupSessions[roomId]?[sessionId];
    if (sess != null) {
      if (sess.sessionId != sessionId && sess.sessionId.isNotEmpty) {
        return null; // session_id does not match....better not do anything
      }
      return sess; // nothing to do
    }
    final session = await client.database.getInboundGroupSession(
      roomId,
      sessionId,
    );
    if (session == null) return null;
    final userID = client.userID;
    if (userID == null) return null;
    final dbSess = SessionKey.fromDb(session, userID);
    final roomInboundGroupSessions = _inboundGroupSessions[roomId] ??=
        <String, SessionKey>{};
    if (!dbSess.isValid ||
        dbSess.sessionId.isEmpty ||
        dbSess.sessionId != sessionId) {
      return null;
    }
    // A session set during the await is newer than the database row.
    return roomInboundGroupSessions[sessionId] ??= dbSess;
  }

  Map<String, Map<String, bool>> _getDeviceKeyIdMap(
    List<DeviceKeys> deviceKeys,
  ) {
    final deviceKeyIds = <String, Map<String, bool>>{};
    for (final device in deviceKeys) {
      final deviceId = device.deviceId;
      if (deviceId == null) {
        Logs().w('[KeyManager] ignoring device without deviceid');
        continue;
      }
      final userDeviceKeyIds = deviceKeyIds[device.userId] ??= <String, bool>{};
      userDeviceKeyIds[deviceId] = !device.encryptToDevice;
    }
    return deviceKeyIds;
  }

  /// clear all cached outbound group sessions. useful for testing
  void clearOutboundGroupSessions() {
    _outboundGroupSessions.clear();
  }

  /// Clears the existing outboundGroupSession but first checks if the participating
  /// devices have been changed. Returns false if the session has not been cleared because
  /// it wasn't necessary. Otherwise returns true.
  Future<bool> clearOrUseOutboundGroupSession(
    RoomId roomId, {
    bool wipe = false,
    bool use = true,
  }) async {
    final room = client.getRoomById(roomId);
    final sess = getOutboundGroupSession(roomId);
    if (room == null || sess == null || sess.outboundGroupSession == null) {
      // The session may not be loaded from the database yet (e.g. after a restart)
      if (wipe) await client.database.removeOutboundGroupSession(roomId);
      return true;
    }

    if (!wipe) {
      // first check if it needs to be rotated
      final encryptionContent = room
          .getState(EventTypes.Encryption)
          ?.parsedRoomEncryptionContent;
      final maxMessages = encryptionContent?.rotationPeriodMsgs ?? 100;
      final maxAge =
          encryptionContent?.rotationPeriodMs ??
          604800000; // default of one week
      if ((sess.sentMessages ?? maxMessages) >= maxMessages ||
          sess.creationTime
              .add(Duration(milliseconds: maxAge))
              .isBefore(DateTime.now())) {
        wipe = true;
      }
    }

    final inboundSess = await loadInboundGroupSession(
      room.id,
      sess.outboundGroupSession!.sessionId,
    );
    if (inboundSess == null) {
      Logs().w('No inbound megolm session found for outbound session!');
      wipe = true;
    }

    if (!wipe) {
      assert(inboundSess != null);

      // Check if `shared_history` is still correct:
      await room.postLoad();
      if (inboundSess?.sharedHistory != room.sharedHistoryForRoomKeys) {
        Logs().d(
          'History visibility has changed. Rotate session and set `shared_history` to `${room.sharedHistoryForRoomKeys}`',
        );
        wipe = true;
      }

      // next check if the devices in the room changed
      final devicesToReceive = <DeviceKeys>[];
      final newDeviceKeys = await room.getUserDeviceKeys();
      final newDeviceKeyIds = _getDeviceKeyIdMap(newDeviceKeys);
      // first check for user differences
      final oldUserIds = sess.devices.keys.toSet();
      final newUserIds = newDeviceKeyIds.keys.toSet();
      if (oldUserIds.difference(newUserIds).isNotEmpty) {
        // a user left the room, we must wipe the session
        wipe = true;
      } else {
        final newUsers = newUserIds.difference(oldUserIds);
        if (newUsers.isNotEmpty) {
          // new user! Gotta send the megolm session to them
          devicesToReceive.addAll(
            newDeviceKeys.where((d) => newUsers.contains(d.userId)),
          );
        }
        // okay, now we must test all the individual user devices, if anything new got blocked
        // or if we need to send to any new devices.
        // for this it is enough if we iterate over the old user Ids, as the new ones already have the needed keys in the list.
        // we also know that all the old user IDs appear in the old one, else we have already wiped the session
        for (final userId in oldUserIds) {
          final oldBlockedDevices = sess.devices.containsKey(userId)
              ? sess.devices[userId]!.entries
                    .where((e) => e.value)
                    .map((e) => e.key)
                    .toSet()
              : <String>{};
          final newBlockedDevices = newDeviceKeyIds.containsKey(userId)
              ? newDeviceKeyIds[userId]!.entries
                    .where((e) => e.value)
                    .map((e) => e.key)
                    .toSet()
              : <String>{};
          // we don't really care about old devices that got dropped (deleted), we only care if new ones got added and if new ones got blocked
          // check if new devices got blocked
          if (newBlockedDevices.difference(oldBlockedDevices).isNotEmpty) {
            wipe = true;
            break;
          }
          // and now add all the new devices!
          final oldDeviceIds = sess.devices.containsKey(userId)
              ? sess.devices[userId]!.entries
                    .where((e) => !e.value)
                    .map((e) => e.key)
                    .toSet()
              : <String>{};
          final newDeviceIds = newDeviceKeyIds.containsKey(userId)
              ? newDeviceKeyIds[userId]!.entries
                    .where((e) => !e.value)
                    .map((e) => e.key)
                    .toSet()
              : <String>{};

          // check if a device got removed
          if (oldDeviceIds.difference(newDeviceIds).isNotEmpty) {
            wipe = true;
            break;
          }

          // check if any new devices need keys
          final newDevices = newDeviceIds.difference(oldDeviceIds);
          if (newDevices.isNotEmpty) {
            devicesToReceive.addAll(
              newDeviceKeys.where(
                (d) => d.userId == userId && newDevices.contains(d.deviceId),
              ),
            );
          }
        }
      }

      if (!wipe) {
        if (!use) {
          return false;
        }
        // okay, we use the outbound group session!
        sess.devices = newDeviceKeyIds;
        final rawSession = <String, dynamic>{
          'algorithm': AlgorithmTypes.megolmV1AesSha2,
          'room_id': room.id,
          'session_id': sess.outboundGroupSession!.sessionId,
          'session_key': sess.outboundGroupSession!.sessionKey,
          'shared_history': inboundSess!.sharedHistory,
        };
        try {
          devicesToReceive.removeWhere((k) => !k.encryptToDevice);
          if (devicesToReceive.isNotEmpty) {
            // update allowedAtIndex
            for (final device in devicesToReceive) {
              inboundSess.allowedAtIndex[device.userId] ??= <String, int>{};
              if (!inboundSess.allowedAtIndex[device.userId]!.containsKey(
                    device.curve25519Key,
                  ) ||
                  inboundSess.allowedAtIndex[device.userId]![device
                          .curve25519Key]! >
                      sess.outboundGroupSession!.messageIndex) {
                inboundSess.allowedAtIndex[device.userId]![device
                        .curve25519Key!] =
                    sess.outboundGroupSession!.messageIndex;
              }
            }
            await client.database.updateInboundGroupSessionAllowedAtIndex(
              json.encode(inboundSess.allowedAtIndex),
              room.id,
              sess.outboundGroupSession!.sessionId,
            );
            // send out the key
            await client.sendToDeviceEncryptedChunked(
              devicesToReceive,
              EventTypes.RoomKey,
              rawSession,
            );
          }
        } catch (e, s) {
          Logs().e(
            '[Vodozemac] Unable to re-send the session key at later index to new devices',
            e,
            s,
          );
        }
        return false;
      }
    }
    _outboundGroupSessions.remove(roomId);
    await client.database.removeOutboundGroupSession(roomId);
    return true;
  }

  /// Store an outbound group session in the database
  Future<void> storeOutboundGroupSession(
    RoomId roomId,
    OutboundGroupSession sess,
  ) async {
    final userID = client.userID;
    if (userID == null) return;
    await client.database.storeOutboundGroupSession(
      roomId,
      sess.outboundGroupSession!.toPickleEncrypted(userID.toPickleKey()),
      json.encode(sess.devices),
      sess.creationTime.millisecondsSinceEpoch,
    );
  }

  final Map<String, Future<OutboundGroupSession>>
  _pendingNewOutboundGroupSessions = {};

  /// Creates an outbound group session for a given room id
  Future<OutboundGroupSession> createOutboundGroupSession(RoomId roomId) async {
    final sess = _pendingNewOutboundGroupSessions[roomId];
    if (sess != null) {
      return sess;
    }
    final newSess = _pendingNewOutboundGroupSessions[roomId] =
        _createOutboundGroupSession(roomId);

    try {
      await newSess;
    } finally {
      _pendingNewOutboundGroupSessions.removeWhere(
        (_, value) => value == newSess,
      );
    }

    return newSess;
  }

  /// Prepares an outbound group session for a given room ID. That is, load it from
  /// the database, cycle it if needed and create it if absent.
  Future<void> prepareOutboundGroupSession(RoomId roomId) async {
    if (getOutboundGroupSession(roomId) == null) {
      await loadOutboundGroupSession(roomId);
    }
    await clearOrUseOutboundGroupSession(roomId, use: false);
    if (getOutboundGroupSession(roomId) == null) {
      await createOutboundGroupSession(roomId);
    }
  }

  Future<OutboundGroupSession> _createOutboundGroupSession(
    RoomId roomId,
  ) async {
    await clearOrUseOutboundGroupSession(roomId, wipe: true);
    await client.firstSyncReceived;
    final room = client.getRoomById(roomId);
    if (room == null) {
      throw Exception(
        'Tried to create a megolm session in a non-existing room ($roomId)!',
      );
    }
    final userID = client.userID;
    if (userID == null) {
      throw Exception(
        'Tried to create a megolm session without being logged in!',
      );
    }

    final deviceKeys = await room.getUserDeviceKeys();
    final deviceKeyIds = _getDeviceKeyIdMap(deviceKeys);
    deviceKeys.removeWhere((k) => !k.encryptToDevice);
    final outboundGroupSession = vod.GroupSession();

    await room.postLoad();
    final rawSession = <String, dynamic>{
      'algorithm': AlgorithmTypes.megolmV1AesSha2,
      'room_id': room.id,
      'session_id': outboundGroupSession.sessionId,
      'session_key': outboundGroupSession.sessionKey,
      'shared_history': room.sharedHistoryForRoomKeys,
    };
    final allowedAtIndex = <String, Map<String, int>>{};
    for (final device in deviceKeys) {
      if (!device.isValid) {
        Logs().e('Skipping invalid device');
        continue;
      }
      allowedAtIndex[device.userId] ??= <String, int>{};
      allowedAtIndex[device.userId]![device.curve25519Key!] =
          outboundGroupSession.messageIndex;
    }
    await setInboundGroupSession(
      roomId,
      rawSession['session_id'],
      encryption.identityKey!,
      rawSession,
      allowedAtIndex: allowedAtIndex,
    );
    final sess = OutboundGroupSession(
      devices: deviceKeyIds,
      creationTime: DateTime.now(),
      outboundGroupSession: outboundGroupSession,
      key: userID,
    );
    try {
      await client.sendToDeviceEncryptedChunked(
        deviceKeys,
        EventTypes.RoomKey,
        rawSession,
      );
      await storeOutboundGroupSession(roomId, sess);
      _outboundGroupSessions[roomId] = sess;
    } catch (e, s) {
      Logs().e(
        '[Vodozemac] Unable to send the session key to the participating devices',
        e,
        s,
      );
      rethrow;
    }
    return sess;
  }

  /// Get an outbound group session for a room id
  OutboundGroupSession? getOutboundGroupSession(RoomId roomId) {
    return _outboundGroupSessions[roomId];
  }

  /// Load an outbound group session from database
  Future<void> loadOutboundGroupSession(RoomId roomId) async {
    final database = client.database;
    final userID = client.userID;
    if (_loadedOutboundGroupSessions.contains(roomId) ||
        _outboundGroupSessions.containsKey(roomId) ||
        userID == null) {
      return; // nothing to do
    }
    _loadedOutboundGroupSessions.add(roomId);
    final sess = await database.getOutboundGroupSession(roomId, userID);
    if (sess == null || !sess.isValid) {
      return;
    }
    _outboundGroupSessions[roomId] = sess;
  }

  Future<bool> isCached() async {
    await client.accountDataLoading;
    if (!enabled) {
      return false;
    }
    await client.userDeviceKeysLoading;
    return (await encryption.ssss.getCached(megolmKey)) != null;
  }

  GetRoomKeysVersionCurrentResponse? _roomKeysVersionCache;
  DateTime? _roomKeysVersionCacheDate;

  Future<GetRoomKeysVersionCurrentResponse> getRoomKeysBackupInfo([
    bool useCache = true,
  ]) async {
    if (_roomKeysVersionCache != null &&
        _roomKeysVersionCacheDate != null &&
        useCache &&
        DateTime.now()
            .subtract(Duration(minutes: 5))
            .isBefore(_roomKeysVersionCacheDate!)) {
      return _roomKeysVersionCache!;
    }
    _roomKeysVersionCache = await client.getRoomKeysVersionCurrent();
    _roomKeysVersionCacheDate = DateTime.now();
    return _roomKeysVersionCache!;
  }

  /// The decryption of the current online key backup, if we have its key.
  Future<vod.PkDecryption?> _getBackupDecryption() async {
    if (!(await isCached())) return null;
    final privateKey = base64decodeUnpadded(
      (await encryption.ssss.getCached(megolmKey))!,
    );
    final info = await getRoomKeysBackupInfo();
    final decryption = vod.PkDecryption.fromSecretKey(
      vod.Curve25519PublicKey.fromBytes(privateKey),
    );
    if (info.algorithm != BackupAlgorithm.mMegolmBackupV1Curve25519AesSha2 ||
        info.authData['public_key'] != decryption.publicKey) {
      return null;
    }
    return decryption;
  }

  Map<String, Object?>? _decryptBackedUpSession(
    vod.PkDecryption decryption,
    KeyBackupData session,
  ) {
    final sessionData = session.sessionData;
    try {
      return json.decode(
        decryption.decrypt(
          vod.PkMessage.fromBase64(
            ciphertext: sessionData['ciphertext'] as String,
            mac: sessionData['mac'] as String,
            ephemeralKey: sessionData['ephemeral'] as String,
          ),
        ),
      );
    } catch (e, s) {
      Logs().e('[Vodozemac] Error decrypting room key', e, s);
      return null;
    }
  }

  Future<void> loadFromResponse(RoomKeys keys) async {
    final decryption = await _getBackupDecryption();
    if (decryption == null) return;
    for (final roomEntry in keys.rooms.entries) {
      final roomId = RoomId(roomEntry.key);
      for (final sessionEntry in roomEntry.value.sessions.entries) {
        final sessionId = sessionEntry.key;
        final decrypted = _decryptBackedUpSession(
          decryption,
          sessionEntry.value,
        );
        final senderKey = decrypted?.tryGet<String>('sender_key');
        if (decrypted != null && senderKey != null) {
          decrypted['session_id'] = sessionId;
          decrypted['room_id'] = roomId;
          await setInboundGroupSession(
            roomId,
            sessionId,
            senderKey,
            decrypted,
            forwarded: true,
            senderClaimedKeys:
                decrypted.tryGetMap<String, String>('sender_claimed_keys') ??
                <String, String>{},
            uploaded: true,
          );
        }
      }
    }
  }

  /// Loads and stores all keys from the online key backup. This may take a
  /// while for older and big accounts.
  Future<void> loadAllKeys() async {
    final info = await getRoomKeysBackupInfo();
    final ret = await client.getRoomKeys(info.version);
    await loadFromResponse(ret);
  }

  /// Loads all room keys for a single room and stores them. This may take a
  /// while for older and big rooms.
  Future<void> loadAllKeysFromRoom(RoomId roomId) async {
    final info = await getRoomKeysBackupInfo();
    final ret = await client.getRoomKeysByRoomId(roomId, info.version);
    final keys = RoomKeys.fromJson({
      'rooms': {
        roomId: {
          'sessions': ret.sessions.map((k, s) => MapEntry(k, s.toJson())),
        },
      },
    });
    await loadFromResponse(keys);
  }

  /// Loads a single key for the specified room from the online key backup
  /// and stores it.
  Future<void> loadSingleKey(RoomId roomId, String sessionId) async {
    final info = await getRoomKeysBackupInfo();
    late KeyBackupData ret;
    try {
      ret = await client.getRoomKeyBySessionId(roomId, sessionId, info.version);
    } on MatrixException catch (e) {
      final retryAfterMs = e.retryAfterMs;
      if (retryAfterMs == null) rethrow;
      await Future.delayed(Duration(milliseconds: retryAfterMs));
      ret = await client.getRoomKeyBySessionId(roomId, sessionId, info.version);
    }
    final keys = RoomKeys.fromJson({
      'rooms': {
        roomId: {
          'sessions': {sessionId: ret.toJson()},
        },
      },
    });
    await loadFromResponse(keys);
  }

  /// Request a certain key from another device
  Future<void> request(
    Room room,
    String sessionId,
    String? senderKey, {
    bool tryOnlineBackup = true,
    bool onlineKeyBackupOnly = false,
  }) async {
    Logs().i(
      '[KeyManager] Requesting session key for $sessionId for room ${room.id}',
    );
    if (tryOnlineBackup && await isCached()) {
      // let's first check our online key backup store thingy...
      final hadSessionBefore =
          getInboundGroupSession(room.id, sessionId) != null;
      try {
        await loadSingleKey(room.id, sessionId);
      } catch (err, stacktrace) {
        if (err is MatrixException && err.errcode == 'M_NOT_FOUND') {
          Logs().i(
            '[KeyManager] Key not in online key backup, requesting it from other devices...',
          );
        } else {
          Logs().e(
            '[KeyManager] Failed to access online key backup',
            err,
            stacktrace,
          );
          // Nothing else to fall back to, so the caller can retry later.
          if (onlineKeyBackupOnly) rethrow;
        }
      }

      final storedSession = getInboundGroupSession(room.id, sessionId);
      // We loaded *something* from backup we didn't have before — peers are
      // unlikely to do better, so don't spam to-device requests.
      final loadedFreshFromBackup = !hadSessionBefore && storedSession != null;
      // We have the session from its very first index; peers literally cannot
      // give us anything better.
      final hasFullSession =
          storedSession?.inboundGroupSession?.firstKnownIndex == 0;
      if (loadedFreshFromBackup || hasFullSession) {
        return;
      }
    }
    if (onlineKeyBackupOnly) {
      return; // we only want to do the online key backup
    }
    try {
      // while we just send the to-device event to '*', we still need to save the
      // devices themself to know where to send the cancel to after receiving a reply
      final devices = await room.getUserDeviceKeys();
      final requestId = client.generateUniqueTransactionId();
      final request = KeyManagerKeyShareRequest(
        requestId: requestId,
        devices: devices,
        room: room,
        sessionId: sessionId,
      );
      final userList = await room.requestParticipants();
      await client.sendToDevicesOfUserIds(
        userList.map<String>((u) => u.id).toSet(),
        EventTypes.RoomKeyRequest,
        {
          'action': 'request',
          'body': {
            'algorithm': AlgorithmTypes.megolmV1AesSha2,
            'room_id': room.id,
            'session_id': sessionId,
            'sender_key': ?senderKey,
          },
          'request_id': requestId,
          'requesting_device_id': client.deviceID,
        },
      );
      outgoingShareRequests[request.requestId] = request;
    } catch (e, s) {
      Logs().e('[Key Manager] Sending key verification request failed', e, s);
    }
  }

  Future<void>? _uploadingFuture;

  void startAutoUploadKeys() {
    _uploadKeysOnSync = encryption.client.onSync.stream.listen(
      (_) async => uploadInboundGroupSessions(skipIfInProgress: true),
    );
  }

  /// This task should be performed after sync processing but should not block
  /// the sync. To make sure that it never gets executed multiple times, it is
  /// skipped when an upload task is already in progress. Set `skipIfInProgress`
  /// to `false` to await the pending upload task instead.
  Future<void> uploadInboundGroupSessions({
    bool skipIfInProgress = false,
  }) async {
    final database = client.database;
    final userID = client.userID;
    if (userID == null) {
      return;
    }

    // Make sure to not run in parallel
    if (_uploadingFuture != null) {
      if (skipIfInProgress) return;
      try {
        await _uploadingFuture;
      } finally {
        // shouldn't be necessary, since it will be unset already by the other process that started it, but just to be safe, also unset the future here
        _uploadingFuture = null;
      }
    }

    Future<void> uploadInternal() async {
      try {
        await client.userDeviceKeysLoading;

        if (!(await isCached())) {
          return; // we can't backup anyways
        }
        final dbSessions = await database.getInboundGroupSessionsToUpload();
        if (dbSessions.isEmpty) {
          return; // nothing to do
        }
        final privateKey = base64decodeUnpadded(
          (await encryption.ssss.getCached(megolmKey))!,
        );
        // decryption is needed to calculate the public key and thus see if the claimed information is in fact valid

        final info = await getRoomKeysBackupInfo(false);
        String backupPubKey;

        final decryption = vod.PkDecryption.fromSecretKey(
          vod.Curve25519PublicKey.fromBytes(privateKey),
        );
        backupPubKey = decryption.publicKey;

        if (info.algorithm !=
                BackupAlgorithm.mMegolmBackupV1Curve25519AesSha2 ||
            info.authData['public_key'] != backupPubKey) {
          return;
        }
        final args = GenerateUploadKeysArgs(
          pubkey: backupPubKey,
          dbSessions: <DbInboundGroupSessionBundle>[],
          userId: userID,
        );
        // we need to calculate verified beforehand, as else we pass a closure to an isolate
        // with 500 keys they do, however, noticably block the UI, which is why we give brief async suspentions in here
        // so that the event loop can progress
        var i = 0;
        for (final dbSession in dbSessions) {
          final device = client.getUserDeviceKeysByCurve25519Key(
            dbSession.senderKey,
          );
          args.dbSessions.add(
            DbInboundGroupSessionBundle(
              dbSession: dbSession,
              verified: device?.verified ?? false,
            ),
          );
          i++;
          if (i > 10) {
            await Future.delayed(Duration(milliseconds: 1));
            i = 0;
          }
        }
        final roomKeys = await client.nativeImplementations.generateUploadKeys(
          args,
        );
        Logs().i('[Key Manager] Uploading ${dbSessions.length} room keys...');
        // upload the payload...
        await client.putRoomKeys(info.version, roomKeys);
        // and now finally mark all the keys as uploaded
        // no need to optimze this, as we only run it so seldomly and almost never with many keys at once
        for (final dbSession in dbSessions) {
          await database.markInboundGroupSessionAsUploaded(
            dbSession.roomId,
            dbSession.sessionId,
          );
        }
      } catch (e, s) {
        Logs().e('[Key Manager] Error uploading room keys', e, s);
      }
    }

    _uploadingFuture = uploadInternal();
    try {
      await _uploadingFuture;
    } finally {
      _uploadingFuture = null;
    }
  }

  /// Handle an incoming to_device event that is related to key sharing
  Future<void> handleToDeviceEvent(ToDeviceEvent event) async {
    if (event.type == EventTypes.RoomKeyRequest) {
      if (event.content['request_id'] is! String) {
        return; // invalid event
      }
      if (event.content['action'] == 'request') {
        // we are *receiving* a request
        Logs().i(
          '[KeyManager] Received key sharing request from ${event.sender}:${event.content['requesting_device_id']}...',
        );
        if (!event.content.containsKey('body')) {
          Logs().w('[KeyManager] No body, doing nothing');
          return; // no body
        }
        final body = event.content.tryGetMap<String, Object?>('body');
        if (body == null) {
          Logs().w('[KeyManager] Wrong type for body, doing nothing');
          return; // wrong type for body
        }
        final roomId = body.tryGet<String>('room_id');
        if (roomId == null) {
          Logs().w(
            '[KeyManager] Wrong type for room_id or no room_id, doing nothing',
          );
          return; // wrong type for roomId or no roomId found
        }
        final device = client
            .userDeviceKeys[event.sender]
            ?.deviceKeys[event.content['requesting_device_id']];
        if (device == null) {
          Logs().w('[KeyManager] Device not found, doing nothing');
          return; // device not found
        }
        if (device.userId == client.userID &&
            device.deviceId == client.deviceID) {
          Logs().i('[KeyManager] Request is by ourself, ignoring');
          return; // ignore requests by ourself
        }
        final room = client.getRoomById(RoomId(roomId));
        if (room == null) {
          Logs().i('[KeyManager] Unknown room, ignoring');
          return; // unknown room
        }
        final sessionId = body.tryGet<String>('session_id');
        if (sessionId == null) {
          Logs().w(
            '[KeyManager] Wrong type for session_id or no session_id, doing nothing',
          );
          return; // wrong type for session_id
        }
        // okay, let's see if we have this session at all
        final session = await loadInboundGroupSession(room.id, sessionId);
        if (session == null) {
          Logs().i('[KeyManager] Unknown session, ignoring');
          return; // we don't have this session anyways
        }
        if (event.content['request_id'] is! String) {
          Logs().w(
            '[KeyManager] Wrong type for request_id or no request_id, doing nothing',
          );
          return; // wrong type for request_id
        }
        final request = KeyManagerKeyShareRequest(
          requestId: event.content.tryGet<String>('request_id')!,
          devices: [device],
          room: room,
          sessionId: sessionId,
        );
        if (incomingShareRequests.containsKey(request.requestId)) {
          Logs().i('[KeyManager] Already processed this request, ignoring');
          return; // we don't want to process one and the same request multiple times
        }
        incomingShareRequests[request.requestId] = request;
        final roomKeyRequest = RoomKeyRequest.fromToDeviceEvent(
          event,
          this,
          request,
        );
        if (device.userId == client.userID &&
            device.verified &&
            !device.blocked) {
          Logs().i('[KeyManager] All checks out, forwarding key...');
          // alright, we can forward the key
          await roomKeyRequest.forwardKey();
        } else if (device.encryptToDevice &&
            session.allowedAtIndex
                    .tryGet<Map<String, Object?>>(device.userId)
                    ?.tryGet(device.curve25519Key!) !=
                null) {
          // if we know the user may see the message, then we can just forward the key.
          // we do not need to check if the device is verified, just if it is not blocked,
          // as that is the logic we already initially try to send out the room keys.
          final index =
              session.allowedAtIndex[device.userId]![device.curve25519Key]!;
          Logs().i(
            '[KeyManager] Valid foreign request, forwarding key at index $index...',
          );
          await roomKeyRequest.forwardKey(index);
        } else {
          Logs().i(
            '[KeyManager] Asking client, if the key should be forwarded',
          );
          client.onRoomKeyRequest.add(
            roomKeyRequest,
          ); // let the client handle this
        }
      } else if (event.content['action'] == 'request_cancellation') {
        // we got told to cancel an incoming request
        if (!incomingShareRequests.containsKey(event.content['request_id'])) {
          return; // we don't know this request anyways
        }
        // alright, let's just cancel this request
        final request = incomingShareRequests[event.content['request_id']]!;
        request.canceled = true;
        incomingShareRequests.remove(request.requestId);
      }
    } else if (event.type == EventTypes.ForwardedRoomKey) {
      // we *received* an incoming key request
      final encryptedContent = event.encryptedContent;
      if (encryptedContent == null) {
        Logs().w(
          'Ignoring an unencrypted forwarded key from a to device message',
          event.toJson(),
        );
        return;
      }
      final request = outgoingShareRequests.values.firstWhereOrNull(
        (r) =>
            r.room.id == event.content['room_id'] &&
            r.sessionId == event.content['session_id'],
      );
      if (request == null || request.canceled) {
        return; // no associated request found or it got canceled
      }
      final device = request.devices.firstWhereOrNull(
        (d) =>
            d.userId == event.sender &&
            d.curve25519Key == encryptedContent['sender_key'],
      );
      if (device == null) {
        return; // someone we didn't send our request to replied....better ignore this
      }
      // we add the sender key to the forwarded key chain
      if (event.content['forwarding_curve25519_key_chain'] is! List) {
        event.content['forwarding_curve25519_key_chain'] = <String>[];
      }
      (event.content['forwarding_curve25519_key_chain'] as List).add(
        encryptedContent['sender_key'],
      );
      if (event.content['sender_claimed_ed25519_key'] is! String) {
        Logs().w('sender_claimed_ed255519_key has wrong type');
        return; // wrong type
      }
      // We can not trust this field in forwarded keys:
      event.content
        ..remove('shared_history')
        ..remove('m.shared_history')
        ..remove('org.matrix.msc3061.shared_history');

      // TODO: verify that the keys work to decrypt a message
      // alright, all checks out, let's go ahead and store this session
      await setInboundGroupSession(
        request.room.id,
        request.sessionId,
        device.curve25519Key!,
        event.content,
        forwarded: true,
        senderClaimedKeys: {
          'ed25519': event.content['sender_claimed_ed25519_key'] as String,
        },
      );
      request.devices.removeWhere(
        (k) => k.userId == device.userId && k.deviceId == device.deviceId,
      );
      outgoingShareRequests.remove(request.requestId);
      // send cancel to all other devices
      if (request.devices.isEmpty) {
        return; // no need to send any cancellation
      }
      // Send with send-to-device messaging
      final sendToDeviceMessage = {
        'action': 'request_cancellation',
        'request_id': request.requestId,
        'requesting_device_id': client.deviceID,
      };
      final data = <String, Map<String, Map<String, dynamic>>>{};
      for (final device in request.devices) {
        final userData = data[device.userId] ??= {};
        userData[device.deviceId!] = sendToDeviceMessage;
      }
      await client.sendToDevice(
        EventTypes.RoomKeyRequest,
        client.generateUniqueTransactionId(),
        data,
      );
    } else if (event.type == EventTypes.RoomKey) {
      Logs().v(
        '[KeyManager] Received room key with session ${event.content['session_id']}',
      );
      final encryptedContent = event.encryptedContent;
      if (encryptedContent == null) {
        Logs().v('[KeyManager] not encrypted, ignoring...');
        return; // the event wasn't encrypted, this is a security risk;
      }
      final roomId = event.content.tryGet<String>('room_id');
      final sessionId = event.content.tryGet<String>('session_id');
      if (roomId == null || sessionId == null) {
        Logs().w(
          'Either room_id or session_id are not the expected type or missing',
        );
        return;
      }
      final sender_ed25519 = client
          .userDeviceKeys[event.sender]
          ?.deviceKeys[event.content['requesting_device_id']]
          ?.ed25519Key;
      if (sender_ed25519 != null) {
        event.content['sender_claimed_ed25519_key'] = sender_ed25519;
      }
      Logs().v('[KeyManager] Keeping room key');
      await setInboundGroupSession(
        RoomId(roomId),
        sessionId,
        encryptedContent['sender_key'],
        event.content,
        forwarded: false,
        senderClaimedKeys: {'ed25519': ?event.senderDeviceKeys?.ed25519Key},
      );
    }
  }

  /// The key bundle (MSC4268) of the decrypted [backedUpSessions] (session
  /// ID to `BackedUpSessionData`) of this room. Sessions which may not be
  /// shared are only listed as withheld.
  Map<String, List<Map<String, Object?>>> buildRoomKeyBundle(
    RoomId roomId,
    Map<String, Map<String, Object?>> backedUpSessions,
  ) {
    final roomKeys = <Map<String, Object?>>[];
    final withheld = <Map<String, Object?>>[];
    for (final MapEntry(key: sessionId, value: session)
        in backedUpSessions.entries) {
      final senderKey = session.tryGet<String>('sender_key');
      final sessionKey = session.tryGet<String>('session_key');
      if (senderKey == null || sessionKey == null) continue;
      final info = {
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': roomId,
        'sender_key': senderKey,
        'session_id': sessionId,
      };
      if (SessionKey.isSharedHistory(session)) {
        roomKeys.add({
          ...info,
          'sender_claimed_keys': {
            // Our own sessions may lack it if our device keys were not loaded.
            if (senderKey == encryption.identityKey)
              'ed25519': encryption.fingerprintKey,
            ...?session.tryGetMap<String, String>('sender_claimed_keys'),
          },
          'session_key': sessionKey,
        });
      } else {
        withheld.add({
          ...info,
          'code': 'm.history_not_shared',
          'reason': 'History not shared',
        });
      }
    }
    return {'room_keys': roomKeys, 'withheld': withheld};
  }

  /// Shares the keys of this room's history with the cross-signed devices of
  /// [userId] in a key bundle (MSC4268). Only call this for invites the user
  /// explicitly asked for.
  Future<void> shareRoomKeyBundle(Room room, UserId userId) async {
    if (!client.shareRoomKeyBundles) return;
    await room.postLoad();
    if (!room.sharedHistoryForRoomKeys) return;

    // Receivers ignore bundles without cross-signed `sender_device_keys`.
    await client.userDeviceKeysLoading;
    final ownDevice =
        client.userDeviceKeys[client.userID]?.deviceKeys[client.deviceID];
    if (ownDevice == null ||
        ownDevice.curve25519Key != encryption.identityKey ||
        ownDevice.ed25519Key != encryption.fingerprintKey ||
        !ownDevice.hasValidSignatureChain(verifiedByTheirMasterKey: true)) {
      Logs().w('[KeyManager] Not sharing history: device is not cross-signed');
      return;
    }

    await client.updateUserDeviceKeys(additionalUsers: {userId});
    final devices = [
      ...?client.userDeviceKeys[userId]?.deviceKeys.values.where(
        (device) =>
            device.hasValidSignatureChain(verifiedByTheirMasterKey: true),
      ),
    ];
    if (devices.isEmpty) return;

    // The bundle is built from the online key backup only, without storing
    // the keys locally.
    final decryption = await _getBackupDecryption();
    if (decryption == null) {
      Logs().w('[KeyManager] Not sharing history: no online key backup');
      return;
    }
    // shortcut: uploads at most 50 pending keys, so very new keys may miss.
    await uploadInboundGroupSessions();
    final info = await getRoomKeysBackupInfo();
    final backup = await client.getRoomKeysByRoomId(room.id, info.version);
    final bundle = buildRoomKeyBundle(room.id, {
      for (final MapEntry(key: sessionId, value: session)
          in backup.sessions.entries)
        sessionId: ?_decryptBackedUpSession(decryption, session),
    });
    if (bundle.values.every((sessions) => sessions.isEmpty)) return;

    final file = await encryptFile(utf8.encode(json.encode(bundle)));
    final uri = await client.uploadContent(
      file.data,
      filename: 'room_key_bundle',
      contentType: 'application/octet-stream',
    );
    // The bundle contains our current session.
    await clearOrUseOutboundGroupSession(room.id, wipe: true);
    Logs().i('[KeyManager] Sharing room key bundle with', userId);
    await client.sendToDeviceEncrypted(devices, EventTypes.RoomKeyBundle, {
      'room_id': room.id,
      'file': EncryptedFileInfo(
        url: uri,
        k: file.k,
        iv: file.iv,
        sha256: file.sha256,
      ).toJson(),
    });
  }

  static String _roomKeyBundlesCacheKey(RoomId roomId) =>
      'room_key_bundles_$roomId';

  /// Handles an incoming key bundle (MSC4268). It is imported right away if
  /// we accepted an invite of its sender less than a day ago, otherwise it is
  /// stored for [Room.join].
  Future<void> handleRoomKeyBundle(ToDeviceEvent event) async {
    if (!client.shareRoomKeyBundles) return;
    final roomId = event.content.tryGet<String>('room_id');
    // Only set for olm encrypted events with valid `sender_device_keys`.
    final senderDeviceKeys = event.senderDeviceKeys;
    if (roomId == null ||
        senderDeviceKeys == null ||
        EncryptedFileInfo.tryFromJson(
              event.content.tryGetMap<String, Object?>('file') ?? {},
            ) ==
            null) {
      Logs().w('[KeyManager] Ignoring invalid room key bundle');
      return;
    }
    final room = client.getRoomById(RoomId(roomId));
    if (room?.membership == Membership.join) {
      final ownMember = room!.getState(EventTypes.RoomMember, client.userID!);
      if (ownMember is! Event ||
          ownMember.prevContent?.tryGet<String>('membership') !=
              Membership.invite.name ||
          // TODO: We rely on unspecced `prev_sender` and information here.
          ownMember.unsigned?.tryGet<String>('prev_sender') != event.sender ||
          DateTime.now().difference(ownMember.originServerTs) >
              const Duration(days: 1)) {
        return;
      }
      runInRoot(() => importRoomKeyBundle(event));
      return;
    }
    final cacheKey = _roomKeyBundlesCacheKey(RoomId(roomId));
    final cached = await client.database.getCustomCacheObject(cacheKey);
    Logs().i('Store room key bundle from ${event.senderId} for later...');
    await client.database.cacheCustomObject(cacheKey, {
      ...?cached?.content,
      event.sender: {
        'content': event.content,
        'sender_device_keys': senderDeviceKeys.toJson(),
      },
    });
  }

  /// Loads the stored key bundle of the user who invited us to [room]. Call
  /// this before joining, as the join in the sync deletes it.
  Future<ToDeviceEvent?> loadRoomKeyBundle(Room room) async {
    final inviter = room.getState(EventTypes.RoomMember, client.userID!);
    if (!client.shareRoomKeyBundles || inviter == null) return null;
    final cached = await client.database.getCustomCacheObject(
      _roomKeyBundlesCacheKey(room.id),
    );
    final stored = cached?.content.tryGetMap<String, Object?>(inviter.senderId);
    final deviceKeys = stored?.tryGetMap<String, Object?>('sender_device_keys');
    final content = stored?.tryGetMap<String, Object?>('content');
    if (deviceKeys == null || content == null) return null;
    return ToDeviceEvent(
      sender: inviter.senderId,
      type: EventTypes.RoomKeyBundle,
      content: content,
      senderDeviceKeys: DeviceKeys.fromJson(deviceKeys, client),
    );
  }

  Future<void> clearRoomKeyBundles(RoomId roomId) async {
    final cacheKey = _roomKeyBundlesCacheKey(roomId);
    if (await client.database.getCustomCacheObject(cacheKey) == null) return;
    await client.database.cacheCustomObject(cacheKey, {});
  }

  /// Downloads and imports the keys of a key bundle (MSC4268) whose sender
  /// was already checked to be the inviter.
  Future<void> importRoomKeyBundle(ToDeviceEvent event) async {
    final roomId = RoomId(event.content.tryGet<String>('room_id') ?? '');
    final senderKeys = event.senderDeviceKeys;
    if (senderKeys == null) return;

    await client.updateUserDeviceKeys(additionalUsers: {event.sender});
    final device =
        client.userDeviceKeys[event.sender]?.deviceKeys[senderKeys.deviceId];
    if (device == null ||
        device.ed25519Key != senderKeys.ed25519Key ||
        !device.hasValidSignatureChain(verifiedByTheirMasterKey: true)) {
      Logs().w('[KeyManager] Ignoring room key bundle of unverified device');
      return;
    }

    final file = EncryptedFileInfo.tryFromJson(
      event.content.tryGetMap<String, Object?>('file') ?? {},
    );
    if (file == null) return;
    final downloadUri = await file.url.getDownloadUri(
      client,
      skipScanner: true,
    );
    final response = await client.httpClient.get(
      downloadUri,
      headers: {'authorization': 'Bearer ${client.accessToken}'},
    );
    if (response.statusCode >= 400) {
      client.unexpectedResponse(response, response.bodyBytes);
    }
    final decrypted = await client.nativeImplementations.decryptFile(
      EncryptedFile(
        data: response.bodyBytes,
        k: file.k,
        iv: file.iv,
        sha256: file.sha256,
      ),
    );
    if (decrypted == null) {
      Logs().w('[KeyManager] Unable to decrypt room key bundle');
      return;
    }
    final bundle = json.decode(utf8.decode(decrypted)) as Map<String, Object?>;

    final roomKeys = bundle.tryGetList<Map<String, Object?>>('room_keys');
    for (final key in roomKeys ?? <Map<String, Object?>>[]) {
      final sessionId = key.tryGet<String>('session_id');
      final senderKey = key.tryGet<String>('sender_key');
      if (key['room_id'] != roomId ||
          key['algorithm'] != AlgorithmTypes.megolmV1AesSha2 ||
          sessionId == null ||
          senderKey == null) {
        continue;
      }
      await setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        {
          ...key,
          'shared_history': true,
          Event.roomKeyForwarderField: {
            'user_id': event.sender,
            'device_id': device.deviceId,
          },
        },
        forwarded: true,
        senderClaimedKeys:
            key.tryGetMap<String, String>('sender_claimed_keys') ??
            <String, String>{},
      );
    }
    Logs().i('[KeyManager] Imported room key bundle of', event.sender);
  }

  StreamSubscription<SyncUpdate>? _uploadKeysOnSync;

  void dispose() {
    // ignore: discarded_futures
    _uploadKeysOnSync?.cancel();
  }
}

class KeyManagerKeyShareRequest {
  final String requestId;
  final List<DeviceKeys> devices;
  final Room room;
  final String sessionId;
  bool canceled;

  KeyManagerKeyShareRequest({
    required this.requestId,
    List<DeviceKeys>? devices,
    required this.room,
    required this.sessionId,
    this.canceled = false,
  }) : devices = devices ?? [];
}

class RoomKeyRequest extends ToDeviceEvent {
  KeyManager keyManager;
  KeyManagerKeyShareRequest request;

  RoomKeyRequest.fromToDeviceEvent(
    ToDeviceEvent toDeviceEvent,
    this.keyManager,
    this.request,
  ) : super(
        sender: toDeviceEvent.sender,
        content: toDeviceEvent.content,
        type: toDeviceEvent.type,
      );

  Room get room => request.room;

  DeviceKeys get requestingDevice => request.devices.first;

  Future<void> forwardKey([int? index]) async {
    if (request.canceled) {
      keyManager.incomingShareRequests.remove(request.requestId);
      return; // request is canceled, don't send anything
    }
    final room = this.room;
    final session = await keyManager.loadInboundGroupSession(
      room.id,
      request.sessionId,
    );
    if (session?.inboundGroupSession == null) {
      Logs().v("[KeyManager] Not forwarding key we don't have");
      return;
    }

    final message = session!.content.copy();
    // Not trustworthy in forwarded keys, see MSC4268
    message
      ..remove(Event.roomKeyForwarderField)
      ..remove('shared_history')
      ..remove('m.shared_history')
      ..remove('org.matrix.msc3061.shared_history');
    message['forwarding_curve25519_key_chain'] = List<String>.from(
      session.forwardingCurve25519KeyChain,
    );

    if (session.senderKey.isNotEmpty) {
      message['sender_key'] = session.senderKey;
    }
    message['sender_claimed_ed25519_key'] =
        session.senderClaimedKeys['ed25519'] ??
        (session.forwardingCurve25519KeyChain.isEmpty
            ? keyManager.encryption.fingerprintKey
            : null);
    message['session_key'] = session.inboundGroupSession!.exportAt(
      index ?? session.inboundGroupSession!.firstKnownIndex,
    );
    // send the actual reply of the key back to the requester
    await keyManager.client.sendToDeviceEncrypted(
      [requestingDevice],
      EventTypes.ForwardedRoomKey,
      message,
    );
    keyManager.incomingShareRequests.remove(request.requestId);
  }
}

/// you would likely want to use [NativeImplementations] and
/// [Client.nativeImplementations] instead
RoomKeys generateUploadKeysImplementation(GenerateUploadKeysArgs args) {
  try {
    final enc = vod.PkEncryption.fromPublicKey(
      vod.Curve25519PublicKey.fromBase64(args.pubkey),
    );
    // first we generate the payload to upload all the session keys in this chunk
    final roomKeys = RoomKeys(rooms: {});
    for (final dbSession in args.dbSessions) {
      final sess = SessionKey.fromDb(dbSession.dbSession, args.userId);
      if (!sess.isValid) {
        continue;
      }
      // create the room if it doesn't exist
      final roomKeyBackup = roomKeys.rooms[sess.roomId] ??= RoomKeyBackup(
        sessions: {},
      );
      // generate the encrypted content
      final payload = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'forwarding_curve25519_key_chain': sess.forwardingCurve25519KeyChain,
        'sender_key': sess.senderKey,
        'sender_claimed_keys': sess.senderClaimedKeys,
        'session_key': sess.inboundGroupSession!.exportAtFirstKnownIndex(),
        'shared_history': sess.sharedHistory,
      };
      // encrypt the content
      final encrypted = enc.encrypt(json.encode(payload));

      // aaaand finally add the session key to our payload
      final (ciphertext, mac, ephemeral) = encrypted.toBase64();
      roomKeyBackup.sessions[sess.sessionId] = KeyBackupData(
        firstMessageIndex: sess.inboundGroupSession!.firstKnownIndex,
        forwardedCount: sess.forwardingCurve25519KeyChain.length,
        isVerified: dbSession.verified, //device?.verified ?? false,
        sessionData: {
          'ephemeral': ephemeral,
          'ciphertext': ciphertext,
          'mac': mac,
        },
      );
    }
    return roomKeys;
  } catch (e, s) {
    Logs().e('[Key Manager] Error generating payload', e, s);
    rethrow;
  }
}

class DbInboundGroupSessionBundle {
  DbInboundGroupSessionBundle({
    required this.dbSession,
    required this.verified,
  });

  factory DbInboundGroupSessionBundle.fromJson(Map<dynamic, dynamic> json) =>
      DbInboundGroupSessionBundle(
        dbSession: StoredInboundGroupSession.fromJson(
          Map.from(json['dbSession']),
        ),
        verified: json['verified'],
      );

  Map<String, Object> toJson() => {
    'dbSession': dbSession.toJson(),
    'verified': verified,
  };
  StoredInboundGroupSession dbSession;
  bool verified;
}

class GenerateUploadKeysArgs {
  GenerateUploadKeysArgs({
    required this.pubkey,
    required this.dbSessions,
    required this.userId,
  });

  factory GenerateUploadKeysArgs.fromJson(Map<dynamic, dynamic> json) =>
      GenerateUploadKeysArgs(
        pubkey: json['pubkey'],
        dbSessions: (json['dbSessions'] as Iterable)
            .map((e) => DbInboundGroupSessionBundle.fromJson(e))
            .toList(),
        userId: json['userId'],
      );

  Map<String, Object> toJson() => {
    'pubkey': pubkey,
    'dbSessions': dbSessions.map((e) => e.toJson()).toList(),
    'userId': userId,
  };

  String pubkey;
  List<DbInboundGroupSessionBundle> dbSessions;
  String userId;
}
