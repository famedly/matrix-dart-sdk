// SPDX-FileCopyrightText: 2019, 2020 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:matrix/encryption/utils/stored_inbound_group_session.dart';
import 'package:matrix/matrix.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

import 'fake_database.dart';

String createLargeString(String character, int desiredSize) {
  final buffer = StringBuffer();

  while (buffer.length < desiredSize) {
    buffer.write(character);
  }

  return buffer.toString();
}

void main() {
  final databaseBuilders = {'Matrix SDK Database': getMatrixSdkDatabase};

  for (final databaseBuilder in databaseBuilders.entries) {
    group('Test ${databaseBuilder.key}', tags: 'olm', () {
      late DatabaseApi database;
      late int toDeviceQueueIndex;

      test('Setup', () async {
        database = await databaseBuilder.value();
      });
      test('transaction', () async {
        var counter = 0;
        await database.transaction(() async {
          expect(counter++, 0);
          await database.transaction(() async {
            expect(counter++, 1);
            await Future.delayed(Duration(milliseconds: 50));
            expect(counter++, 2);
          });
          expect(counter++, 3);
        });
      });
      test('insertIntoToDeviceQueue', () async {
        toDeviceQueueIndex = await database.insertIntoToDeviceQueue(
          'm.test',
          'txnId',
          '{"foo":"bar"}',
        );
      });
      test('getToDeviceEventQueue', () async {
        final toDeviceQueue = await database.getToDeviceEventQueue();
        expect(toDeviceQueue.first.type, 'm.test');
      });
      test('deleteFromToDeviceQueue', () async {
        await database.deleteFromToDeviceQueue(toDeviceQueueIndex);
        final toDeviceQueue = await database.getToDeviceEventQueue();
        expect(toDeviceQueue.isEmpty, true);
      });
      test('insertIntoToDeviceQueue twice in the same millisecond', () async {
        // Both ids are computed synchronously before the first await.
        final ids = await Future.wait([
          database.insertIntoToDeviceQueue('m.test', 'txnId1', '{}'),
          database.insertIntoToDeviceQueue('m.test', 'txnId2', '{}'),
        ]);
        expect(ids.toSet().length, 2);
        final toDeviceQueue = await database.getToDeviceEventQueue();
        expect(toDeviceQueue.map((e) => e.txnId).toSet(), {'txnId1', 'txnId2'});
        for (final id in ids) {
          await database.deleteFromToDeviceQueue(id);
        }
      });
      test('storeFile and deleteFile', () async {
        await database.storeFile(
          Uri.parse('mxc://test'),
          Uint8List.fromList([0]),
          0,
        );
        final file = await database.getFile(Uri.parse('mxc://test'));
        expect(file != null, database.supportsFileStoring);

        final result = await database.deleteFile(Uri.parse('mxc://test'));
        expect(result, database.supportsFileStoring);
        if (result) {
          final file = await database.getFile(Uri.parse('mxc://test'));
          expect(file, null);
        }
      });
      test('getFile', () async {
        await database.getFile(Uri.parse('mxc://test'));
      });
      test('deleteOldFiles', () async {
        await database.deleteOldFiles(1);
        final file = await database.getFile(Uri.parse('mxc://test'));
        expect(file == null, true);
      });
      test('storeRoomUpdate', () async {
        final roomUpdate = JoinedRoomUpdate.fromJson({
          'highlight_count': 0,
          'notification_count': 0,
          'limited_timeline': false,
          'membership': Membership.join,
        });
        final client = Client(
          'testclient',
          database: await getMatrixSdkDatabase(),
        );
        await database.storeRoomUpdate(
          RoomId('!testroom'),
          roomUpdate,
          null,
          client,
        );
        final rooms = await database.getRoomList(client);
        expect(rooms.single.id, '!testroom');
      });
      test('getSingleRoom', () async {
        final room = await database.getSingleRoom(
          Client('testclient', database: await getMatrixSdkDatabase()),
          RoomId('!testroom'),
        );
        expect(room?.id, '!testroom');
      });
      test('storeLatestReceiptState', () async {
        await database.storeLatestReceiptState(
          RoomId('!testroom'),
          LatestReceiptState(
            global: LatestReceiptStateForTimeline(
              latestOwnReceipt: LatestReceiptStateData(
                EventId('\$1234'),
                DateTime.now().millisecondsSinceEpoch,
              ),
              ownPrivate: null,
              ownPublic: null,
              otherUsers: {},
            ),
          ),
        );
        final room = await database.getSingleRoom(
          Client('testclient', database: await getMatrixSdkDatabase()),
          RoomId('!testroom'),
        );
        expect(room?.id, '!testroom');
        expect(room!.receiptState.global.latestOwnReceipt!.eventId, '\$1234');
        final rooms = await database.getRoomList(
          Client('testclient', database: await getMatrixSdkDatabase()),
        );
        expect(rooms.single.id, '!testroom');
        expect(
          rooms.single.receiptState.global.latestOwnReceipt!.eventId,
          '\$1234',
        );
      });
      test('getRoomList', () async {
        final list = await database.getRoomList(
          Client('testclient', database: await getMatrixSdkDatabase()),
        );
        expect(list.single.id, '!testroom');
      });
      test('setRoomPrevBatch', () async {
        final client = Client(
          'testclient',
          database: await getMatrixSdkDatabase(),
        );
        await database.setRoomPrevBatch('1234', RoomId('!testroom'), client);
        final rooms = await database.getRoomList(client);
        expect(rooms.single.prev_batch, '1234');
      });
      test('forgetRoom', () async {
        await database.forgetRoom(RoomId('!testroom'));
        final rooms = await database.getRoomList(
          Client('testclient', database: await getMatrixSdkDatabase()),
        );
        expect(rooms.isEmpty, true);
      });
      test('getClient', () async {
        await database.getClient('name');
      });
      test('storeClient', () async {
        final now = DateTime.now();
        await database.storeClient(
          homeserverUrl: 'homeserverUrl',
          token: 'token',
          tokenExpiresAt: now,
          refreshToken: 'refresh_token',
          userId: UserId('userId'),
          deviceId: DeviceId('deviceId'),
          deviceName: 'deviceName',
          prevBatch: 'prevBatch',
          olmAccount: 'olmAccount',
          oidcClientId: 'abcd1234',
        );

        final client = await database.getClient('name');
        expect(client?['token'], 'token');
        expect(
          client?['token_expires_at'],
          now.millisecondsSinceEpoch.toString(),
        );

        await database.storeClient(
          homeserverUrl: 'homeserverUrl',
          token: 'token_different',
          tokenExpiresAt: DateTime.now(),
          refreshToken: 'refresh_token',
          userId: UserId('userId'),
          deviceId: DeviceId('deviceId'),
          deviceName: 'deviceName',
          prevBatch: 'prevBatch',
          olmAccount: 'olmAccount',
          oidcClientId: 'abcd1234',
        );
        final updatedClient = await database.getClient('name');
        expect(updatedClient?['token'], 'token_different');
      });
      test('updateClientKeys', () async {
        await database.updateClientKeys('olmAccount2');
        final client = await database.getClient('name');
        expect(client?['olm_account'], 'olmAccount2');
      });
      test('storeSyncFilterId', () async {
        await database.storeSyncFilterId('1234');
        final client = await database.getClient('name');
        expect(client?['sync_filter_id'], '1234');
      });
      test('getAccountData', () async {
        await database.getAccountData();
      });
      test('storeAccountData', () async {
        await database.storeAccountData('m.test', {'foo': 'bar'});
        final events = await database.getAccountData();
        expect(events.values.single.type, 'm.test');

        await database.storeAccountData('m.abc+de', {'foo': 'bar'});
        final events2 = await database.getAccountData();
        expect(
          events2.values.any((element) => element.type == 'm.abc+de'),
          true,
        );
      });
      test('Database can write and read 5MB data', () async {
        final hugeDataObject = {'foo': createLargeString('A', 5 * 1000 * 1000)};

        await database.storeAccountData('m.huge_data_test', hugeDataObject);

        final events = await database.getAccountData();

        expect(
          events.values.any((data) => data.type == 'm.huge_data_test'),
          true,
        );
      });
      test('storeEventUpdate', () async {
        await database.storeEventUpdate(
          RoomId('!testroom:example.com'),
          MatrixEvent.fromJson({
            'type': EventTypes.Message,
            'content': {
              'body': '* edit 3',
              'msgtype': 'm.text',
              'm.new_content': {'body': 'edit 3', 'msgtype': 'm.text'},
              'm.relates_to': {
                'event_id': '\$source',
                'rel_type': RelationshipTypes.edit,
              },
            },
            'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
            'event_id': '\$event:example.com',
            'sender': '@bob:example.org',
            // Synced later in getEventList.
            'unsigned': {messageSendingStatusKey: EventStatus.sent.intValue},
          }),
          EventUpdateType.timeline,
          Client('testclient', database: await getMatrixSdkDatabase()),
        );
      });
      test('storeEventUpdate (state)', () async {
        const roomid = RoomId('!testrooma:example.com');
        final client = Client(
          'testclient',
          database: await getMatrixSdkDatabase(),
        );

        await database.storeRoomUpdate(
          roomid,
          JoinedRoomUpdate(),
          null,
          client,
        );

        await database.storeRoomAccountData(
          roomid,
          BasicEvent(content: {'foo': 'bar'}, type: 'm.test'),
        );

        await database.storeEventUpdate(
          roomid,
          MatrixEvent.fromJson({
            'type': EventTypes.RoomName,
            'content': {'name': 'start'},
            'event_id': '\$eventstart:example.com',
            'sender': '@bob:example.org',
            'state_key': '',
            'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
          }),
          EventUpdateType.timeline,
          client,
        );

        var room = await database.getSingleRoom(client, roomid);

        expect(room, isNotNull);

        expect(room?.name, 'start');

        expect(room?.roomAccountData['m.test']?.content, {'foo': 'bar'});

        await database.storeEventUpdate(
          roomid,
          MatrixEvent.fromJson({
            'type': EventTypes.RoomName,
            'content': {'name': 'update'},
            'event_id': '\$eventupdate:example.com',
            'sender': '@bob:example.org',
            'state_key': '',
            'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
          }),
          EventUpdateType.timeline,
          client,
        );

        room = await database.getSingleRoom(client, roomid);

        expect(room?.name, 'update');

        await database.storeEventUpdate(
          roomid,
          MatrixEvent.fromJson({
            'type': EventTypes.RoomName,
            'content': {'name': 'update2'},
            'event_id': '\$eventupdate2:example.com',
            'sender': '@bob:example.org',
            'state_key': '',
            'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
          }),
          EventUpdateType.state,
          client,
        );

        room = await database.getSingleRoom(client, roomid);

        expect(room?.name, 'update2');

        await database.storeEventUpdate(
          roomid,
          StrippedStateEvent.fromJson({
            'type': EventTypes.RoomName,
            'content': {'name': 'update3'},
            'event_id': '\$eventupdate3:example.com',
            'sender': '@bob:example.org',
            'state_key': '',
          }),
          EventUpdateType.inviteState,
          client,
        );

        room = await database.getSingleRoom(client, roomid);

        expect(room?.name, 'update3');

        await database.storeEventUpdate(
          roomid,
          MatrixEvent.fromJson({
            'type': EventTypes.RoomName,
            'content': {'name': 'notupdate'},
            'event_id': '\$eventnotupdate:example.com',
            'sender': '@bob:example.org',
            'state_key': '',
            'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
          }),
          EventUpdateType.history,
          client,
        );

        room = await database.getSingleRoom(client, roomid);

        expect(room?.name, 'update3');
      });
      test('getEventById', () async {
        final event = await database.getEventById(
          EventId('\$event:example.com'),
          Room(
            id: RoomId('!testroom:example.com'),
            client: Client(
              'testclient',
              database: await getMatrixSdkDatabase(),
            ),
          ),
        );
        expect(event?.type, EventTypes.Message);
      });
      test('getEventList', () async {
        final room = Room(
          id: RoomId('!testroom:example.com'),
          client: Client('testclient', database: await getMatrixSdkDatabase()),
        );
        // A newer event arrives, then the sent event comes down the sync and
        // must move to the front.
        for (final eventId in [
          const EventId('\$other:example.com'),
          const EventId('\$event:example.com'),
        ]) {
          await database.storeEventUpdate(
            room.id,
            MatrixEvent(
              type: EventTypes.Message,
              content: {},
              senderId: UserId('@bob:example.org'),
              eventId: eventId,
              originServerTs: DateTime.now(),
            ),
            EventUpdateType.timeline,
            room.client,
          );
        }
        final events = await database.getEventList(room);
        expect(events.map((e) => e.eventId), [
          '\$event:example.com',
          '\$other:example.com',
        ]);
      });
      test('getUser', () async {
        final user = await database.getUser(
          UserId('@bob:example.org'),
          Room(
            id: RoomId('!testroom:example.com'),
            client: Client(
              'testclient',
              database: await getMatrixSdkDatabase(),
            ),
          ),
        );
        expect(user, null);
      });
      test('getUsers', () async {
        final users = await database.getUsers(
          Room(
            id: RoomId('!testroom:example.com'),
            client: Client(
              'testclient',
              database: await getMatrixSdkDatabase(),
            ),
          ),
        );
        expect(users.isEmpty, true);
      });
      test('removeEvent', () async {
        await database.removeEvent(
          EventId('\$event:example.com'),
          RoomId('!testroom:example.com'),
        );
        final event = await database.getEventById(
          EventId('\$event:example.com'),
          Room(
            id: RoomId('!testroom:example.com'),
            client: Client(
              'testclient',
              database: await getMatrixSdkDatabase(),
            ),
          ),
        );
        expect(event, null);
      });
      test('room key bundles', () async {
        const roomId = RoomId('!room:example.com');
        const senderId = UserId('@alice:example.com');
        expect(await database.getRoomKeyBundle(roomId, senderId), null);
        await database.storeRoomKeyBundle(roomId, senderId, {
          'sender_key': 'abc',
          'file': {'url': 'mxc://example.com/abc'},
        });
        expect(await database.getRoomKeyBundle(roomId, senderId), {
          'sender_key': 'abc',
          'file': {'url': 'mxc://example.com/abc'},
        });
        expect(
          await database.getRoomKeyBundle(roomId, UserId('@bob:example.com')),
          null,
        );
        await database.removeRoomKeyBundle(roomId, senderId);
        expect(await database.getRoomKeyBundle(roomId, senderId), null);
      });
      test('pending room key bundles', () async {
        const roomId = RoomId('!room:example.com');
        await database.storePendingRoomKeyBundle(roomId, {
          'inviter': '@alice:example.com',
          'invite_accepted_at': 1234,
        });
        expect(await database.getPendingRoomKeyBundles(), {
          roomId: {'inviter': '@alice:example.com', 'invite_accepted_at': 1234},
        });
        expect(await database.getPendingRoomKeyBundle(roomId), {
          'inviter': '@alice:example.com',
          'invite_accepted_at': 1234,
        });
        await database.removePendingRoomKeyBundle(roomId);
        expect(await database.getPendingRoomKeyBundles(), isEmpty);
        expect(await database.getPendingRoomKeyBundle(roomId), null);
      });
      test('getAllInboundGroupSessions', () async {
        final result = await database.getAllInboundGroupSessions();
        expect(result.isEmpty, true);
      });
      test('getInboundGroupSession', () async {
        await database.getInboundGroupSession(
          RoomId('!testroom:example.com'),
          'sessionId',
        );
      });
      test('getInboundGroupSessionsToUpload', () async {
        await database.getInboundGroupSessionsToUpload();
      });
      test('storeInboundGroupSession', () async {
        await database.storeInboundGroupSession(
          RoomId('!testroom:example.com'),
          'sessionId',
          'pickle',
          '{"foo":"bar"}',
          '{}',
          '{}',
          'senderKey',
          '{}',
        );
        final session = await database.getInboundGroupSession(
          RoomId('!testroom:example.com'),
          'sessionId',
        );
        expect(jsonDecode(session!.content)['foo'], 'bar');
      });
      test('markInboundGroupSessionAsUploaded', () async {
        await database.markInboundGroupSessionAsUploaded(
          RoomId('!testroom:example.com'),
          'sessionId',
        );
      });
      test('markInboundGroupSessionsAsNeedingUpload', () async {
        await database.markInboundGroupSessionsAsNeedingUpload();
      });
      test('updateInboundGroupSessionAllowedAtIndex', () async {
        await database.updateInboundGroupSessionAllowedAtIndex(
          '{}',
          RoomId('!testroom:example.com'),
          'sessionId',
        );
      });
      test('updateInboundGroupSessionIndexes', () async {
        await database.updateInboundGroupSessionIndexes(
          '{}',
          RoomId('!testroom:example.com'),
          'sessionId',
        );
      });
      test('getInboundGroupSessionsByRoom', () async {
        Future<void> store(RoomId roomId, String sessionId) =>
            database.storeInboundGroupSession(
              roomId,
              sessionId,
              'pickle',
              '{}',
              '{}',
              '{}',
              'senderKey',
              '{}',
            );
        await store(RoomId('!a:example.com'), 'sessionA1');
        await store(RoomId('!a:example.com'), 'sessionA2');
        await store(RoomId('!a:example.comm'), 'sessionAA');
        await store(RoomId('!b:example.com'), 'sessionB');
        Future<Set<String>> sessionIds(RoomId roomId) async =>
            (await database.getInboundGroupSessionsByRoom(
              roomId,
            )).map((session) => session.sessionId).toSet();
        expect(await sessionIds(RoomId('!a:example.com')), {
          'sessionA1',
          'sessionA2',
        });
        expect(await sessionIds(RoomId('!b:example.com')), {'sessionB'});
        expect(await sessionIds(RoomId('!c:example.com')), isEmpty);

        // Sees what a running transaction stores.
        final running = database.transaction(
          () => store(RoomId('!a:example.com'), 'sessionA3'),
        );
        expect(await sessionIds(RoomId('!a:example.com')), {
          'sessionA1',
          'sessionA2',
          'sessionA3',
        });
        await running;
      });
      test('getSSSSCache', () async {
        final cache = await database.getSSSSCache('type');
        expect(cache, null);
      });
      test('storeSSSSCache', () async {
        await database.storeSSSSCache('type', 'keyId', 'ciphertext', '{}');
        final cache = (await database.getSSSSCache('type'))!;
        expect(cache.type, 'type');
        expect(cache.keyId, 'keyId');
        expect(cache.ciphertext, 'ciphertext');
        expect(cache.content, '{}');
      });
      test('getOlmSessions', () async {
        final olm = await database.getOlmSessions(
          'identityKey',
          UserId('userId'),
        );
        expect(olm.isEmpty, true);
      });
      test('getAllOlmSessions', () async {
        var sessions = await database.getAllOlmSessions();
        expect(sessions.isEmpty, true);
        await database.storeOlmSession('identityKey', 'sessionId', 'pickle', 0);
        await database.storeOlmSession(
          'identityKey',
          'sessionId2',
          'pickle',
          0,
        );
        sessions = await database.getAllOlmSessions();
        expect(sessions, {
          'identityKey': {
            'sessionId': {
              'identity_key': 'identityKey',
              'pickle': 'pickle',
              'session_id': 'sessionId',
              'last_received': 0,
            },
            'sessionId2': {
              'identity_key': 'identityKey',
              'pickle': 'pickle',
              'session_id': 'sessionId2',
              'last_received': 0,
            },
          },
        });
      });
      test('getOlmSessionsForDevices', () async {
        final olm = await database.getOlmSessionsForDevices([
          'identityKeys',
        ], UserId('userId'));
        expect(olm.isEmpty, true);
      });
      test('storeOlmSession', () async {
        await database.storeOlmSession('identityKey', 'sessionId', 'pickle', 0);
        final olm = await database.getOlmSessions(
          'identityKey',
          UserId('userId'),
        );
        expect(olm.isNotEmpty, true);
      });
      test('getOutboundGroupSession', () async {
        final session = await database.getOutboundGroupSession(
          RoomId('!testroom:example.com'),
          UserId('@alice:example.com'),
        );
        expect(session, null);
      });
      test('storeOutboundGroupSession', () async {
        await database.storeOutboundGroupSession(
          RoomId('!testroom:example.com'),
          'pickle',
          '{}',
          0,
        );
        final session = await database.getOutboundGroupSession(
          RoomId('!testroom:example.com'),
          UserId('@alice:example.com'),
        );
        expect(session?.devices.isEmpty, true);
      });
      test('getLastSentMessageUserDeviceKey', () async {
        final list = await database.getLastSentMessageUserDeviceKey(
          UserId('userId'),
          DeviceId('deviceId'),
        );
        expect(list.isEmpty, true);
      });
      test('getUnimportantRoomEventStatesForRoom', () async {
        final events = await database.getUnimportantRoomEventStatesForRoom(
          ['events'],
          Room(
            id: RoomId('!mep'),
            client: Client(
              'testclient',
              database: await getMatrixSdkDatabase(),
            ),
          ),
        );
        expect(events.isEmpty, true);
      });
      test('getUserDeviceKeys', () async {
        await database.getUserDeviceKeys(
          Client('testclient', database: await getMatrixSdkDatabase()),
        );
      });
      test('storeUserDeviceKeysInfo', () async {
        var cache = await database.getCustomCacheObject('test');
        expect(cache, null);
        await database.cacheCustomObject('test', {'foo': 'bar', 'num': 42});
        cache = await database.getCustomCacheObject('test');
        expect(cache!.content, {'foo': 'bar', 'num': 42});

        await database.clearCache();
        cache = await database.getCustomCacheObject('test');
        expect(cache, null);
      });
      test('getStorePresences', () async {
        const userId = UserId('@alice:example.com');
        final presence = CachedPresence(
          PresenceType.online,
          100,
          'test message',
          true,
          UserId('@alice:example.com'),
        );
        await database.storePresence(userId, presence);
        final storedPresence = await database.getPresence(userId);
        expect(presence.toJson(), storedPresence?.toJson());
      });
      test('storeDeviceKeysLists', () async {
        final tmpClient = Client('test', database: database);
        await database.storeDeviceKeysList(
          DeviceKeysList(UserId('@alice:example.com'), tmpClient),
        );
        final keys = await database.getDeviceKeysList(
          UserId('@alice:example.com'),
          tmpClient,
        );
        expect(keys?.userId, '@alice:example.com');
        expect(keys?.outdated, true);
        expect(keys?.crossSigningKeys, {});
        expect(keys?.deviceKeys, {});
      });
      test('storeUserProfile', () async {
        final profile1 = await database.getUserProfile(
          UserId('@alice:example.com'),
        );
        expect(profile1, null);

        await database.storeUserProfile(
          UserId('@alice:example.com'),
          CachedProfileInformation.fromProfile(
            ProfileInformation(
              avatarUrl: Uri.parse('mxc://test'),
              displayname: 'Alice M',
            ),
            outdated: false,
            updated: DateTime.now(),
          ),
        );
        final profile2 = await database.getUserProfile(
          UserId('@alice:example.com'),
        );
        expect(profile2?.displayname, 'Alice M');
        expect(profile2?.outdated, false);
        await database.markUserProfileAsOutdated(UserId('@alice:example.com'));

        final profile3 = await database.getUserProfile(
          UserId('@alice:example.com'),
        );
        expect(profile3?.displayname, 'Alice M');
        expect(profile3?.outdated, true);
      });

      // Clearing up from here
      test('clearSSSSCache', () async {
        await database.clearSSSSCache();
      });
      test('clearCache', () async {
        await database.clearCache();
      });
      test('clear', () async {
        await database.clear();
      });
      test('Close', () async {
        await database.close();
      });
      test('Delete', () async {
        final database = await getMatrixSdkDatabase();
        await database.storeAccountData('m.test.data', {'foo': 'bar'});
        await database.delete();

        // Check if previously stored data is gone:
        final reopenedDatabase = await getMatrixSdkDatabase();
        final dump = await reopenedDatabase.getAccountData();
        expect(dump.isEmpty, true);
      });
    });

    group('Apply pragma key', () {
      test('Apply pragma key', () async {
        const path = ':memory:';
        final factory = createDatabaseFactoryFfi();
        final database = await factory.openDatabase(path);
        final helper = SQfLiteEncryptionHelper(
          factory: factory,
          cipher: '1234',
          path: path,
        );
        await helper.applyPragmaKey(
          database,
          ensureIncrementalAutoVacuum: true,
        );
      });
    });
    group('Database migrations', () {
      test('Migrate from version 11', () async {
        final sqliteDb = await databaseFactoryFfi.openDatabase(
          ':memory:',
          options: OpenDatabaseOptions(singleInstance: false),
        );
        for (final name in {
          'box_client',
          'box_user_device_keys',
          'box_cross_signing_keys',
          'box_user_device_keys_outdated',
        }) {
          sqliteDb.execute(
            'CREATE TABLE IF NOT EXISTS $name (k TEXT PRIMARY KEY NOT NULL, v TEXT)',
          );
        }

        await sqliteDb.insert('box_client', {
          'k': 'version',
          'v': '11',
        }, conflictAlgorithm: .replace);

        const userId = UserId('@alice:example.com');
        const deviceId = 'deviceId';
        const publicKey = 'publicKey';

        final deviceKeysContent = jsonEncode({
          'user_id': userId,
          'device_id': deviceId,
          'algorithms': [
            AlgorithmTypes.olmV1Curve25519AesSha2,
            AlgorithmTypes.megolmV1AesSha2,
          ],
          'keys': {
            'curve25519:$deviceId':
                '3C5BFWi2Y8MaVvjM8M22DBmh24PmgR0nPvJOIArzgyI',
            'ed25519:$deviceId': 'lEuiRJBit0IG6nUf5pUzWTUEsRVVe/HJkoKuEww9ULI',
          },
          'signatures': {
            userId: {
              'ed25519:$deviceId':
                  'dSO80A01XiigH3uBiDVx/EjzaoycHcjq9lfQX0uWsqxl2giMIiSPR8a4d291W1ihKJL/a+myXS367WT6NAIcBA',
            },
          },
        });
        await sqliteDb.insert('box_user_device_keys', {
          'k': TupleKey(userId, deviceId).toString(),
          'v': jsonEncode({
            'user_id': userId,
            'device_id': deviceId,
            'content': deviceKeysContent,
            'verified': false,
            'blocked': false,
            'last_active': 0,
          }),
        });

        final crossSigningKeyContent = jsonEncode({
          'user_id': userId,
          'usage': ['master'],
          'keys': {'ed25519:$publicKey': publicKey},
          'signatures': <String, Object?>{},
        });
        await sqliteDb.insert('box_cross_signing_keys', {
          'k': TupleKey(userId, publicKey).toString(),
          'v': jsonEncode({
            'user_id': userId,
            'public_key': publicKey,
            'content': crossSigningKeyContent,
            'verified': false,
            'blocked': false,
          }),
        });

        await sqliteDb.insert('box_user_device_keys_outdated', {
          'k': userId,
          'v': 'true',
        });

        final database = await MatrixSdkDatabase.init(
          'unit_test.${DateTime.now().millisecondsSinceEpoch}',
          database: sqliteDb,
          sqfliteFactory: databaseFactoryFfi,
        );

        final deviceKeys = await database.getDeviceKeysList(
          userId,
          Client('testclient', database: database),
          skipSignatureCheck: true,
        );

        expect(deviceKeys?.userId, userId);
        expect(deviceKeys?.outdated, true);
        expect(
          deviceKeys?.deviceKeys['deviceId']!.toJson(),
          jsonDecode(deviceKeysContent),
        );

        expect(deviceKeys?.crossSigningKeys.keys, {publicKey});
        final crossSigningKey = deviceKeys?.crossSigningKeys[publicKey];
        expect(crossSigningKey?.usage, ['master']);
        expect(crossSigningKey?.ed25519Key, publicKey);

        // Check if version is now the current one:
        final version = await database.database!.query(
          'box_client',
          columns: ['v'],
          where: 'k = ?',
          whereArgs: ['version'],
        );
        expect(version.first['v'], MatrixSdkDatabase.version.toString());

        await database.close();
      });
      test('Migrate from version 12', () async {
        final sqliteDb = await databaseFactoryFfi.openDatabase(
          ':memory:',
          options: OpenDatabaseOptions(singleInstance: false),
        );
        for (final name in {
          'box_client',
          'box_rooms',
          'box_preload_room_states',
          'box_non_preload_room_states',
          'box_inbound_group_session',
        }) {
          sqliteDb.execute(
            'CREATE TABLE IF NOT EXISTS $name (k TEXT PRIMARY KEY NOT NULL, v TEXT)',
          );
        }
        await sqliteDb.insert('box_client', {'k': 'version', 'v': '12'});
        await sqliteDb.insert('box_rooms', {
          'k': '!room:example.com',
          'v': jsonEncode({'id': '!room:example.com', 'membership': 'join'}),
        });
        final historyVisibilityKey = TupleKey(
          '!room:example.com',
          EventTypes.HistoryVisibility,
          '',
        ).toString();
        await sqliteDb.insert('box_non_preload_room_states', {
          'k': historyVisibilityKey,
          'v': jsonEncode({'type': EventTypes.HistoryVisibility}),
        });
        // More sessions than fit into one chunk of the migration.
        for (var i = 0; i < 1200; i++) {
          await sqliteDb.insert('box_inbound_group_session', {
            'k': 'session$i',
            'v': jsonEncode(
              StoredInboundGroupSession(
                roomId: RoomId('!room${i % 3}:example.com'),
                sessionId: 'session$i',
                pickle: 'pickle',
                content: '{}',
                indexes: '{}',
                allowedAtIndex: '{}',
                senderKey: 'senderKey',
                senderClaimedKeys: '{}',
              ).toJson(),
            ),
          });
        }

        final database = await MatrixSdkDatabase.init(
          'unit_test.${DateTime.now().millisecondsSinceEpoch}',
          database: sqliteDb,
          sqfliteFactory: databaseFactoryFfi,
        );

        // The cache is kept.
        expect(await sqliteDb.query('box_rooms'), hasLength(1));
        // Existing sessions are indexed by room.
        expect(
          await database.getInboundGroupSessionsByRoom(
            RoomId('!room1:example.com'),
          ),
          hasLength(400),
        );
        // The history visibility is an important state now.
        expect(await sqliteDb.query('box_non_preload_room_states'), isEmpty);
        expect(
          (await sqliteDb.query('box_preload_room_states')).single['k'],
          historyVisibilityKey,
        );
        final version = await sqliteDb.query(
          'box_client',
          columns: ['v'],
          where: 'k = ?',
          whereArgs: ['version'],
        );
        expect(version.first['v'], MatrixSdkDatabase.version.toString());

        await database.close();
      });
      test('Downgrade from a newer version clears the cache', () async {
        final sqliteDb = await databaseFactoryFfi.openDatabase(
          ':memory:',
          options: OpenDatabaseOptions(singleInstance: false),
        );
        for (final name in {'box_client', 'box_rooms'}) {
          await sqliteDb.execute(
            'CREATE TABLE IF NOT EXISTS $name (k TEXT PRIMARY KEY NOT NULL, v TEXT)',
          );
        }
        await sqliteDb.insert('box_client', {
          'k': 'version',
          'v': '${MatrixSdkDatabase.version + 1}',
        });
        await sqliteDb.insert('box_rooms', {
          'k': '!room:example.com',
          'v': jsonEncode({'id': '!room:example.com', 'membership': 'join'}),
        });
        final database = await MatrixSdkDatabase.init(
          'unit_test.${DateTime.now().millisecondsSinceEpoch}',
          database: sqliteDb,
          sqfliteFactory: databaseFactoryFfi,
        );
        expect(await sqliteDb.query('box_rooms'), isEmpty);
        await database.close();
      });
      test('exportDump and importDump keep room key bundle data', () async {
        const roomId = RoomId('!room:example.com');
        const senderId = UserId('@alice:example.com');
        final database = await getMatrixSdkDatabase();
        await database.storeInboundGroupSession(
          roomId,
          'session',
          'pickle',
          '{}',
          '{}',
          '{}',
          'senderKey',
          '{}',
        );
        await database.storeRoomKeyBundle(roomId, senderId, {'file': {}});
        await database.storePendingRoomKeyBundle(roomId, {'inviter': senderId});
        final dump = await database.exportDump();

        final imported = await getMatrixSdkDatabase();
        expect(await imported.importDump(dump), true);
        expect(
          await imported.getInboundGroupSessionsByRoom(roomId),
          hasLength(1),
        );
        expect(await imported.getRoomKeyBundle(roomId, senderId), {'file': {}});
        expect(await imported.getPendingRoomKeyBundle(roomId), {
          'inviter': senderId,
        });

        // A dump of version 12 has none of these boxes yet.
        final oldDump = Map<String, dynamic>.from(jsonDecode(dump))
          ..remove('box_room_key_bundles')
          ..remove('box_pending_room_key_bundles');
        oldDump['box_client']['version'] = '12';
        final historyVisibilityKey = TupleKey(
          roomId,
          EventTypes.HistoryVisibility,
          '',
        ).toString();
        oldDump['box_non_preload_room_states'] = {
          historyVisibilityKey: {'type': EventTypes.HistoryVisibility},
        };
        final importedOld = await getMatrixSdkDatabase();
        expect(await importedOld.importDump(jsonEncode(oldDump)), true);
        expect(
          await importedOld.getInboundGroupSessionsByRoom(roomId),
          hasLength(1),
        );
        expect(
          await importedOld.database!.query('box_preload_room_states'),
          hasLength(1),
        );
        expect(
          (await importedOld.database!.query(
            'box_client',
            where: 'k = ?',
            whereArgs: ['version'],
          )).single['v'],
          MatrixSdkDatabase.version.toString(),
        );
      });
    });
  }
}
