// SPDX-FileCopyrightText: 2019-Present, 2020 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:http/http.dart' show Response;
import 'package:matrix/matrix.dart';
import 'package:matrix/src/models/timeline_chunk.dart';
import 'package:test/test.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import '../fake_client.dart';

void main() {
  group('Online Key Backup', tags: 'olm', () {
    Logs().level = Level.error;

    late Client client;

    const roomId = RoomId('!726s6s6q:example.com');
    const sessionId = 'ciM/JWTPrmiWPPZNkRLDPQYf9AW/I46bxyLSr+Bx5oU';
    const senderKey = 'JBG7ZaPn54OBC7TuIEiylW3BZ+7WcGQhFBPB9pogbAg';

    setUpAll(() async {
      await vod.init(wasmPath: './pkg/', libraryPath: './rust/target/debug/');

      client = await getClient();
    });

    test('basic things', () async {
      expect(client.encryption!.keyManager.enabled, true);
      expect(await client.encryption!.keyManager.isCached(), false);
      final handle = client.encryption!.ssss.open();
      await handle.unlock(recoveryKey: ssssKey);
      await handle.maybeCacheAll();
      expect(await client.encryption!.keyManager.isCached(), true);
    });

    test('load key', () async {
      client.encryption!.keyManager.clearInboundGroupSessions();
      await client.encryption!.keyManager.request(
        client.getRoomById(roomId)!,
        sessionId,
        senderKey,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.sessionId,
        sessionId,
      );
    });

    test('failed backup request can be retried', () async {
      final keyManager = client.encryption!.keyManager;
      keyManager.clearInboundGroupSessions();
      final room = client.getRoomById(roomId)!;
      final path =
          '/client/v3/room_keys/keys/${Uri.encodeComponent(roomId)}/${Uri.encodeComponent(sessionId)}?version=5';
      final api = FakeMatrixApi.currentApi!.api['GET']!;
      final backupKey = api[path];
      api[path] = (_) => {'errcode': 'M_LIMIT_EXCEEDED', 'error': 'slow down'};
      await expectLater(
        keyManager.maybeAutoRequest(
          room,
          sessionId,
          senderKey,
          awaitRequest: true,
        ),
        throwsA(isA<MatrixException>()),
      );
      // A rate limit is retried once inside loadSingleKey.
      var calls = 0;
      api[path] = (req) => calls++ == 0
          ? {
              'errcode': 'M_LIMIT_EXCEEDED',
              'error': 'slow down',
              'retry_after_ms': 1,
            }
          : backupKey!(req);
      await keyManager.maybeAutoRequest(
        room,
        sessionId,
        senderKey,
        awaitRequest: true,
      );
      expect(
        keyManager.getInboundGroupSession(roomId, sessionId)?.sessionId,
        sessionId,
      );
      expect(calls, 2);
    });

    test(
      'a request that found no key is retried once the backup changed',
      () async {
        final keyManager = client.encryption!.keyManager;
        keyManager.clearInboundGroupSessions();
        final room = client.getRoomById(roomId)!;
        final keyPath =
            '/client/v3/room_keys/keys/${Uri.encodeComponent(roomId)}/${Uri.encodeComponent(sessionId)}?version=5';
        const versionPath = '/client/v3/room_keys/version';
        final api = FakeMatrixApi.currentApi!.api['GET']!;
        final backupKey = api[keyPath];
        final version = api[versionPath];
        addTearDown(() {
          api[keyPath] = backupKey;
          api[versionPath] = version;
        });
        var etag = '0';
        api[versionPath] = (req) => {...version(req), 'etag': etag};
        var calls = 0;
        // The key is missing until another device uploads it.
        api[keyPath] = (req) => calls++ == 0
            ? {'errcode': 'M_NOT_FOUND', 'error': 'not uploaded yet'}
            : backupKey(req);
        Future<void> request() async => keyManager.maybeAutoRequest(
          room,
          sessionId,
          senderKey,
          awaitRequest: true,
        );
        await keyManager.getRoomKeysBackupInfo(false);

        await request();
        await request();
        expect(calls, 1, reason: 'the backup did not change since the miss');
        expect(keyManager.getInboundGroupSession(roomId, sessionId), isNull);

        // The upload changes the etag; the cached version info picks it up.
        etag = '1';
        await keyManager.getRoomKeysBackupInfo(false);
        await request();
        expect(calls, 2);
        expect(
          keyManager.getInboundGroupSession(roomId, sessionId)?.sessionId,
          sessionId,
        );
      },
    );

    test(
      'a to-device key request is not repeated when the backup changed',
      () async {
        final keyManager = client.encryption!.keyManager;
        keyManager.clearInboundGroupSessions();
        final room = client.getRoomById(roomId)!;
        final keyPath =
            '/client/v3/room_keys/keys/${Uri.encodeComponent(roomId)}/${Uri.encodeComponent(sessionId)}?version=5';
        const versionPath = '/client/v3/room_keys/version';
        final api = FakeMatrixApi.currentApi!.api['GET']!;
        final backupKey = api[keyPath];
        final version = api[versionPath];
        addTearDown(() {
          api[keyPath] = backupKey;
          api[versionPath] = version;
        });
        var etag = '0';
        api[versionPath] = (req) => {...version(req), 'etag': etag};
        api[keyPath] = (req) => {
          'errcode': 'M_NOT_FOUND',
          'error': 'not in it',
        };
        int keyRequests() => FakeMatrixApi.calledEndpoints.entries
            .where(
              (e) => e.key.startsWith(
                '/client/v3/sendToDevice/m.room_key_request',
              ),
            )
            .fold(0, (n, e) => n + e.value.length);
        Future<void> request() async => keyManager.maybeAutoRequest(
          room,
          sessionId,
          senderKey,
          onlineKeyBackupOnly: false,
          awaitRequest: true,
        );
        await keyManager.getRoomKeysBackupInfo(false);

        await request();
        final sent = keyRequests();
        expect(sent, greaterThan(0));

        etag = '1';
        await keyManager.getRoomKeysBackupInfo(false);
        await request();
        expect(keyRequests(), sent);
      },
    );

    test('Load all Room Keys', () async {
      final keyManager = client.encryption!.keyManager;
      const roomId = RoomId('!getroomkeys726s6s6q:example.com');
      const sessionId = 'ciM/JWTPrmiWPPZNkRLDPQYf9AW/I46bxyLSr+Bx5oU';
      expect(keyManager.getInboundGroupSession(roomId, sessionId), null);
      await client.encryption!.keyManager.loadAllKeysFromRoom(roomId);
      expect(
        keyManager.getInboundGroupSession(roomId, sessionId)?.sessionId,
        sessionId,
      );
    });

    test('share room key bundle', () async {
      final keyManager = client.encryption!.keyManager;
      final room = client.getRoomById(roomId)!;
      void setHistoryVisibility(HistoryVisibility visibility) => room.setState(
        Event(
          type: EventTypes.HistoryVisibility,
          content: {'history_visibility': visibility.text},
          stateKey: '',
          eventId: EventId('\$history_visibility'),
          senderId: client.userID!,
          originServerTs: DateTime.now(),
          room: room,
        ),
      );
      await keyManager.createOutboundGroupSession(roomId);
      client.shareRoomKeyBundles = true;

      // Nothing is shared if new members may not see the history.
      setHistoryVisibility(HistoryVisibility.invited);
      FakeMatrixApi.calledEndpoints.clear();
      await keyManager.shareRoomKeyBundle(room, client.userID!);
      expect(FakeMatrixApi.calledEndpoints, isEmpty);
      expect(keyManager.getOutboundGroupSession(roomId), isNotNull);

      setHistoryVisibility(HistoryVisibility.shared);
      await keyManager.shareRoomKeyBundle(
        room,
        // Only our own devices are cross-signed in the fixtures.
        client.userID!,
      );
      final endpoints = FakeMatrixApi.calledEndpoints.keys;
      expect(endpoints, contains('/media/v3/upload?filename=room_key_bundle'));
      expect(
        endpoints.any(
          (k) => k.startsWith('/client/v3/sendToDevice/m.room.encrypted'),
        ),
        true,
      );
      // The keys are not stored locally.
      expect(
        keyManager.getInboundGroupSession(
          roomId,
          'ciM/JWTPrmiWPPZNkRLDPQYf9AW/I46bxyLSr+Bx5oU',
        ),
        null,
      );
      // The bundle contains the current session, so it must be rotated.
      expect(keyManager.getOutboundGroupSession(roomId), null);
    });

    test('receive room key bundle', () async {
      final keyManager = client.encryption!.keyManager;
      // Only our own devices are cross-signed in the fixtures.
      final sender = client.userDeviceKeys[client.userID]!.deviceKeys.values
          .firstWhere(
            (d) => d.hasValidSignatureChain(verifiedByTheirMasterKey: true),
          );
      const roomId = RoomId('!localpart:example.com');
      final room = Room(
        id: roomId,
        membership: Membership.invite,
        client: client,
      );
      client.rooms.add(room);
      room.setState(
        Event(
          type: EventTypes.RoomMember,
          content: {'membership': 'invite'},
          stateKey: client.userID,
          eventId: EventId('\$invite'),
          senderId: sender.userId,
          originServerTs: DateTime.now(),
          room: room,
        ),
      );

      final session = vod.GroupSession();
      final file = await encryptFile(
        utf8.encode(
          json.encode({
            'room_keys': [
              {
                'algorithm': AlgorithmTypes.megolmV1AesSha2,
                'room_id': roomId,
                'sender_key': sender.curve25519Key,
                'session_id': session.sessionId,
                'session_key': vod.InboundGroupSession(
                  session.sessionKey,
                ).exportAt(0),
                'sender_claimed_keys': {'ed25519': sender.ed25519Key},
              },
            ],
            'withheld': [],
          }),
        ),
      );
      FakeMatrixApi
              .currentApi!
              .api['GET']!['/client/v1/media/download/example.com/room_key_bundle'] =
          (_) => Response.bytes(file.data, 200);
      final bundle = ToDeviceEvent(
        sender: sender.userId,
        type: EventTypes.RoomKeyBundle,
        content: {
          'room_id': roomId,
          'file': {
            'url': 'mxc://example.com/room_key_bundle',
            'key': {'k': file.k},
            'iv': file.iv,
            'hashes': {'sha256': file.sha256},
          },
        },
        senderDeviceKeys: sender,
      );

      client.shareRoomKeyBundles = false;
      await client.encryption!.handleToDeviceEvent(bundle);
      client.shareRoomKeyBundles = true;
      expect(await keyManager.loadRoomKeyBundle(room), null);
      await client.encryption!.handleToDeviceEvent(
        ToDeviceEvent(
          sender: sender.userId,
          type: EventTypes.RoomKeyBundle,
          content: {'room_id': roomId},
          senderDeviceKeys: sender,
        ),
      );
      expect(await keyManager.loadRoomKeyBundle(room), null);

      // Stored until we join.
      await client.encryption!.handleToDeviceEvent(bundle);
      expect(
        keyManager.getInboundGroupSession(roomId, session.sessionId),
        null,
      );
      await room.join();
      expect(
        keyManager
            .getInboundGroupSession(roomId, session.sessionId)
            ?.sharedHistory,
        true,
      );
      final event = client.encryption!.decryptRoomEventSync(
        Event(
          type: EventTypes.Encrypted,
          content: {
            'algorithm': AlgorithmTypes.megolmV1AesSha2,
            'sender_key': sender.curve25519Key,
            'session_id': session.sessionId,
            'ciphertext': session.encrypt(
              json.encode({
                'type': EventTypes.Message,
                'content': {'msgtype': 'm.text', 'body': 'history'},
                'room_id': roomId,
              }),
            ),
          },
          eventId: EventId('\$history'),
          senderId: sender.userId,
          originServerTs: DateTime.now(),
          room: room,
        ),
      );
      expect(event.body, 'history');
      expect(event.roomKeyForwarder?.userId, sender.userId);
      expect(event.roomKeyForwarder?.deviceId, sender.deviceId);
      expect(
        Event.fromJson(event.toJson(), room).roomKeyForwarder,
        event.roomKeyForwarder,
      );

      // A join or leave in the sync deletes the stored bundles.
      await client.encryption!.handleToDeviceEvent(bundle);
      expect(await keyManager.loadRoomKeyBundle(room), isNotNull);
      await client.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(join: {roomId: JoinedRoomUpdate()}),
        ),
      );
      expect(await keyManager.loadRoomKeyBundle(room), null);
    });

    test('Load all Keys', () async {
      final keyManager = client.encryption!.keyManager;
      const roomId = RoomId('!getallkeys726s6s6q:example.com');
      const sessionId = 'ciM/JWTPrmiWPPZNkRLDPQYf9AW/I46bxyLSr+Bx5oU';
      expect(keyManager.getInboundGroupSession(roomId, sessionId), null);
      await client.encryption!.keyManager.loadAllKeys();
      expect(
        keyManager.getInboundGroupSession(roomId, sessionId)?.sessionId,
        sessionId,
      );
    });

    test('upload key', () async {
      final session = vod.GroupSession();
      final inbound = vod.InboundGroupSession(session.sessionKey);

      final senderKey = client.identityKey;
      const roomId = RoomId('!someroom:example.org');
      final sessionId = inbound.sessionId;
      // set a payload...
      final sessionPayload = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': roomId,
        'forwarding_curve25519_key_chain': [client.identityKey],
        'session_id': sessionId,
        'session_key': inbound.exportAt(1),
        'sender_key': senderKey,
        'sender_claimed_ed25519_key': client.fingerprintKey,
        'shared_history': true,
      };
      FakeMatrixApi.calledEndpoints.clear();
      await client.encryption!.keyManager.setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        sessionPayload,
        forwarded: true,
      );
      var dbSessions = await client.database.getInboundGroupSessionsToUpload();
      expect(dbSessions.isNotEmpty, true);
      await client.encryption!.keyManager.uploadInboundGroupSessions();
      await FakeMatrixApi.firstWhereValue(
        '/client/v3/room_keys/keys?version=5',
      );
      final payload = FakeMatrixApi
          .calledEndpoints['/client/v3/room_keys/keys?version=5']!
          .first;
      dbSessions = await client.database.getInboundGroupSessionsToUpload();
      expect(dbSessions.isEmpty, true);

      final onlineKeys = RoomKeys.fromJson(json.decode(payload));
      client.encryption!.keyManager.clearInboundGroupSessions();
      var ret = client.encryption!.keyManager.getInboundGroupSession(
        roomId,
        sessionId,
      );
      expect(ret, null);
      await client.encryption!.keyManager.loadFromResponse(onlineKeys);
      ret = client.encryption!.keyManager.getInboundGroupSession(
        roomId,
        sessionId,
      );
      expect(ret?.sharedHistory, true);
    });

    test(
      'searchEvents, Timeline.export and archived timeline history decrypt events whose session is only in online key backup',
      () async {
        const backupRoomId = RoomId('!searchBackupOnly:example.com');
        const searchBody = 'a needle in the encrypted haystack';
        const timelineBody = 'from the timeline';
        const databaseBody = 'from the database';

        // A room the client already knows (maybeAutoRequest looks it up in
        // client.rooms) and that has no older history to fetch.
        final room = Room(client: client, id: backupRoomId, prev_batch: '');
        client.rooms.add(room);

        // Call before [encryptedEvent]. The backup key is exported at index 0,
        // which is wrong once a message has been encrypted.
        void putInOnlineBackup(
          vod.GroupSession session, {
          RoomId roomId = backupRoomId,
        }) {
          final inbound = vod.InboundGroupSession(session.sessionKey);
          final encryptor = vod.PkEncryption.fromPublicKey(
            vod.Curve25519PublicKey.fromBase64(
              'GXYaxqhNhUK28zUdxOmEsFRguz+PzBsDlTLlF0O0RkM',
            ),
          );
          final (ct, mac, ephemeral) = encryptor
              .encrypt(
                json.encode({
                  'algorithm': AlgorithmTypes.megolmV1AesSha2,
                  'forwarding_curve25519_key_chain': <String>[],
                  'sender_key': client.identityKey,
                  'sender_claimed_keys': {'ed25519': client.fingerprintKey},
                  'session_key': inbound.exportAt(0),
                }),
              )
              .toBase64();
          FakeMatrixApi
                  .currentApi!
                  .api['GET']!['/client/v3/room_keys/keys/${Uri.encodeComponent(roomId)}/${Uri.encodeComponent(session.sessionId)}?version=5'] =
              (_) => {
                'first_message_index': 0,
                'forwarded_count': 0,
                'is_verified': true,
                'session_data': {
                  'ephemeral': ephemeral,
                  'ciphertext': ct,
                  'mac': mac,
                },
              };
        }

        Event encryptedEvent(
          vod.GroupSession session, {
          required EventId eventId,
          required String body,
        }) => Event(
          eventId: eventId,
          type: EventTypes.Encrypted,
          content: {
            'algorithm': AlgorithmTypes.megolmV1AesSha2,
            'sender_key': client.identityKey,
            'session_id': session.sessionId,
            'ciphertext': session.encrypt(
              json.encode({
                'type': 'm.room.message',
                'content': {'msgtype': 'm.text', 'body': body},
              }),
            ),
            'device_id': client.deviceID,
          },
          senderId: UserId('@alice:example.com'),
          originServerTs: DateTime.now(),
          room: room,
        );

        void mockRoomHistory(Event event) {
          FakeMatrixApi
                  .currentApi!
                  .api['GET']!['/client/v3/rooms/${Uri.encodeComponent(backupRoomId)}/messages?from&dir=b&limit=1000&filter=%7B%22types%22%3A%5B%22m.room.message%22%2C%22m.room.encrypted%22%5D%7D'] =
              (_) => {
                'chunk': [event.toJson()],
                'end': 't_search_end',
                'start': 't_search_start',
              };
        }

        // 1. A session this client has never seen.
        final searchSession = vod.GroupSession();

        // 2. Only the online key backup has that session.
        putInOnlineBackup(searchSession);

        // 3. Room history returns one message encrypted with it.
        final searchEvent = encryptedEvent(
          searchSession,
          eventId: EventId('\$search'),
          body: searchBody,
        );
        mockRoomHistory(searchEvent);

        // 4. The client has not stored that session.
        expect(
          client.encryption!.keyManager.getInboundGroupSession(
            backupRoomId,
            searchSession.sessionId,
          ),
          isNull,
        );

        // 5. searchEvents decrypts the message using the backup.
        final found = await room.searchEvents(searchFunc: (_) => true);
        expect(found.events.map((event) => event.body), contains(searchBody));

        // 6. Search stored that session, so export needs a new one.
        final exportSession = vod.GroupSession();
        putInOnlineBackup(exportSession);

        // 7. One event is on the timeline and one is only in the database.
        //    Export skips one stored row per event already on the timeline.
        final timelineEvent = encryptedEvent(
          exportSession,
          eventId: EventId('\$timeline'),
          body: timelineBody,
        );
        final databaseEvent = encryptedEvent(
          exportSession,
          eventId: EventId('\$database'),
          body: databaseBody,
        );
        for (final event in [timelineEvent, databaseEvent]) {
          await client.database.storeEventUpdate(
            backupRoomId,
            event,
            EventUpdateType.history,
            client,
          );
        }

        // 8. Export decrypts both without asking the server.
        room.prev_batch = null;
        final timeline = Timeline(
          room: room,
          chunk: TimelineChunk(events: [timelineEvent]),
        );
        final complete = await timeline.export().last as ExportComplete;
        timeline.cancelSubscriptions();
        expect(complete.events.map((event) => event.body), [
          timelineBody,
          databaseBody,
        ]);

        // 9. An archived room isn't in client.rooms, so the listing and later
        //    history both wait for the key backup.
        const archiveRoomId = RoomId('!archiveBackupOnly:example.com');
        const archiveBody = 'from the archive';
        const archiveHistoryBody = 'from the archive history';
        final archiveSession = vod.GroupSession();
        putInOnlineBackup(archiveSession, roomId: archiveRoomId);
        final archiveEvent = encryptedEvent(
          archiveSession,
          eventId: EventId('\$archive'),
          body: archiveBody,
        );
        // A session whose backup lookup keeps failing is only requested once,
        // not once per event.
        final rateLimitedSession = vod.GroupSession();
        var rateLimitedCalls = 0;
        FakeMatrixApi
                .currentApi!
                .api['GET']!['/client/v3/room_keys/keys/${Uri.encodeComponent(archiveRoomId)}/${Uri.encodeComponent(rateLimitedSession.sessionId)}?version=5'] =
            (_) {
              rateLimitedCalls++;
              return {
                'errcode': 'M_LIMIT_EXCEEDED',
                'error': 'slow down',
                'retry_after_ms': 1,
              };
            };
        final rateLimitedEvents = [
          for (var i = 0; i < 3; i++)
            encryptedEvent(
              rateLimitedSession,
              eventId: EventId('\$rateLimited$i'),
              body: 'rate limited $i',
            ).toJson(),
        ];
        FakeMatrixApi
                .currentApi!
                .api['GET']!['/client/v3/sync?filter=%7B%22room%22%3A%7B%22include_leave%22%3Atrue%2C%22state%22%3A%7B%22lazy_load_members%22%3Atrue%7D%2C%22timeline%22%3A%7B%22limit%22%3A10%7D%7D%7D&timeout=0'] =
            (_) => {
              'next_batch': 't_archive',
              'rooms': {
                'leave': {
                  archiveRoomId: {
                    'state': {
                      'events': [
                        {
                          'type': EventTypes.Encryption,
                          'state_key': '',
                          'content': {
                            'algorithm': AlgorithmTypes.megolmV1AesSha2,
                          },
                          'event_id': '\$encryption',
                          'sender': '@alice:example.com',
                          'origin_server_ts': 0,
                        },
                      ],
                    },
                    'timeline': {
                      'events': [archiveEvent.toJson(), ...rateLimitedEvents],
                      'prev_batch': 't_archive_prev',
                    },
                  },
                },
              },
            };
        final archive = await client.loadArchiveWithTimeline();
        expect(
          archive.single.timeline.events.map((event) => event.body),
          contains(archiveBody),
        );
        // One request plus its rate-limit retry inside loadSingleKey.
        expect(rateLimitedCalls, 2);

        final archiveHistorySession = vod.GroupSession();
        putInOnlineBackup(archiveHistorySession, roomId: archiveRoomId);
        final archiveHistoryEvent = encryptedEvent(
          archiveHistorySession,
          eventId: EventId('\$archiveHistory'),
          body: archiveHistoryBody,
        );
        FakeMatrixApi
                .currentApi!
                .api['GET']!['/client/v3/rooms/${Uri.encodeComponent(archiveRoomId)}/messages?from=t_archive_prev&dir=b&limit=30&filter=%7B%22lazy_load_members%22%3Atrue%7D'] =
            (_) => {
              'chunk': [archiveHistoryEvent.toJson()],
              'start': 't_archive_prev',
              'end': 't_archive_end',
            };
        await archive.single.timeline.requestHistory();
        expect(
          archive.single.timeline.events.map((event) => event.body),
          contains(archiveHistoryBody),
        );
        archive.single.timeline.cancelSubscriptions();
      },
    );

    test('dispose client', () async {
      await client.dispose(closeDatabase: false);
    });
  });
}
