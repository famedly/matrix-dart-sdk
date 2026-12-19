// SPDX-FileCopyrightText: 2019, 2020 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:canonical_json/canonical_json.dart';
import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/src/utils/client_init_exception.dart';
import 'package:matrix/src/utils/request_and_cache.dart';
import 'package:path/path.dart' show join;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show Database, OpenDatabaseOptions, databaseFactoryFfi;
import 'package:test/test.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import 'fake_client.dart';
import 'fake_database.dart';

void main() {
  // key @test:fakeServer.notExisting
  const pickledOlmAccount =
      'huxcPifHlyiQsX7cZeMMITbka3hLeUT3ss6DLL6dV7knaD4wgAYK6gcWknkixnX8C5KMIyxzytxiNqAOhDFRE5NsET8hr2dQ8OvXX7M95eQ7/3dPi7FkPUIbvneTSGgJYNDxJdHsDJ8OBHZ3BoqUJFDbTzFfVJjEzN4G9XQwPDafZ2p5WyerOK8Twj/rvk5N+ERmkt1XgVLQl66we/BO1ugTeM3YpDHm5lTzFUitJGTIuuONsKG9mmzdAmVUJ9YIrSxwmOBdegbGA+LAl5acg5VOol3KxRgZUMJQRQ58zpBAs72oauHizv1QVoQ7uIUiCUeb9lym+TEjmApvhru/1CPHU90K5jHNZ57wb/4V9VsqBWuoNibzDWG35YTFLcx0o+1lrCIjm1QjuC0777G+L1HNw5wnppV3z/k0YujjuPS3wvOA30TjHg';
  const identityKey = '7rvl3jORJkBiK4XX1e5TnGnqz068XfYJ0W++Ml63rgk';
  const fingerprintKey = 'gjL//fyaFHADt9KBADGag8g7F8Up78B/K1zXeiEPLJo';

  group('client path', () {
    late Client clientOnPath;

    final dbPath = join(Directory.current.path, 'client_path_test.sqlite');

    setUp(() async {
      expect(
        await File(dbPath).exists(),
        false,
        reason: '$dbPath should not exist',
      );
      clientOnPath = await getClient(databasePath: dbPath);
      await clientOnPath.abortSync();
      expect(await File(dbPath).exists(), true, reason: '$dbPath should exist');
    });
    test('logout', () async {
      expect(await File(dbPath).exists(), true);
      await clientOnPath.logout();
      await clientOnPath.database.delete();
      expect(await File(dbPath).exists(), false);
    });
  });

  group('Export and Import', () {
    test('exportDump and importDump', () async {
      final client = await getClient();
      final userId = client.userID;
      final export = await client.exportDump();
      expect(export != null, true);
      expect(client.userID, null);
      final importClient = Client('Import', database: await getDatabase());
      await importClient.importDump(export!);
      expect(importClient.userID, userId);
    });
  });

  /// All Tests related to the Login
  group('client mem', tags: 'olm', () {
    late Client matrix;

    /// Check if all Elements get created
    setUp(() async {
      matrix = await getClient();
    });

    test('barebones client login', () async {
      final client = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );
      expect(client.isLogged(), false);
      final initStates = <InitState>{};
      await client.init(onInitStateChanged: initStates.add);
      expect(client.isLogged(), false);
      expect(initStates, {InitState.initializing, InitState.finished});
      initStates.clear();
      await client.login(
        LoginType.mLoginPassword,
        token: 'abcd',
        identifier: AuthenticationUserIdentifier(
          user: '@test:fakeServer.notExisting',
        ),
        deviceId: 'GHTYAJCE',
        onInitStateChanged: initStates.add,
      );
      expect(initStates, {
        InitState.initializing,
        InitState.settingUpEncryption,
        InitState.loadingData,
        InitState.waitingForFirstSync,
        InitState.finished,
      });

      expect(client.isLogged(), true);

      await client.logout();

      expect(client.isLogged(), false);

      await client.login(
        LoginType.mLoginPassword,
        token: 'abcd',
        identifier: AuthenticationUserIdentifier(
          user: '@test:fakeServer.notExisting',
        ),
        deviceId: 'GHTYAJCE',
        onInitStateChanged: initStates.add,
      );
      expect(client.isLogged(), true);

      await client.logout();

      expect(client.isLogged(), false);
    });

    test('Login', () async {
      matrix = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );
      final eventUpdateListFuture = matrix.onTimelineEvent.stream.toList();
      final toDeviceUpdateListFuture = matrix.onToDeviceEvent.stream.toList();
      var presenceCounter = 0;
      var accountDataCounter = 0;
      matrix.onPresenceChanged.stream.listen((CachedPresence data) {
        presenceCounter++;
      });
      // ignore: deprecated_member_use_from_same_package
      matrix.onAccountData.stream.listen((BasicEvent data) {
        accountDataCounter++;
      });

      expect(matrix.homeserver, null);

      try {
        await matrix.checkHomeserver(
          Uri.parse('https://fakeserver.wrongaddress'),
        );
      } catch (exception) {
        expect(exception.toString().isNotEmpty, true);
      }
      await matrix.checkHomeserver(
        Uri.parse('https://fakeserver.notexisting'),
        checkWellKnown: false,
      );
      expect(matrix.homeserver.toString(), 'https://fakeserver.notexisting');

      final available = await matrix.checkUsernameAvailability('testuser');
      expect(available, true);

      final loginStateFuture = matrix.onLoginStateChanged.stream.first;
      final syncFuture = matrix.onSync.stream.first;

      await matrix.init(
        newToken: 'abcd',
        newUserID: UserId('@test:fakeServer.notExisting'),
        newHomeserver: matrix.homeserver,
        newDeviceName: 'Text Matrix Client',
        newDeviceID: DeviceId('GHTYAJCE'),
        newOlmAccount: pickledOlmAccount,
      );

      final loginState = await loginStateFuture;
      final sync = await syncFuture;

      // to ensure our state doesn't get overwritten once we manually inject SyncUpdates
      await matrix.abortSync();

      expect(loginState, LoginState.loggedIn);
      expect(matrix.onSync.value != null, true);
      expect(matrix.encryptionEnabled, true);
      expect(matrix.identityKey, identityKey);
      expect(matrix.fingerprintKey, fingerprintKey);

      expect(sync.nextBatch == matrix.prevBatch, true);

      expect(matrix.accountData.length, 10);
      expect(
        matrix.getDirectChatFromUserId(UserId('@bob:example.com')),
        '!726s6s6q:example.com',
      );
      expect(matrix.rooms[1].directChatMatrixID, '@bob:example.com');
      expect(matrix.directChats, matrix.accountData['m.direct']?.content);
      // ignore: deprecated_member_use_from_same_package
      expect(matrix.presences.length, 1);
      expect(matrix.rooms[1].ephemerals.length, 2);
      expect(matrix.rooms[1].typingUsers.length, 1);
      expect(matrix.rooms[1].typingUsers[0].id, '@alice:example.com');
      expect(matrix.rooms[1].roomAccountData.length, 2);
      expect(matrix.rooms[1].encrypted, true);
      expect(
        matrix.rooms[1].encryptionAlgorithm,
        Client.supportedGroupEncryptionAlgorithms.first,
      );
      expect(
        matrix
            .rooms[1]
            .receiptState
            .global
            .otherUsers['@alice:example.com']
            ?.ts,
        1436451550453,
      );
      expect(
        matrix
            .rooms[1]
            .receiptState
            .global
            .otherUsers['@alice:example.com']
            ?.eventId,
        '\$7365636s6r6432:example.com',
      );

      final inviteRoom = matrix.rooms.singleWhere(
        (room) => room.membership == Membership.invite,
      );
      expect(inviteRoom.name, 'My Room Name');
      expect(inviteRoom.states[EventTypes.RoomMember]?.length, 1);
      expect(matrix.rooms.length, 3);
      expect(
        matrix.rooms[1].canonicalAlias,
        "#famedlyContactDiscovery:${matrix.userID!.split(":")[1]}",
      );
      expect(
        // ignore: deprecated_member_use_from_same_package
        matrix.presences['@alice:example.com']?.presence,
        PresenceType.online,
      );
      expect(presenceCounter, 1);
      expect(accountDataCounter, 10);

      expect(matrix.userDeviceKeys.keys.toSet(), {
        '@alice:example.com',
        '@othertest:fakeServer.notExisting',
        '@test:fakeServer.notExisting',
      });
      expect(matrix.userDeviceKeys['@alice:example.com']?.outdated, false);
      expect(matrix.userDeviceKeys['@alice:example.com']?.deviceKeys.length, 2);
      expect(
        matrix
            .userDeviceKeys['@alice:example.com']
            ?.deviceKeys['JLAFKJWSCS']
            ?.verified,
        false,
      );

      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'device_lists': {
            'changed': ['@alice:example.com'],
            'left': ['@bob:example.com'],
          },
        }),
      );
      await Future.delayed(Duration(milliseconds: 50));
      expect(matrix.userDeviceKeys.length, 3);
      expect(matrix.userDeviceKeys['@alice:example.com']?.outdated, true);

      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'rooms': {
            'join': {
              '!726s6s6q:example.com': {
                'state': {
                  'events': [
                    {
                      'sender': '@alice:example.com',
                      'type': 'm.room.canonical_alias',
                      'content': {'alias': ''},
                      'state_key': '',
                      'origin_server_ts': 1417731086799,
                      'event_id': '66697273743033:example.com',
                    },
                  ],
                },
              },
            },
          },
        }),
      );
      await Future.delayed(Duration(milliseconds: 50));

      expect(
        matrix.getRoomByAlias(
          RoomAlias("#famedlyContactDiscovery:${matrix.userID!.split(":")[1]}"),
        ),
        null,
      );

      await matrix.onTimelineEvent.close();

      final eventUpdateList = await eventUpdateListFuture;

      expect(eventUpdateList.length, 2);

      expect(eventUpdateList[0].type, 'm.room.message');
      expect(eventUpdateList[0].roomId, '!726s6s6q:example.com');

      expect(eventUpdateList[1].type, 'm.room.message');
      expect(eventUpdateList[1].roomId, '!726s6s6f:example.com');

      expect(
        matrix
            .getRoomById(RoomId('!726s6s6q:example.com'))
            ?.roomAccountData['org.example.custom.room.config']
            ?.type,
        'org.example.custom.room.config',
      );
      expect(
        matrix
            .getRoomById(RoomId('!726s6s6q:example.com'))
            ?.receiptState
            .global
            .otherUsers['@alice:example.com']!
            .eventId,
        '\$7365636s6r6432:example.com',
      );
      expect(
        matrix
            .getRoomById(RoomId('!726s6s6q:example.com'))
            ?.roomAccountData['m.tag']
            ?.type,
        'm.tag',
      );

      expect(
        matrix
            .getRoomById(RoomId('!726s6s6q:example.com'))
            ?.ephemerals['m.typing']
            ?.content,
        {
          'user_ids': ['@alice:example.com'],
        },
      );

      expect(
        matrix
            .getRoomById(RoomId('!726s6s6q:example.com'))
            ?.ephemerals['m.receipt']
            ?.content,
        {
          '\$7365636s6r6432:example.com': {
            'm.read': {
              '@alice:example.com': {'ts': 1436451550453},
            },
          },
        },
      );

      await matrix.onToDeviceEvent.close();

      final deviceeventUpdateList = await toDeviceUpdateListFuture;

      expect(deviceeventUpdateList.length, 2);

      expect(deviceeventUpdateList[0].type, 'm.new_device');

      expect(deviceeventUpdateList[1].type, 'm.room_key');
    });

    test('recentEmoji', () async {
      final emojis = matrix.recentEmojis;

      expect(emojis.length, 2);

      expect(emojis['👍️'], 1);
      expect(emojis['🖇️'], 0);

      await matrix.addRecentEmoji('🦙');
      // To check if the emoji is properly added, we need to wait for a sync roundtrip
    });

    test('accountData', () async {
      final content = {'bla': 'blub'};

      const key = 'abc def!/_-';
      await matrix.setAccountData(matrix.userID!, key, content);
      final dbContent = await matrix.database.getAccountData();

      expect(matrix.accountData[key]?.content, content);
      expect(dbContent[key]?.content, content);
    });

    test('roomAccountData', () async {
      final content = {'bla': 'blub'};

      const key = 'abc def!/_-';
      const roomId = RoomId('!726s6s6q:example.com');
      await matrix.setAccountDataPerRoom(matrix.userID!, roomId, key, content);
      final roomFromList = (await matrix.database.getRoomList(
        matrix,
      )).firstWhere((room) => room.id == roomId);
      final roomFromDb = await matrix.database.getSingleRoom(matrix, roomId);

      expect(
        matrix.getRoomById(roomId)?.roomAccountData[key]?.content,
        content,
      );
      expect(roomFromList.roomAccountData[key]?.content, content);
      expect(
        roomFromDb?.roomAccountData[key]?.content,
        content,
        skip: 'The single room function does not load account data',
      );
    });

    test('Logout', () async {
      final loginStateFuture = matrix.onLoginStateChanged.stream.first;
      await matrix.logout();

      expect(matrix.accessToken == null, true);
      expect(matrix.homeserver == null, true);
      expect(matrix.userID == null, true);
      expect(matrix.deviceID == null, true);
      expect(matrix.deviceName == null, true);
      expect(matrix.prevBatch == null, true);

      final loginState = await loginStateFuture;
      expect(loginState, LoginState.loggedOut);
    });

    test('Login again but break server when trying to logout', () async {
      matrix = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );

      expect(matrix.homeserver, null);

      try {
        await matrix.checkHomeserver(
          Uri.parse('https://fakeserver.wrongaddress'),
        );
      } catch (exception) {
        expect(exception.toString().isNotEmpty, true);
      }
      await matrix.checkHomeserver(
        Uri.parse('https://fakeserver.notexisting'),
        checkWellKnown: false,
      );
      expect(matrix.homeserver.toString(), 'https://fakeserver.notexisting');

      final available = await matrix.checkUsernameAvailability('testuser');
      expect(available, true);

      final loginStateFuture = matrix.onLoginStateChanged.stream.first;
      final syncFuture = matrix.onSync.stream.first;

      await matrix.init(
        newToken: 'abcd',
        newUserID: UserId('@test:fakeServer.notExisting'),
        newHomeserver: matrix.homeserver,
        newDeviceName: 'Text Matrix Client',
        newDeviceID: DeviceId('GHTYAJCE'),
        newOlmAccount: pickledOlmAccount,
      );

      await Future.delayed(Duration(milliseconds: 50));

      final loginState = await loginStateFuture;
      final sync = await syncFuture;

      expect(loginState, LoginState.loggedIn);
      expect(matrix.onSync.value != null, true);
      expect(matrix.encryptionEnabled, true);

      expect(matrix.identityKey, identityKey);
      expect(matrix.fingerprintKey, fingerprintKey);

      expect(sync.nextBatch == matrix.prevBatch, true);
    });

    test('Logout but this time server is dead', () async {
      final oldapi = FakeMatrixApi.currentApi?.api;
      expect(
        (FakeMatrixApi.currentApi?.api['PUT']?.keys.where(
          (element) => element.startsWith('/client/v3/room_keys/keys?version'),
        ))?.length,
        1,
      );
      // not a huge fan, open to ideas
      FakeMatrixApi.currentApi?.api = {};
      // random sanity test to test if the test to test the breaking server hack works.
      expect(
        (FakeMatrixApi.currentApi?.api['PUT']?.keys.where(
          (element) => element.startsWith('/client/v3/room_keys/keys?version'),
        ))?.length,
        null,
      );
      try {
        await matrix.logout();
      } catch (e) {
        Logs().w(
          'Ignore red warnings for this test, test is to check if database is cleared even if server breaks ',
        );
      }

      expect(matrix.accessToken == null, true);
      expect(matrix.homeserver == null, true);
      expect(matrix.userID == null, true);
      expect(matrix.deviceID == null, true);
      expect(matrix.deviceName == null, true);
      expect(matrix.prevBatch == null, true);

      FakeMatrixApi.currentApi?.api = oldapi!;
    });

    test('init() with access token', () async {
      final client = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );
      await client.init(
        newToken: 'abcd1234',
        newHomeserver: Uri.parse('https://fakeserver.notexisting'),
      );
      expect(client.isLogged(), true);
      expect(client.userID, 'alice@example.com');
      expect(client.deviceID, 'ABCDEFGH');
      await client.dispose();
    });

    test('init() with waitUntilLoadCompletedLoaded does not hang', () async {
      final client = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );
      await client
          .init(
            newToken: 'abcd',
            newUserID: UserId('@test:fakeServer.notExisting'),
            newHomeserver: Uri.parse('https://fakeserver.notexisting'),
            newDeviceName: 'Test Client',
            newDeviceID: DeviceId('TESTDEVICE'),
            waitUntilLoadCompletedLoaded: true,
            waitForFirstSync: false,
          )
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () =>
                throw StateError('init() timed out - likely stuck'),
          );
      expect(client.isLogged(), true);
      await client.dispose();
    });

    test('Login', () async {
      matrix = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );

      final (_, _, _, authMetadata) = await matrix.checkHomeserver(
        Uri.parse('https://fakeserver.notexisting'),
        checkWellKnown: false,
        fetchAuthMetadata: true,
      );
      expect(
        authMetadata?.issuer.toString(),
        'https://fakeserver.notexisting/',
      );

      final loginResp = await matrix.login(
        LoginType.mLoginPassword,
        identifier: AuthenticationUserIdentifier(user: 'test'),
        password: '1234',
      );

      expect(loginResp.userId.isNotEmpty, true);
    });

    test('setAvatar', () async {
      final testFile = MatrixFile(bytes: Uint8List(0), name: 'file.jpeg');
      await matrix.setAvatar(testFile);
    });

    test('setMuteAllPushNotifications', () async {
      await matrix.setMuteAllPushNotifications(false);
    });

    test('createSpace', () async {
      await matrix.createSpace(
        name: 'space',
        topic: 'My test space',
        spaceAliasName: '#myspace:example.invalid',
        invite: ['@alice:example.invalid'],
        roomVersion: '3',
      );
    });

    test('sync state event in-memory handling', () async {
      const roomId = RoomId('!726s6s6q:example.com');
      final room = matrix.getRoomById(roomId)!;
      // put an important state event in-memory
      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'rooms': {
            'join': {
              roomId: {
                'state': {
                  'events': [
                    <String, dynamic>{
                      'sender': '@alice:example.com',
                      'type': 'm.room.name',
                      'content': <String, dynamic>{'name': 'foxies'},
                      'state_key': '',
                      'origin_server_ts': 1417731086799,
                      'event_id': '66697273743033:example.com',
                    },
                  ],
                },
              },
            },
          },
        }),
      );
      expect(room.getState('m.room.name')?.content['name'], 'foxies');

      // drop an unimportant state event from in-memory handling
      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'rooms': {
            'join': {
              roomId: {
                'state': {
                  'events': [
                    <String, dynamic>{
                      'sender': '@alice:example.com',
                      'type': 'com.famedly.custom',
                      'content': <String, dynamic>{'name': 'foxies'},
                      'state_key': '',
                      'origin_server_ts': 1417731086799,
                      'event_id': '66697273743033:example.com',
                    },
                  ],
                },
              },
            },
          },
        }),
      );
      expect(room.getState('com.famedly.custom'), null);

      // persist normal room messages
      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'rooms': {
            'join': {
              roomId: {
                'timeline': {
                  'events': [
                    <String, dynamic>{
                      'sender': '@alice:example.com',
                      'type': 'm.room.message',
                      'content': <String, dynamic>{
                        'msgtype': 'm.text',
                        'body': 'meow',
                      },
                      'origin_server_ts': 1417731086799,
                      'event_id': '\$last:example.com',
                    },
                  ],
                },
              },
            },
          },
        }),
      );
      expect(room.lastEvent!.content['body'], 'meow');

      // ignore edits
      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'rooms': {
            'join': {
              roomId: {
                'timeline': {
                  'events': [
                    <String, dynamic>{
                      'sender': '@alice:example.com',
                      'type': 'm.room.message',
                      'content': <String, dynamic>{
                        'msgtype': 'm.text',
                        'body': '* floooof',
                        'm.new_content': <String, dynamic>{
                          'msgtype': 'm.text',
                          'body': 'floooof',
                        },
                        'm.relates_to': <String, dynamic>{
                          'rel_type': 'm.replace',
                          'event_id': '\$other:example.com',
                        },
                      },
                      'origin_server_ts': 1417731086799,
                      'event_id': '\$edit:example.com',
                    },
                  ],
                },
              },
            },
          },
        }),
      );
      expect(room.lastEvent!.content['body'], 'meow');

      // accept edits to the last event
      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'rooms': {
            'join': {
              roomId: {
                'timeline': {
                  'events': [
                    <String, dynamic>{
                      'sender': '@alice:example.com',
                      'type': 'm.room.message',
                      'content': <String, dynamic>{
                        'msgtype': 'm.text',
                        'body': '* floooof',
                        'm.new_content': <String, dynamic>{
                          'msgtype': 'm.text',
                          'body': 'floooof',
                        },
                        'm.relates_to': <String, dynamic>{
                          'rel_type': 'm.replace',
                          'event_id': '\$last:example.com',
                        },
                      },
                      'origin_server_ts': 1417731086799,
                      'event_id': '\$edit:example.com',
                    },
                  ],
                },
              },
            },
          },
        }),
      );
      expect(room.lastEvent!.content['body'], '* floooof');

      // Older state event should not overwrite current state events
      room.partial = false;
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                state: [
                  MatrixEvent(
                    type: EventTypes.RoomMember,
                    content: {'displayname': 'Alice Catgirl'},
                    senderId: UserId('@alice:example.com'),
                    eventId: EventId('oldEventId'),
                    stateKey: '@alice:example.com',
                    originServerTs: DateTime.now().subtract(
                      const Duration(days: 365 * 30),
                    ),
                  ),
                ],
              ),
            },
          ),
        ),
        direction: Direction.b,
      );
      room.partial = true;
      expect(room.getParticipants().first.id, '@alice:example.com');
      expect(room.getParticipants().first.displayName, 'Alice Margatroid');

      // accepts a consecutive edit
      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fakesync',
          'rooms': {
            'join': {
              roomId: {
                'timeline': {
                  'events': [
                    <String, dynamic>{
                      'sender': '@alice:example.com',
                      'type': 'm.room.message',
                      'content': <String, dynamic>{
                        'msgtype': 'm.text',
                        'body': '* foxies',
                        'm.new_content': <String, dynamic>{
                          'msgtype': 'm.text',
                          'body': 'foxies',
                        },
                        'm.relates_to': <String, dynamic>{
                          'rel_type': 'm.replace',
                          'event_id': '\$last:example.com',
                        },
                      },
                      'origin_server_ts': 1417731086799,
                      'event_id': '\$edit2:example.com',
                    },
                  ],
                },
              },
            },
          },
        }),
      );
      expect(room.lastEvent!.content['body'], '* foxies');
    });

    test('set prev_batch when invite then join', () async {
      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': '1',
          'rooms': {
            'invite': {
              'new_room_id': {
                'invite_state': {
                  'events': [
                    MatrixEvent(
                      eventId: EventId('0'),
                      type: EventTypes.RoomCreate,
                      content: {'body': '0'},
                      senderId: UserId('@alice:example.com'),
                      stateKey: '@alice:example.com',
                      originServerTs: DateTime.now(),
                    ).toJson(),
                  ],
                },
              },
            },
          },
        }),
      );
      expect(
        matrix.rooms.singleWhereOrNull(
          (element) => element.id == 'new_room_id',
        ),
        isNotNull,
      );

      final newRoom = matrix.getRoomById(RoomId('new_room_id'))!;

      expect(newRoom.prev_batch, null);

      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': '3',
          'rooms': {
            'join': {
              'new_room_id': {
                'timeline': {
                  'events': [
                    MatrixEvent(
                      eventId: EventId('2'),
                      type: EventTypes.RoomCreate,
                      content: {'body': '2'},
                      senderId: UserId('@alice:example.com'),
                      stateKey: '@alice:example.com',
                      originServerTs: DateTime.now(),
                    ).toJson(),
                  ],
                  'prev_batch': '1',
                },
              },
            },
          },
        }),
      );

      final timeline = await newRoom.getTimeline();
      expect(newRoom.prev_batch, '1');
      expect(timeline.events.length, 1);
      expect(timeline.events.first.eventId, '2');

      await matrix.handleSync(
        SyncUpdate.fromJson({
          'next_batch': '4',
          'rooms': {
            'join': {
              'new_room_id': {
                'timeline': {
                  'events': [
                    MatrixEvent(
                      eventId: EventId('3'),
                      type: EventTypes.Message,
                      content: {'body': '3'},
                      senderId: UserId('@alice2:example.com'),
                      stateKey: '@alice2:example.com',
                      originServerTs: DateTime.now(),
                    ).toJson(),
                  ],
                  'prev_batch': '2',
                },
              },
            },
          },
        }),
      );

      expect(newRoom.prev_batch, '1');
      expect(timeline.events.length, 2);
      expect(timeline.events.last.eventId, '2');
      expect(timeline.events.first.eventId, '3');

      await timeline.requestHistory();

      expect(newRoom.prev_batch, 'emptyHistoryResponse');
      expect(timeline.events.length, 3);
      expect(timeline.events.last.eventId, '0');
      expect(timeline.events.first.eventId, '3');

      await timeline.requestHistory();

      expect(newRoom.prev_batch, null);
      expect(timeline.events.length, 3);
      expect(timeline.events.last.eventId, '0');
      expect(timeline.events.first.eventId, '3');
    });

    test('getProfileFromUserId', () async {
      final cachedProfile = await matrix.getUserProfile('@getme:example.com');
      expect(cachedProfile.outdated, false);
      expect(cachedProfile.avatarUrl.toString(), 'mxc://test');
      expect(cachedProfile.displayname, 'You got me');

      final profile = await matrix.getProfileFromUserId(
        UserId('@getme:example.com'),
      );
      expect(profile.avatarUrl.toString(), 'mxc://test');
      expect(profile.displayName, 'You got me');

      final aliceProfile = await matrix.getUserProfile('@alice:example.com');
      expect(aliceProfile.outdated, false);
      expect(aliceProfile.avatarUrl.toString(), 'mxc://test');
      expect(aliceProfile.displayname, 'Alice M');
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(
            join: {
              matrix.rooms.first.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      eventId: EventId('abcd'),
                      type: EventTypes.RoomMember,
                      content: {'membership': 'join'},
                      senderId: UserId('@alice:example.com'),
                      stateKey: '@alice:example.com',
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      expect(matrix.onUserProfileUpdate.value, '@alice:example.com');
      final cachedProfileFromDb = await matrix.database.getUserProfile(
        UserId('@alice:example.com'),
      );
      expect(cachedProfileFromDb?.outdated, true);
    });
    test('joinAfterInviteMembership', () async {
      final client = await getClient();
      await client.abortSync();
      client.rooms.clear();
      await client.database.clearCache();

      await client.handleSync(
        SyncUpdate.fromJson(
          jsonDecode(
            '{"next_batch":"s198510_227245_8_1404_23586_11_51065_267416_0_2639","rooms":{"invite":{"!bWEUQDujMKwjxkCXYr:tim-alpha.staging.famedly.de":{"invite_state":{"events":[{"type":"m.room.create","content":{"type":"de.gematik.tim.roomtype.default.v1","room_version":"10","creator":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":""},{"type":"m.room.encryption","content":{"algorithm":"m.megolm.v1.aes-sha2"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":""},{"type":"m.room.join_rules","content":{"join_rule":"invite"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":""},{"type":"m.room.member","content":{"membership":"join","displayname":"Tóboggen, Veronika Freifrau"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de"},{"type":"m.room.member","content":{"is_direct":true,"membership":"invite","displayname":"Düsterbehn-Hardenbergshausen, Michael von"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de"}]}}}},"presence":{"events":[{"type":"m.presence","content":{"presence":"online","last_active_ago":5948,"currently_active":true},"sender":"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de"}]},"device_one_time_keys_count":{"signed_curve25519":66},"device_unused_fallback_key_types":["signed_curve25519"],"org.matrix.msc2732.device_unused_fallback_key_types":["signed_curve25519"]}',
          ),
        ),
      );
      await client.handleSync(
        SyncUpdate.fromJson(
          jsonDecode(
            '{"next_batch":"s198511_227245_8_1404_23588_11_51066_267416_0_2639","account_data":{"events":[{"type":"m.direct","content":{"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de":["!bWEUQDujMKwjxkCXYr:tim-alpha.staging.famedly.de"]}}]},"device_one_time_keys_count":{"signed_curve25519":65},"device_unused_fallback_key_types":["signed_curve25519"],"org.matrix.msc2732.device_unused_fallback_key_types":["signed_curve25519"]}',
          ),
        ),
      );
      await client.handleSync(
        SyncUpdate.fromJson(
          jsonDecode(
            '{"next_batch":"s198512_227245_8_1404_23588_11_51066_267416_0_2639","rooms":{"join":{"!bWEUQDujMKwjxkCXYr:tim-alpha.staging.famedly.de":{"summary":{"m.heroes":["@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de"],"m.joined_member_count":2,"m.invited_member_count":0},"state":{"events":[{"type":"m.room.create","content":{"type":"de.gematik.tim.roomtype.default.v1","room_version":"10","creator":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"","event_id":"\$qSgXGXjly6p5Kwbdb_PMBC_EF7nzHDbM23mvJFVeoiE","origin_server_ts":1709565579735,"unsigned":{"age":2255}}]},"timeline":{"events":[{"type":"m.room.member","content":{"membership":"join","displayname":"Tóboggen, Veronika Freifrau"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","event_id":"\$rQzxxTrSd9Y0koxIGlkalPAV_lwu94jLOA-8PSunY24","origin_server_ts":1709565579871,"unsigned":{"age":2119}},{"type":"m.room.power_levels","content":{"users":{"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de":100,"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de":100},"users_default":0,"events":{"m.room.name":50,"m.room.power_levels":100,"m.room.history_visibility":100,"m.room.canonical_alias":50,"m.room.avatar":50,"m.room.tombstone":100,"m.room.server_acl":100,"m.room.encryption":100},"events_default":0,"state_default":50,"ban":50,"kick":50,"redact":50,"invite":0,"historical":100},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"","event_id":"\$d6sgGs8PmkAbC3Iw3CkPT1QSub2zFTTvytegOxkPYPs","origin_server_ts":1709565579966,"unsigned":{"age":2024}},{"type":"m.room.join_rules","content":{"join_rule":"invite"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"","event_id":"\$EnA2Podch5181X4G1ZX34zaFGS_V4ZCZzLkBEfS_qyg","origin_server_ts":1709565579979,"unsigned":{"age":2011}},{"type":"m.room.history_visibility","content":{"history_visibility":"shared"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"","event_id":"\$6tNNo6ZkpZZrHrn8ZjXhMqI0CNv-VNNBw4R0h3_O-Tc","origin_server_ts":1709565579979,"unsigned":{"age":2011}},{"type":"m.room.guest_access","content":{"guest_access":"can_join"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"","event_id":"\$ViuL_LpN1sY9oYcGwycNjtp6FcGj__smUg8mzj3oa2o","origin_server_ts":1709565579980,"unsigned":{"age":2010}},{"type":"m.room.encryption","content":{"algorithm":"m.megolm.v1.aes-sha2"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"","event_id":"\$_e0az7OP7D78QU7DItiRAtlHlZmA07B5wenR93x5V1E","origin_server_ts":1709565579981,"unsigned":{"age":2009}},{"type":"m.room.member","content":{"is_direct":true,"membership":"invite","displayname":"Düsterbehn-Hardenbergshausen, Michael von"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","state_key":"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de","event_id":"\$4sZ3CF67SUh0n5WG0ZKS47Epj9B_d842RJjnrQmUKQo","origin_server_ts":1709565580185,"unsigned":{"age":1805}},{"type":"m.room.notsoencrypted","content":{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgAEpACEZw8Ymg99Yfl7VsXRIdczlQ3+YSJ6te3o6ka/XXP0h4ZsgR2bu1Q8puQ77fOpwX5dPnrrCi5SQg9Zv5/u+0QbFV4FKE/k03Vxao/tiswb6wST14x9kYkwViOrZe7fzg7VF9tCi8U88TqxGsPDDOVjO+WNxG8I9ldP1zvPsxYzVSyGPhaB5E+q6llwlXcQ56wvpf7Ke7gX4Ly2Dlxa8Bmy7aUSCBoWAt/xFRdzCOsE9qI8oxzuvk4RF0H/7bY+4DkGTsP1rIYgA7Q0JueIFb47Yu6pK26BCKo1yPAR8qvpe8vGBICm4slMbKaJN4RqBHtR0zc12E5DXud91o3mArqTksv1NEbI1F4XgDREl76WBw8a7MafDSuun09JuWpGxzPHvLVOUVny6tTJPRutsZLkmnTeMTiXnsPexUiY7UTYlzOMeeoUSTDuJXJz6CM+gSc52CiKoHK/gE","device_id":"TNLOYXJFXM","sender_key":"e9W0gpUcSEKOQ8P/xIdroHUpP7yG4EjQfueiAngESRk","session_id":"hhZ8TBs9Xp0dmuvC6XpDBYsAKnTqb8WiBhZMzHcbBXI"},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","event_id":"\$KKIZX8cuB3S3uzS7CDtRlTkcaJRW73e2HW2NuW6OTEg","origin_server_ts":1709565580991,"unsigned":{"age":999}},{"type":"m.room.member","content":{"membership":"join","displayname":"Düsterbehn-Hardenbergshausen, Michael von"},"sender":"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de","state_key":"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de","event_id":"\$UNSLEyhC_93oQlt0tWoai4CCd3LH2GJJexM0WN2wxCA","origin_server_ts":1709565581813,"unsigned":{"replaces_state":"\$4sZ3CF67SUh0n5WG0ZKS47Epj9B_d842RJjnrQmUKQo","prev_content":{"is_direct":true,"membership":"invite","displayname":"Düsterbehn-Hardenbergshausen, Michael von"},"prev_sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","age":177}},{"type":"m.room.member","content":{"membership":"join","displayname":"Düsterbehn-Hardenbergshausen, Michael von"},"sender":"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de","state_key":"@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de","event_id":"\$UNSLEyhC_93oQlt0tWoai4CCd3LH2GJJexM0WN2wxCA","origin_server_ts":1709565581813,"unsigned":{"replaces_state":"\$4sZ3CF67SUh0n5WG0ZKS47Epj9B_d842RJjnrQmUKQo","prev_content":{"is_direct":true,"membership":"invite","displayname":"Düsterbehn-Hardenbergshausen, Michael von"},"prev_sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de","age":177}}],"limited":true,"prev_batch":"s198503_227245_8_1404_23588_11_51066_267416_0_2639"},"ephemeral":{"events":[]},"account_data":{"events":[]},"unread_notifications":{"highlight_count":0,"notification_count":0}}}},"presence":{"events":[{"type":"m.presence","content":{"presence":"online","last_active_ago":843,"currently_active":true},"sender":"@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de"}]},"device_lists":{"changed":["@duesterbehn-hardenbergshausen_michael_von:tim-alpha.staging.famedly.de","@toboggen_veronika_freifrau:tim-alpha.staging.famedly.de"],"left":[]},"device_one_time_keys_count":{"signed_curve25519":65},"device_unused_fallback_key_types":["signed_curve25519"],"org.matrix.msc2732.device_unused_fallback_key_types":["signed_curve25519"]}',
          ),
        ),
      );
      //await client.handleSync(SyncUpdate.fromJson(jsonDecode('')));
      final room = client.getRoomById(
        RoomId('!bWEUQDujMKwjxkCXYr:tim-alpha.staging.famedly.de'),
      )!;
      await room.postLoad();
      final participants = await room.requestParticipants();

      expect(
        participants.where((u) => u.membership == Membership.join).length,
        2,
      );

      await client.abortSync();
      client.rooms.clear();
      await client.database.clearCache();
      await client.dispose(closeDatabase: true);
    });
    test('leaveThenInvite should be invited', () async {
      // Synapse includes a room in both invite and leave if you leave and get
      // reinvited while you are offline. The other direction only contains the
      // room in leave. Verify that we actually store the invite in the first
      // case. See also
      // https://github.com/famedly/product-management/issues/2283
      final client = await getClient();
      await client.abortSync();
      client.rooms.clear();
      await client.database.clearCache();

      const roomId = RoomId('!inviteLeaveRoom:example.com');
      await client.handleSync(
        SyncUpdate(
          nextBatch: 'ABCDEF',
          rooms: RoomsUpdate(
            invite: {
              roomId: InvitedRoomUpdate(
                inviteState: [
                  StrippedStateEvent(
                    type: EventTypes.RoomMember,
                    senderId: UserId('@bob:example.com'),
                    stateKey: client.userID,
                    content: {'membership': 'invite'},
                  ),
                ],
              ),
            },
            leave: {
              roomId: LeftRoomUpdate(
                state: [
                  MatrixEvent(
                    type: EventTypes.RoomMember,
                    senderId: client.userID!,
                    stateKey: client.userID,
                    originServerTs: DateTime.now(),
                    eventId: EventId(
                      '\$abcdefwsjaskdfabsjfhabfsjgbahsjfkgbasjffsajfgsfd',
                    ),
                    content: {'membership': 'leave'},
                  ),
                ],
              ),
            },
          ),
        ),
      );

      final room = client.getRoomById(roomId);

      expect(room?.membership, Membership.invite);

      await client.abortSync();
      client.rooms.clear();
      await client.database.clearCache();
      await client.dispose(closeDatabase: true);
    });
    test('ownProfile', () async {
      final client = await getClient();
      await client.abortSync();
      client.rooms.clear();
      await client.database.clearCache();
      await client.handleSync(
        SyncUpdate.fromJson(
          jsonDecode(
            '{"next_batch":"s82_571_2_6_39_1_2_34_1","account_data":{"events":[{"type":"m.push_rules","content":{"global":{"underride":[{"conditions":[{"kind":"event_match","key":"type","pattern":"m.call.invite"}],"actions":["notify",{"set_tweak":"sound","value":"ring"},{"set_tweak":"highlight","value":false}],"rule_id":".m.rule.call","default":true,"enabled":true},{"conditions":[{"kind":"room_member_count","is":"2"},{"kind":"event_match","key":"type","pattern":"m.room.message"}],"actions":["notify",{"set_tweak":"sound","value":"default"},{"set_tweak":"highlight","value":false}],"rule_id":".m.rule.room_one_to_one","default":true,"enabled":true},{"conditions":[{"kind":"room_member_count","is":"2"},{"kind":"event_match","key":"type","pattern":"m.room.encrypted"}],"actions":["notify",{"set_tweak":"sound","value":"default"},{"set_tweak":"highlight","value":false}],"rule_id":".m.rule.encrypted_room_one_to_one","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"type","pattern":"m.room.message"}],"actions":["notify",{"set_tweak":"highlight","value":false}],"rule_id":".m.rule.message","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"type","pattern":"m.room.encrypted"}],"actions":["notify",{"set_tweak":"highlight","value":false}],"rule_id":".m.rule.encrypted","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"type","pattern":"im.vector.modular.widgets"},{"kind":"event_match","key":"content.type","pattern":"jitsi"},{"kind":"event_match","key":"state_key","pattern":"*"}],"actions":["notify",{"set_tweak":"highlight","value":false}],"rule_id":".im.vector.jitsi","default":true,"enabled":true}],"sender":[],"room":[],"content":[{"actions":["notify",{"set_tweak":"sound","value":"default"},{"set_tweak":"highlight"}],"pattern":"056d6976-fb61-47cf-86f0-147387461565","rule_id":".m.rule.contains_user_name","default":true,"enabled":true}],"override":[{"conditions":[],"actions":["dont_notify"],"rule_id":".m.rule.master","default":true,"enabled":false},{"conditions":[{"kind":"event_match","key":"content.msgtype","pattern":"m.notice"}],"actions":["dont_notify"],"rule_id":".m.rule.suppress_notices","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"type","pattern":"m.room.member"},{"kind":"event_match","key":"content.membership","pattern":"invite"},{"kind":"event_match","key":"state_key","pattern":"@056d6976-fb61-47cf-86f0-147387461565:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de"}],"actions":["notify",{"set_tweak":"sound","value":"default"},{"set_tweak":"highlight","value":false}],"rule_id":".m.rule.invite_for_me","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"type","pattern":"m.room.member"}],"actions":["dont_notify"],"rule_id":".m.rule.member_event","default":true,"enabled":true},{"conditions":[{"kind":"contains_display_name"}],"actions":["notify",{"set_tweak":"sound","value":"default"},{"set_tweak":"highlight"}],"rule_id":".m.rule.contains_display_name","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"content.body","pattern":"@room"},{"kind":"sender_notification_permission","key":"room"}],"actions":["notify",{"set_tweak":"highlight","value":true}],"rule_id":".m.rule.roomnotif","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"type","pattern":"m.room.tombstone"},{"kind":"event_match","key":"state_key","pattern":""}],"actions":["notify",{"set_tweak":"highlight","value":true}],"rule_id":".m.rule.tombstone","default":true,"enabled":true},{"conditions":[{"kind":"event_match","key":"type","pattern":"m.reaction"}],"actions":["dont_notify"],"rule_id":".m.rule.reaction","default":true,"enabled":true}]},"device":{}}}]},"presence":{"events":[{"type":"m.presence","sender":"@056d6976-fb61-47cf-86f0-147387461565:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"presence":"online","last_active_ago":43,"currently_active":true}}]},"device_one_time_keys_count":{"signed_curve25519":66},"org.matrix.msc2732.device_unused_fallback_key_types":["signed_curve25519"],"device_unused_fallback_key_types":["signed_curve25519"],"rooms":{"join":{"!MEgZosbiZqjSjbHFqI:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de":{"timeline":{"events":[{"type":"m.room.member","sender":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"membership":"join","displayname":"Lars Kaiser"},"state_key":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","origin_server_ts":1647296944593,"unsigned":{"age":545455},"event_id":"\$mk9kFUEAKBZJgarWApLyYqOZQQocLIVV8tWp_gJEZFU"},{"type":"m.room.power_levels","sender":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"users":{"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de":100},"users_default":0,"events":{"m.room.name":50,"m.room.power_levels":100,"m.room.history_visibility":100,"m.room.canonical_alias":50,"m.room.avatar":50,"m.room.tombstone":100,"m.room.server_acl":100,"m.room.encryption":100},"events_default":0,"state_default":50,"ban":50,"kick":50,"redact":50,"invite":50,"historical":100},"state_key":"","origin_server_ts":1647296944690,"unsigned":{"age":545358},"event_id":"\$3wL2YgVNQzgfl8y_ksi3BPMqRs94jb_m0WRonL1HNpY"},{"type":"m.room.canonical_alias","sender":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"alias":"#user-discovery:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de"},"state_key":"","origin_server_ts":1647296944806,"unsigned":{"age":545242},"event_id":"\$yXaVETL9F4jSN9rpRNyT_kUoctzD07n5Z4AIHziP7DQ"},{"type":"m.room.join_rules","sender":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"join_rule":"public"},"state_key":"","origin_server_ts":1647296944894,"unsigned":{"age":545154},"event_id":"\$jBDHhgpNqr125eWUsGVw4r7ZG2hgr0BTzzR77S-ubvY"},{"type":"m.room.history_visibility","sender":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"history_visibility":"shared"},"state_key":"","origin_server_ts":1647296944965,"unsigned":{"age":545083},"event_id":"\$kMessP7gAphUKW7mzOLlJT6NT8IsVGPmGir3_1uBNCE"},{"type":"m.room.name","sender":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"name":"User Discovery"},"state_key":"","origin_server_ts":1647296945062,"unsigned":{"age":544986},"event_id":"\$Bo9Ut_0vcr3FuxCRye4IHEMxUxIIcSwc-ePnMzx-hYU"},{"type":"m.room.member","sender":"@test:fakeServer.notExisting","content":{"membership":"join","displayname":"1c2e5c2b-f958-45a5-9fcb-eef3969c31df"},"state_key":"@test:fakeServer.notExisting","origin_server_ts":1647296989893,"unsigned":{"age":500155},"event_id":"\$fYCf2qtlHwzcdLgwjHb2EOdStv3isAlIUy2Esh5qfVE"},{"type":"m.room.member","sender":"@test:fakeServer.notExisting","content":{"membership":"join","displayname":"Some First Name Some Last Name"},"state_key":"@test:fakeServer.notExisting","origin_server_ts":1647296990076,"unsigned":{"replaces_state":"\$fYCf2qtlHwzcdLgwjHb2EOdStv3isAlIUy2Esh5qfVE","prev_content":{"membership":"join","displayname":"1c2e5c2b-f958-45a5-9fcb-eef3969c31df"},"prev_sender":"@test:fakeServer.notExisting","age":499972},"event_id":"\$3Ut97nFBgOtsrnRPW-pqr28z7ETNMttj7GcjkIv4zWw"},{"type":"m.room.member","sender":"@056d6976-fb61-47cf-86f0-147387461565:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"membership":"join","displayname":"056d6976-fb61-47cf-86f0-147387461565"},"state_key":"@056d6976-fb61-47cf-86f0-147387461565:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","origin_server_ts":1647297489154,"unsigned":{"age":894},"event_id":"\$6EsjHSLQDVDW9WDH1c5Eu57VaPGZmOPtNRjCjtWPLV0"},{"type":"m.room.member","sender":"@056d6976-fb61-47cf-86f0-147387461565:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"membership":"join","displayname":"Another User"},"state_key":"@056d6976-fb61-47cf-86f0-147387461565:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","origin_server_ts":1647297489290,"unsigned":{"replaces_state":"\$6EsjHSLQDVDW9WDH1c5Eu57VaPGZmOPtNRjCjtWPLV0","prev_content":{"membership":"join","displayname":"056d6976-fb61-47cf-86f0-147387461565"},"prev_sender":"@056d6976-fb61-47cf-86f0-147387461565:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","age":758},"event_id":"\$dtQblqCbjr3TGc3WmrQ4YTkHaXJ2PcO0TAYDr9K7iQc"}],"prev_batch":"t2-62_571_2_6_39_1_2_34_1","limited":true},"state":{"events":[{"type":"m.room.create","sender":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de","content":{"m.federate":false,"room_version":"9","creator":"@8640f1e6-a824-4f9c-9924-2d8fc40bc030:c3d35860-36fe-45d1-8e16-936cf50513fb.gedisa-staging.famedly.de"},"state_key":"","origin_server_ts":1647296944511,"unsigned":{"age":545537},"event_id":"\$PAWKKULBVOLnqfrAAtXZz8tHEPXXjgRVbJJLifwQWbE"}]},"account_data":{"events":[]},"ephemeral":{"events":[]},"unread_notifications":{"notification_count":0,"highlight_count":0},"summary":{"m.joined_member_count":3,"m.invited_member_count":0},"org.matrix.msc2654.unread_count":0}}}}',
          ),
        ),
      );
      final profile = await client.getUserProfile(client.userID!);
      expect(profile.displayname, 'Some First Name Some Last Name');
      expect(profile.outdated, false);
      await client.dispose(closeDatabase: true);
    });
    test('sendToDeviceEncrypted', () async {
      FakeMatrixApi.calledEndpoints.clear();

      await matrix.sendToDeviceEncrypted(
        matrix.userDeviceKeys['@alice:example.com']!.deviceKeys.values.toList(),
        'm.message',
        {'msgtype': 'm.text', 'body': 'Hello world'},
      );
      expect(
        FakeMatrixApi.calledEndpoints.keys.any(
          (k) => k.startsWith('/client/v3/sendToDevice/m.room.encrypted'),
        ),
        true,
      );
    });
    test('sendToDeviceEncryptedChunked', () async {
      FakeMatrixApi.calledEndpoints.clear();
      await matrix.sendToDeviceEncryptedChunked(
        matrix.userDeviceKeys['@alice:example.com']!.deviceKeys.values.toList(),
        'm.message',
        {'msgtype': 'm.text', 'body': 'Hello world'},
      );
      await Future.delayed(Duration(milliseconds: 100));
      expect(
        FakeMatrixApi.calledEndpoints.keys
            .where(
              (k) => k.startsWith('/client/v3/sendToDevice/m.room.encrypted'),
            )
            .length,
        1,
      );

      final deviceKeys = <DeviceKeys>[];
      for (var i = 0; i < 260; i++) {
        final account = vod.Account();
        final keys = account.identityKeys;
        const userId = '@testuser:example.org';
        final deviceId = 'DEVICE$i';
        final keyObj = {
          'user_id': userId,
          'device_id': deviceId,
          'algorithms': [
            'm.olm.v1.curve25519-aes-sha2',
            'm.megolm.v1.aes-sha2',
          ],
          'keys': {
            'curve25519:$deviceId': keys.curve25519.toBase64(),
            'ed25519:$deviceId': keys.ed25519.toBase64(),
          },
        };
        final signature = account.sign(
          String.fromCharCodes(canonicalJson.encode(keyObj)),
        );
        keyObj['signatures'] = {
          userId: {'ed25519:$deviceId': signature.toBase64()},
        };
        deviceKeys.add(DeviceKeys.fromJson(keyObj, matrix));
      }
      FakeMatrixApi.calledEndpoints.clear();
      await matrix.sendToDeviceEncryptedChunked(deviceKeys, 'm.message', {
        'msgtype': 'm.text',
        'body': 'Hello world',
      });
      // all chunks are sent before the future completes
      expect(
        FakeMatrixApi.calledEndpoints.keys
            .where(
              (k) => k.startsWith('/client/v3/sendToDevice/m.room.encrypted'),
            )
            .length,
        2,
      );
    });
    test('send to_device queue', () async {
      // we test:
      // send fox --> fail
      // send raccoon --> fox & raccoon sent
      // send bunny --> only bunny sent
      final client = await getClient();
      FakeMatrixApi.failToDevice = true;
      final foxContent = {
        '@fox:example.org': {
          '*': {'fox': 'hole'},
        },
      };
      final raccoonContent = {
        '@fox:example.org': {
          '*': {'raccoon': 'mask'},
        },
      };
      final bunnyContent = {
        '@fox:example.org': {
          '*': {'bunny': 'burrow'},
        },
      };
      await client
          .sendToDevice('foxies', 'floof_txnid', foxContent)
          .catchError((e) => null); // ignore the error
      FakeMatrixApi.failToDevice = false;
      FakeMatrixApi.calledEndpoints.clear();
      await client.sendToDevice('raccoon', 'raccoon_txnid', raccoonContent);
      expect(
        json.decode(
          FakeMatrixApi
              .calledEndpoints['/client/v3/sendToDevice/foxies/floof_txnid']?[0],
        )['messages'],
        foxContent,
      );
      expect(
        json.decode(
          FakeMatrixApi
              .calledEndpoints['/client/v3/sendToDevice/raccoon/raccoon_txnid']?[0],
        )['messages'],
        raccoonContent,
      );
      FakeMatrixApi.calledEndpoints.clear();
      await client.sendToDevice('bunny', 'bunny_txnid', bunnyContent);
      expect(
        FakeMatrixApi
            .calledEndpoints['/client/v3/sendToDevice/foxies/floof_txnid'],
        null,
      );
      expect(
        FakeMatrixApi
            .calledEndpoints['/client/v3/sendToDevice/raccoon/raccoon_txnid'],
        null,
      );
      expect(
        json.decode(
          FakeMatrixApi
              .calledEndpoints['/client/v3/sendToDevice/bunny/bunny_txnid']?[0],
        )['messages'],
        bunnyContent,
      );
      await client.dispose(closeDatabase: true);
    });
    test('send to_device queue multiple', () async {
      // we test:
      // send fox --> fail
      // send raccoon --> fail
      // send bunny --> all sent
      final client = await getClient();
      await client.abortSync();

      FakeMatrixApi.failToDevice = true;
      final foxContent = {
        '@fox:example.org': {
          '*': {'fox': 'hole'},
        },
      };
      final raccoonContent = {
        '@fox:example.org': {
          '*': {'raccoon': 'mask'},
        },
      };
      final bunnyContent = {
        '@fox:example.org': {
          '*': {'bunny': 'burrow'},
        },
      };
      await client
          .sendToDevice('foxies', 'floof_txnid', foxContent)
          .catchError((e) => null); // ignore the error

      await FakeMatrixApi.firstWhereValue(
        '/client/v3/sendToDevice/foxies/floof_txnid',
      );
      FakeMatrixApi.calledEndpoints.clear();

      await client
          .sendToDevice('raccoon', 'raccoon_txnid', raccoonContent)
          .catchError((e) => null);

      await FakeMatrixApi.firstWhereValue(
        '/client/v3/sendToDevice/foxies/floof_txnid',
      );

      FakeMatrixApi.calledEndpoints.clear();
      FakeMatrixApi.failToDevice = false;

      await client.sendToDevice('bunny', 'bunny_txnid', bunnyContent);

      await FakeMatrixApi.firstWhereValue(
        '/client/v3/sendToDevice/foxies/floof_txnid',
      );
      await FakeMatrixApi.firstWhereValue(
        '/client/v3/sendToDevice/bunny/bunny_txnid',
      );
      final foxcall = FakeMatrixApi
          .calledEndpoints['/client/v3/sendToDevice/foxies/floof_txnid']?[0];
      expect(foxcall != null, true);
      expect(json.decode(foxcall)['messages'], foxContent);

      final racooncall = FakeMatrixApi
          .calledEndpoints['/client/v3/sendToDevice/raccoon/raccoon_txnid']?[0];
      expect(racooncall != null, true);
      expect(json.decode(racooncall)['messages'], raccoonContent);

      final bunnycall = FakeMatrixApi
          .calledEndpoints['/client/v3/sendToDevice/bunny/bunny_txnid']?[0];
      expect(bunnycall != null, true);
      expect(json.decode(bunnycall)['messages'], bunnyContent);

      await client.dispose(closeDatabase: true);
    });
    test('startDirectChat', () async {
      await matrix.startDirectChat(
        UserId('@alice:example.com'),
        waitForSync: false,
      );

      expect(
        json.decode(
          FakeMatrixApi.calledEndpoints['/client/v3/createRoom']?.last,
        ),
        {
          'initial_state': [
            {
              'content': {'algorithm': 'm.megolm.v1.aes-sha2'},
              'type': 'm.room.encryption',
            },
          ],
          'invite': ['@alice:example.com'],
          'is_direct': true,
          'preset': 'trusted_private_chat',
        },
      );
    });

    test('createGroupChat', () async {
      await matrix.createGroupChat(groupName: 'Testgroup', waitForSync: false);

      expect(
        json.decode(
          FakeMatrixApi.calledEndpoints['/client/v3/createRoom']?.last,
        ),
        {
          'initial_state': [
            {
              'content': {'algorithm': 'm.megolm.v1.aes-sha2'},
              'type': 'm.room.encryption',
            },
          ],
          'name': 'Testgroup',
          'preset': 'private_chat',
        },
      );

      const powerLevelsPath =
          '/client/v3/rooms/!1234%3AfakeServer.notExisting/state/m.room.power_levels';
      List<Object?> powerLevelPuts() => FakeMatrixApi
          .calledEndpoints[powerLevelsPath]!
          .whereType<String>()
          .map(json.decode)
          .toList();

      await matrix.createGroupChat(
        groupName: 'Testgroup',
        waitForSync: false,
        groupCall: true,
      );

      expect(
        json.decode(
          FakeMatrixApi.calledEndpoints['/client/v3/createRoom']?.last,
        ),
        isNot(contains('power_level_content_override')),
      );
      expect(powerLevelPuts().last, {
        'events': {'m.room.power_levels': 100, 'com.famedly.call.member': 0},
        'events_default': 0,
        'state_default': 50,
      });

      await matrix.createGroupChat(
        groupName: 'Testgroup',
        waitForSync: false,
        groupCall: true,
        powerLevelContentOverride: {'events_default': 12},
      );

      expect(
        json.decode(
          FakeMatrixApi.calledEndpoints['/client/v3/createRoom']?.last,
        )['power_level_content_override'],
        {'events_default': 12},
      );
      expect(powerLevelPuts().last, {
        'events': {'m.room.power_levels': 100, 'com.famedly.call.member': 12},
        'events_default': 12,
        'state_default': 50,
      });

      final putsBefore = powerLevelPuts().length;
      await matrix.createGroupChat(
        groupName: 'Testgroup',
        waitForSync: false,
        groupCall: true,
        powerLevelContentOverride: {
          'events': {'com.famedly.call.member': 14},
        },
      );

      expect(powerLevelPuts().length, putsBefore);
    });
    test('mergeEventPowerLevels retries failed writes twice', () async {
      final client = await getClient();
      var powerLevels = <String, Object?>{
        'events': {'m.room.power_levels': 100},
        'state_default': 50,
      };
      var failures = 2;
      client.httpClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(jsonEncode(powerLevels), 200);
        }
        if (failures-- > 0) return http.Response('', 502);
        powerLevels = jsonDecode(request.body);
        return http.Response(jsonEncode({'event_id': r'$pl'}), 200);
      });

      await client.mergeEventPowerLevels('!room:example.com', {
        'm.reaction': 0,
      });

      expect(powerLevels['events'], {
        'm.room.power_levels': 100,
        'm.reaction': 0,
      });
      await client.dispose();
    });
    test('Test the fake store api', () async {
      final database = await getDatabase();
      final client1 = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: database,
      );

      await client1.init(
        newToken: 'abc123',
        newUserID: UserId('@test:fakeServer.notExisting'),
        newHomeserver: Uri.parse('https://fakeServer.notExisting'),
        newDeviceName: 'Text Matrix Client',
        newDeviceID: DeviceId('GHTYAJCE'),
        newOlmAccount: pickledOlmAccount,
      );

      await client1.abortSync();

      expect(client1.isLogged(), true);
      expect(client1.rooms.length, 3);

      final client2 = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: database,
      );

      await client2.init();

      await client2.abortSync();

      expect(client2.isLogged(), true);
      expect(client2.accessToken, client1.accessToken);
      expect(client2.userID, client1.userID);
      expect(client2.homeserver, client1.homeserver);
      expect(client2.deviceID, client1.deviceID);
      expect(client2.deviceName, client1.deviceName);
      expect(client2.rooms.length, 3);
      if (client2.encryptionEnabled) {
        expect(
          client2.encryption?.fingerprintKey,
          client1.encryption?.fingerprintKey,
        );
        expect(
          client2.encryption?.identityKey,
          client1.encryption?.identityKey,
        );
        expect(client2.rooms[1].id, client1.rooms[1].id);
      }

      await client1.logout();
      await client2.logout();
    });
    test('changePassword', () async {
      await matrix.changePassword('1234', oldPassword: '123456');
    });
    test('ignoredUsers', () async {
      expect(matrix.ignoredUsers, []);
      matrix.accountData['m.ignored_user_list'] = BasicEvent(
        type: 'm.ignored_user_list',
        content: {
          'ignored_users': {'@charley:stupid.abc': {}},
        },
      );
      expect(matrix.ignoredUsers, ['@charley:stupid.abc']);
      await matrix.ignoreUser(UserId('@charley2:stupid.abc'));
      await matrix.unignoreUser(UserId('@charley:stupid.abc'));
    });
    test('upload', () async {
      final client = await getClient();
      final response = await client.uploadContent(
        Uint8List(0),
        filename: 'file.jpeg',
      );
      expect(response.toString(), 'mxc://example.com/AQwafuaFswefuhsfAFAgsw');
      expect(
        await client.database.getFile(response) != null,
        client.database.supportsFileStoring,
      );
      await client.dispose(closeDatabase: true);
    });

    test('a fresh fetch with zero cache lifetime is cached', () async {
      final client = await getClient();
      await client.database.clearCache();
      FakeMatrixApi.calledEndpoints.clear();

      final fresh = await client.getVersions(cacheLifetime: Duration.zero);
      final cached = await client.getVersions();

      expect(FakeMatrixApi.calledEndpoints['/client/versions']?.length, 1);
      expect(cached.versions, fresh.versions);
      await client.dispose(closeDatabase: true);
    });

    test('a zero cache lifetime skips a fresh cached entry', () async {
      final client = await getClient();
      await client.database.clearCache();
      FakeMatrixApi.calledEndpoints.clear();

      await client.getVersions();
      await client.getVersions(cacheLifetime: Duration.zero);

      expect(FakeMatrixApi.calledEndpoints['/client/versions']?.length, 2);
      await client.dispose(closeDatabase: true);
    });

    test('a failed fresh fetch falls back to the cached entry', () async {
      final client = await getClient();
      await client.database.cacheCustomObject('test', {'value': 'old'});

      final value = await client.requestAndCache<String>(
        () async => throw Exception('offline'),
        fromJson: (json) => json['value'] as String,
        toJson: (value) => {'value': value},
        cacheKey: 'test',
        cacheLifetime: Duration.zero,
        throwOnUpdateFailure: false,
      );

      expect(value, 'old');
      await client.dispose(closeDatabase: true);
    });

    test('a closed database still returns the response', () async {
      final client = await getClient();
      await client.dispose(closeDatabase: true);

      final value = await client.requestAndCache<String>(
        () async => 'new',
        fromJson: (json) => json['value'] as String,
        toJson: (value) => {'value': value},
        cacheKey: 'unread',
        cacheLifetime: Duration.zero,
        throwOnUpdateFailure: true,
      );

      expect(value, 'new');
    });

    test('refreshAccessToken', () async {
      final client = await getClient();
      expect(client.accessToken, 'abcd');
      await client.refreshAccessToken();
      expect(client.accessToken, 'a_new_token');
      await client.dispose();
    });

    test('a refresh without a new refresh token keeps the old one', () async {
      final client = await getClient();
      client.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({'access_token': 'a_new_token', 'expires_in_ms': 60000}),
          200,
        ),
      );
      await client.refreshAccessToken();

      final storedClient = await client.database.getClient(client.clientName);
      expect(storedClient?['token'], 'a_new_token');
      expect(storedClient?['refresh_token'], 'refresh_abcd');
      await client.dispose();
    });

    test('a refresh does not put back an older olm account', () async {
      final client = await getClient();
      final olmAccount = client.encryption!.pickledOlmAccount;
      final heldTransaction = Completer<void>();
      final transaction = client.database.transaction(
        () => heldTransaction.future,
      );
      final refresh = client.refreshAccessToken();
      while (client.accessToken != 'a_new_token') {
        await Future.delayed(Duration.zero);
      }
      await client.encryption!.olmManager.uploadKeys();
      expect(client.encryption!.pickledOlmAccount, isNot(olmAccount));
      heldTransaction.complete();
      await Future.wait([transaction, refresh]);

      final storedClient = await client.database.getClient(client.clientName);
      expect(storedClient?['token'], 'a_new_token');
      expect(
        storedClient?['olm_account'],
        client.encryption!.pickledOlmAccount,
      );
      await client.dispose();
    });

    test('an init during a soft logout stores only the tokens', () async {
      final client = await getClient();
      await client.database.updateClientKeys('stored_olm_account');
      await client.database.storePrevBatch('stored_prev_batch');
      client.onLoginStateChanged.add(LoginState.softLoggedOut);
      await client.init(
        newToken: 'a_new_token',
        newRefreshToken: 'a_new_refresh_token',
        newOidcClientId: 'oidc_client',
        newHomeserver: client.homeserver,
        newUserID: client.userID,
        newDeviceID: client.deviceID,
        newDeviceName: client.deviceName,
      );

      final storedClient = await client.database.getClient(client.clientName);
      expect(storedClient?['token'], 'a_new_token');
      expect(storedClient?['refresh_token'], 'a_new_refresh_token');
      expect(storedClient?['oidc_client_id'], 'oidc_client');
      expect(storedClient?['olm_account'], 'stored_olm_account');
      expect(storedClient?['prev_batch'], 'stored_prev_batch');
      await client.dispose();
    });

    test('dispose waits for a running refresh', () async {
      final client = await getClient();
      final olmAccount = (await client.database.getClient(
        client.clientName,
      ))?['olm_account'];
      final heldRefresh = _HeldRefresh(client.httpClient);
      client.httpClient = heldRefresh;
      final refresh = client.refreshAccessToken();
      await heldRefresh.reached.future;
      var disposed = false;
      final dispose = client
          .dispose(closeDatabase: false)
          .then((_) => disposed = true);
      await Future.delayed(const Duration(milliseconds: 50));

      expect(disposed, isFalse);
      heldRefresh.release.complete();
      await Future.wait([refresh, dispose]);

      final storedClient = await client.database.getClient(client.clientName);
      expect(storedClient?['token'], 'a_new_token');
      expect(olmAccount, isNotNull);
      expect(storedClient?['olm_account'], olmAccount);
      await client.database.close();
    });

    test('no refresh starts after dispose', () async {
      final client = await getClient();
      final refreshes = _CountedRefresh(client.httpClient);
      client.httpClient = refreshes;
      await client.dispose(closeDatabase: false);

      await expectLater(client.refreshAccessToken(), throwsException);
      expect(refreshes.count, 0);
      await client.database.close();
    });

    test('a client imported from a dump syncs and refreshes', () async {
      final export = await (await getClient()).exportDump();
      final client = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );
      final synced = client.onSync.stream.first;
      expect(await client.importDump(export!), isTrue);
      await client.refreshAccessToken();
      await synced;

      expect(client.accessToken, 'a_new_token');
      await client.dispose();
    });

    test('a logout waits for a running refresh before clearing', () async {
      final client = await getClient();
      final heldRefresh = _HeldRefresh(client.httpClient);
      client.httpClient = heldRefresh;
      final refresh = client.refreshAccessToken();
      await heldRefresh.reached.future;
      final clear = client.clear();
      await Future.delayed(const Duration(milliseconds: 50));

      expect(client.isLogged(), isTrue);
      heldRefresh.release.complete();
      await Future.wait([refresh, clear]);

      expect(client.accessToken, isNull);
      expect(await client.database.getClient(client.clientName), isNull);
      await client.dispose();
    });

    test(
      'a last event refreshed before a logout is not stored after',
      () async {
        final client = await getClient();
        const id = RoomId('!refreshed:example.com');
        final release = Completer<void>();
        client.httpClient = MockClient((_) async {
          await release.future;
          return http.Response(jsonEncode(_lastEventChunk(id)), 200);
        });
        Future<void> join(String nextBatch, TimelineUpdate timeline) =>
            client.database.transaction(
              () => client.handleSync(
                SyncUpdate(
                  nextBatch: nextBatch,
                  rooms: RoomsUpdate(
                    join: {id: JoinedRoomUpdate(timeline: timeline)},
                  ),
                ),
              ),
            );
        await join('old', TimelineUpdate(events: [], limited: true));
        await client.clear();
        await join('new', TimelineUpdate());
        final fakeSyncs = <SyncUpdate>[];
        client.onSync.stream
            .where((u) => u.nextBatch.isEmpty)
            .listen(fakeSyncs.add);

        release.complete();
        await Future.delayed(const Duration(milliseconds: 500));

        expect(fakeSyncs, isEmpty);
        expect(client.getRoomById(id)?.lastEvent, isNull);
        await client.dispose();
      },
    );

    test(
      'a store queued behind a logout does not write the old room',
      () async {
        final client = await getClient();
        const id = RoomId('!stale:example.com');
        client.httpClient = MockClient(
          (_) async => http.Response(jsonEncode(_lastEventChunk(id)), 200),
        );
        await client.database.transaction(
          () => client.handleSync(
            SyncUpdate(
              nextBatch: 'old',
              rooms: RoomsUpdate(
                join: {
                  id: JoinedRoomUpdate(
                    timeline: TimelineUpdate(events: [], limited: true),
                  ),
                },
              ),
            ),
          ),
        );
        final heldLock = client.database.transaction(
          () => Future.delayed(const Duration(milliseconds: 600)),
        );
        await Future.delayed(const Duration(milliseconds: 100));
        await Future.wait([heldLock, client.clear()]);
        await client.database.transaction(() async {});

        expect(await client.database.getRoomList(client), isEmpty);
        await client.dispose();
      },
    );

    test(
      'refreshLastEvent does not rejoin a room left while fetching',
      () async {
        final client = await getClient();
        const id = RoomId('!left:example.com');
        final release = Completer<void>();
        client.httpClient = MockClient((_) async {
          await release.future;
          return http.Response(jsonEncode(_lastEventChunk(id)), 200);
        });
        Future<void> sync(RoomsUpdate rooms) => client.database.transaction(
          () => client.handleSync(SyncUpdate(nextBatch: 'n', rooms: rooms)),
        );
        await sync(RoomsUpdate(join: {id: JoinedRoomUpdate()}));
        final refresh = client.getRoomById(id)!.refreshLastEvent();
        await sync(RoomsUpdate(leave: {id: LeftRoomUpdate()}));

        release.complete();
        await refresh;

        expect(client.getRoomById(id), isNull);
        expect(await client.database.getSingleRoom(client, id), isNull);
        await client.dispose();
      },
    );

    test(
      'a failed store of refreshed last events does not stop later ones',
      () async {
        final database = _FailingTransactionDatabase(
          await databaseFactoryFfi.openDatabase(
            ':memory:',
            options: OpenDatabaseOptions(singleInstance: false),
          ),
        );
        await database.open();
        final client = await getClient(database: database);
        client.httpClient = MockClient(
          (request) async => http.Response(
            jsonEncode(_lastEventChunk(RoomId(request.url.pathSegments[4]))),
            200,
          ),
        );
        Future<void> joinLimited(RoomId id) => client.database.transaction(
          () => client.handleSync(
            SyncUpdate(
              nextBatch: 'n',
              rooms: RoomsUpdate(
                join: {
                  id: JoinedRoomUpdate(
                    timeline: TimelineUpdate(events: [], limited: true),
                  ),
                },
              ),
            ),
          ),
        );
        const failedId = RoomId('!failed:example.com');
        const laterId = RoomId('!later:example.com');

        await joinLimited(failedId);
        database.failNextTransaction = true;
        await database.failed.future;
        final fakeSync = client.onSync.stream.firstWhere(
          (u) => u.nextBatch.isEmpty,
        );
        await joinLimited(laterId);

        expect((await fakeSync).rooms?.join?.keys, [failedId, laterId]);
        expect(
          client.getRoomById(laterId)?.lastEvent?.eventId,
          '\$last$laterId',
        );
        await client.dispose();
      },
    );

    test(
      'a sync waiting on the refresh does not run during a logout',
      () async {
        final client = await getClient();
        // A first refresh gives the access token an expiry.
        await client.refreshAccessToken();
        await client.abortSync();
        final heldRefresh = _HeldRefresh(client.httpClient);
        client.httpClient = heldRefresh;
        final sync = client.oneShotSync(timeout: const Duration(minutes: 5));
        await heldRefresh.reached.future;
        final clear = client.clear();
        heldRefresh.release.complete();
        await Future.wait([sync, clear]);

        expect(heldRefresh.syncsAfterRelease, 0);
        await client.dispose();
      },
    );

    test('concurrent refreshes share one request', () async {
      final client = await getClient();
      final refreshes = _CountedRefresh(client.httpClient);
      client.httpClient = refreshes;
      await Future.wait([
        client.refreshAccessToken(),
        client.refreshAccessToken(),
      ]);

      expect(refreshes.count, 1);
      await client.dispose();
    });

    test('soft logout callers do not start parallel refreshes', () async {
      final client = await getClient();
      // A first refresh gives the access token an expiry.
      await client.refreshAccessToken();
      final refreshes = _CountedRefresh(client.httpClient, failFirst: true);
      client.httpClient = refreshes;

      Future<void> softLogoutWithRetry() async {
        await client.ensureNotSoftLoggedOut(const Duration(minutes: 10));
        await client.ensureNotSoftLoggedOut(const Duration(minutes: 10));
      }

      await Future.wait(List.generate(5, (_) => softLogoutWithRetry()));

      expect(refreshes.count, 2);
      await client.dispose();
    });

    test(
      'no soft logout runs after a failed one cleared the session',
      () async {
        final client = await getClient();
        // A first refresh gives the access token an expiry.
        await client.refreshAccessToken();
        var softLogouts = 0;
        client.onSoftLogout = (_) async {
          softLogouts++;
          throw MatrixException.fromJson({
            'errcode': 'M_UNKNOWN_TOKEN',
            'error': 'refresh token does not exist',
          });
        };
        await expectLater(
          client.ensureNotSoftLoggedOut(const Duration(minutes: 10)),
          throwsA(isA<MatrixException>()),
        );
        expect(client.isLogged(), isFalse);
        expect(client.accessTokenExpiresAt, isNull);

        await client.ensureNotSoftLoggedOut(const Duration(minutes: 10));

        expect(softLogouts, 1);
        expect(client.onLoginStateChanged.value, LoginState.loggedOut);
        await client.dispose();
      },
    );

    test('a rate limited refresh keeps the session', () async {
      final client = await getClient();
      // A first refresh gives the access token an expiry.
      await client.refreshAccessToken();
      client.onSoftLogout = (_) async => throw MatrixException.fromJson({
        'errcode': 'M_LIMIT_EXCEEDED',
        'error': 'Too many requests',
      });

      await client.ensureNotSoftLoggedOut(const Duration(minutes: 10));

      expect(client.isLogged(), isTrue);
      expect(client.accessToken, isNotNull);
      await client.dispose();
    });

    test('a logout during the soft logout refresh stays logged out', () async {
      final client = await getClient();
      // A first refresh gives the access token an expiry.
      await client.refreshAccessToken();
      client.onSoftLogout = (client) => client.clear();

      await client.ensureNotSoftLoggedOut(const Duration(minutes: 10));

      expect(client.onLoginStateChanged.value, LoginState.loggedOut);
      await client.dispose();
    });

    test('handleSoftLogout', () async {
      final client = await getClient();
      expect(client.accessToken, 'abcd');
      var softLoggedOut = 0;
      client.onSoftLogout = (client) {
        softLoggedOut++;
        return client.refreshAccessToken();
      };
      FakeMatrixApi.expectedAccessToken = 'a_new_token';
      await client.oneShotSync();
      await client.oneShotSync();
      FakeMatrixApi.expectedAccessToken = null;
      expect(client.accessToken, 'a_new_token');
      expect(softLoggedOut, 1);
      final storedClient = await client.database.getClient(client.clientName);
      expect(storedClient?.tryGet<String>('token'), 'a_new_token');
      expect(
        storedClient?.tryGet<String>('refresh_token'),
        'another_new_token',
      );
      await client.dispose();
    });

    test('deleteOldFiles runs once, not on every sync', () async {
      final database = _DeleteOldFilesCounter(
        'delete_old_files_test',
        database: await databaseFactoryFfi.openDatabase(
          ':memory:',
          options: OpenDatabaseOptions(singleInstance: false),
        ),
        sqfliteFactory: databaseFactoryFfi,
      );
      await database.open();
      final client = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: database,
      );
      FakeMatrixApi.client = client;
      await client.checkHomeserver(
        Uri.parse('https://fakeServer.notExisting'),
        checkWellKnown: false,
      );
      await client.init(
        newToken: 'abcd',
        newUserID: UserId('@test:fakeServer.notExisting'),
        newHomeserver: client.homeserver,
        newDeviceName: 'Text Matrix Client',
        newDeviceID: DeviceId('GHTYAJCE'),
      );
      await client.oneShotSync();
      await client.oneShotSync();

      expect(database.deleteOldFilesCalls, 1);
      await client.dispose();
    });

    test('object equality', () async {
      final time1 = DateTime.fromMillisecondsSinceEpoch(1);
      final time2 = DateTime.fromMillisecondsSinceEpoch(0);
      final user1 = User(
        UserId('@user1:example.org'),
        room: Room(id: RoomId('!room1'), client: matrix),
      );
      final user2 = User(
        UserId('@user2:example.org'),
        room: Room(id: RoomId('!room1'), client: matrix),
      );
      // receipts
      expect(Receipt(user1, time1) == Receipt(user1, time1), true);
      expect(Receipt(user1, time1) == Receipt(user1, time2), false);
      expect(Receipt(user1, time1) == Receipt(user2, time1), false);
      // ignore: unrelated_type_equality_checks
      expect(Receipt(user1, time1) == 'beep', false);
      // users
      expect(user1 == user1, true);
      expect(user1 == user2, false);
      expect(
        user1 ==
            User(
              UserId('@user1:example.org'),
              room: Room(id: RoomId('!room2'), client: matrix),
            ),
        false,
      );
      expect(
        user1 ==
            User(
              UserId('@user1:example.org'),
              room: Room(id: RoomId('!room1'), client: matrix),
              membership: 'leave',
            ),
        false,
      );
      // ignore: unrelated_type_equality_checks
      expect(user1 == 'beep', false);
      // rooms
      expect(
        Room(id: RoomId('!room1'), client: matrix) ==
            Room(id: RoomId('!room1'), client: matrix),
        true,
      );
      expect(
        Room(id: RoomId('!room1'), client: matrix) ==
            Room(id: RoomId('!room2'), client: matrix),
        false,
      );
      // ignore: unrelated_type_equality_checks
      expect(Room(id: RoomId('!room1'), client: matrix) == 'beep', false);
    });

    test('clearCache', () async {
      final client = await getClient();
      client.backgroundSync = true;
      await client.clearCache();
      await client.dispose();
    });

    test('a sync aborted in flight leaves a single sync loop', () async {
      final client = await getClient();
      final syncs = <Completer<http.Response>>[];
      client.httpClient = MockClient((request) {
        if (!request.url.path.endsWith('/sync')) {
          return Future.value(http.Response('{}', 200));
        }
        return (syncs..add(Completer())).last.future;
      });
      client.syncErrorTimeoutSec = 0;

      client.backgroundSync = true;
      while (syncs.isEmpty) {
        await Future.delayed(Duration.zero);
      }
      final aborted = client.oneShotSync();
      await client.abortSync();
      final stale = [...syncs];
      client.backgroundSync = true;
      final restarted = client.oneShotSync();
      while (syncs.length == stale.length) {
        await Future.delayed(Duration.zero);
      }
      for (final sync in stale) {
        sync.complete(http.Response('{"next_batch": "stale"}', 200));
      }
      await aborted;

      // A second loop started by the aborted one would replace the restarted one.
      expect(client.oneShotSync(), same(restarted));
      await client.dispose(closeDatabase: false);
    });

    test('dispose', () async {
      await matrix.dispose(closeDatabase: true);
    });

    test('Database Migration', () async {
      final firstDatabase = await getDatabase();
      final firstClient = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: firstDatabase,
      );
      FakeMatrixApi.client = firstClient;
      await firstClient.checkHomeserver(
        Uri.parse('https://fakeServer.notExisting'),
        checkWellKnown: false,
      );
      await firstClient.init(
        newToken: 'abcd',
        newUserID: UserId('@test:fakeServer.notExisting'),
        newHomeserver: firstClient.homeserver,
        newDeviceName: 'Text Matrix Client',
        newDeviceID: DeviceId('GHTYAJCE'),
        newOlmAccount: pickledOlmAccount,
      );
      await Future.delayed(Duration(milliseconds: 200));
      await firstClient.dispose(closeDatabase: false);

      final newClient = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
        legacyDatabaseBuilder: (_) => firstDatabase,
      );
      final initStates = <InitState>{};
      await newClient.init(onInitStateChanged: initStates.add);
      expect(initStates, {
        InitState.initializing,
        InitState.migratingDatabase,
        InitState.settingUpEncryption,
        InitState.finished,
      });
      await Future.delayed(Duration(milliseconds: 200));
      expect(newClient.isLogged(), true);
      await newClient.dispose(closeDatabase: false);

      await firstDatabase.close();
      final sameOldFirstDatabase = await getDatabase();
      expect(await sameOldFirstDatabase.getClient('testclient'), null);
    });

    test('getEventByPushNotification', () async {
      final client =
          Client(
              'testclient',
              httpClient: FakeMatrixApi(),
              database: await getDatabase(),
            )
            ..accessToken = '1234'
            ..baseUri = Uri.parse('https://fakeserver.notexisting');
      Event? event;
      event = await client.getEventByPushNotification(
        PushNotification(devices: []),
      );
      expect(event, null);

      event = await client.getEventByPushNotification(
        PushNotification(
          devices: [],
          eventId: EventId('123'),
          roomId: RoomId('!localpart2:server.abc'),
          content: {'msgtype': 'm.text', 'body': 'Hello world'},
          roomAlias: RoomAlias('#testalias:blaaa'),
          roomName: 'TestRoomName',
          sender: UserId('@alicyy:example.com'),
          senderDisplayName: 'AlicE',
          type: 'm.room.message',
        ),
      );
      expect(event?.eventId, '123');
      expect(event?.body, 'Hello world');
      expect(event?.senderId, '@alicyy:example.com');
      expect(event?.senderFromMemoryOrFallback.calcDisplayname(), 'AlicE');
      expect(event?.type, 'm.room.message');
      expect(event?.messageType, 'm.text');
      expect(event?.room.id, '!localpart2:server.abc');
      expect(event?.room.name, 'TestRoomName');
      expect(event?.room.canonicalAlias, '#testalias:blaaa');
      final storedEvent = await client.database.getEventById(
        EventId('123'),
        event!.room,
      );
      expect(storedEvent?.eventId, event.eventId);

      event = await client.getEventByPushNotification(
        PushNotification(
          devices: [],
          eventId: EventId('1234'),
          roomId: RoomId('!localpart:server.abc'),
        ),
      );
      expect(event?.eventId, '143273582443PhrSn:example.org');
      expect(event?.room.id, '!localpart:server.abc');
      expect(event?.body, 'This is an example text message');
      expect(event?.messageType, 'm.text');
      expect(event?.type, 'm.room.message');
      final storedEvent2 = await client.database.getEventById(
        EventId('143273582443PhrSn:example.org'),
        event!.room,
      );
      expect(storedEvent2?.eventId, event.eventId);
    });

    test('Rooms and archived rooms getter', () async {
      final client = await getClient();
      await Future.delayed(Duration(milliseconds: 50));

      expect(
        client.rooms.length,
        3,
        reason:
            'Count of invited+joined before loadArchive() rooms does not match',
      );

      await client.loadArchive();

      expect(
        client.rooms.length,
        3,
        reason: 'Count of invited+joined rooms does not match',
      );

      await client.dispose();
    });

    test('Client Init Exception', () async {
      final customClient = Client(
        'failclient',
        database: await getMatrixSdkDatabase(),
      );
      try {
        await customClient.init(
          newToken: 'testtoken',
          newDeviceID: DeviceId('testdeviceid'),
          newDeviceName: 'testdevicename',
          newHomeserver: Uri.parse('https://test.server'),
          newOlmAccount: 'abcd',
          newUserID: UserId('@user:server'),
        );
        throw Exception('No exception?');
      } on ClientInitException catch (error) {
        expect(error.accessToken, 'testtoken');
        expect(error.deviceId, 'testdeviceid');
        expect(error.deviceName, 'testdevicename');
        expect(error.homeserver, Uri.parse('https://test.server'));
        expect(error.olmAccount, 'abcd');
        expect(error.userId, '@user:server');
        expect(
          error.originalException.runtimeType.toString(),
          'AnyhowException',
        );
      }
      await customClient.dispose(closeDatabase: true);
    });

    test('default and custom rooms sorter', () {
      final roomA = Room(id: RoomId('!roomA:example.com'), client: matrix)
        ..lastEvent = Event.fromJson({
          'type': 'm.room.message',
          'event_id': '\$evt_a',
          'sender': '@test:fakeServer.notExisting',
          'origin_server_ts': 1000,
          'content': {'msgtype': 'm.text', 'body': 'message a'},
        }, Room(id: RoomId('!roomA:example.com'), client: matrix));

      final roomB = Room(id: RoomId('!roomB:example.com'), client: matrix)
        ..lastEvent = Event.fromJson({
          'type': 'm.room.message',
          'event_id': '\$evt_b',
          'sender': '@test:fakeServer.notExisting',
          'origin_server_ts': 3000,
          'content': {'msgtype': 'm.text', 'body': 'message b'},
        }, Room(id: RoomId('!roomB:example.com'), client: matrix));

      final roomC = Room(id: RoomId('!roomC:example.com'), client: matrix)
        ..lastEvent = Event.fromJson({
          'type': 'm.room.message',
          'event_id': '\$evt_c',
          'sender': '@test:fakeServer.notExisting',
          'origin_server_ts': 2000,
          'content': {'msgtype': 'm.text', 'body': 'message c'},
        }, Room(id: RoomId('!roomC:example.com'), client: matrix));

      matrix.rooms.clear();
      matrix.rooms.addAll([roomA, roomB, roomC]);

      matrix.setCustomRoomSorter((a, b) => a.id.compareTo(b.id));
      expect(matrix.rooms, [
        roomA,
        roomB,
        roomC,
      ], reason: 'Rooms sorted by custom sorter (alphabetically)');

      matrix.setCustomRoomSorter(null);
      expect(matrix.rooms, [
        roomB,
        roomC,
        roomA,
      ], reason: 'Rooms should revert to default sort by latest event time');
    });

    test('only syncs that can change the room order sort the rooms', () async {
      var comparisons = 0;
      matrix.setCustomRoomSorter((a, b) {
        comparisons++;
        return a.id.compareTo(b.id);
      });
      comparisons = 0;

      await matrix.handleSync(SyncUpdate(nextBatch: 'empty'));
      expect(comparisons, 0);

      await matrix.handleSync(
        SyncUpdate(nextBatch: 'rooms', rooms: RoomsUpdate()),
      );
      expect(comparisons, isPositive);

      comparisons = 0;
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'accountData',
          accountData: [BasicEvent(type: 'com.example.test', content: {})],
        ),
      );
      expect(comparisons, isPositive);

      comparisons = 0;
      matrix.pinUnreadRooms = !matrix.pinUnreadRooms;
      await matrix.handleSync(SyncUpdate(nextBatch: 'pinUnread'));
      expect(comparisons, isPositive);

      comparisons = 0;
      matrix.rooms.first.lastEvent = null;
      await matrix.handleSync(SyncUpdate(nextBatch: 'lastEvent'));
      expect(comparisons, isPositive);

      comparisons = 0;
      await matrix.handleSync(SyncUpdate(nextBatch: 'emptyAgain'));
      expect(comparisons, 0);
    });

    test('lazily loaded members re-sort rooms on the next sync', () async {
      Room unnamedRoom(String id, String hero) => Room(
        id: RoomId(id),
        client: matrix,
        summary: RoomSummary.fromJson({
          'm.heroes': [hero],
        }),
      );
      final roomA = unnamedRoom('!a:example.com', '@zed:example.com');
      final roomB = unnamedRoom('!b:example.com', '@bob:example.com');
      matrix.rooms
        ..clear()
        ..addAll([roomA, roomB]);
      matrix.setCustomRoomSorter(
        (a, b) =>
            a.getLocalizedDisplayname().compareTo(b.getLocalizedDisplayname()),
      );
      expect(matrix.rooms, [roomB, roomA]);

      roomA.setState(
        User(UserId('@zed:example.com'), displayName: 'Aaron', room: roomA),
      );
      await matrix.handleSync(SyncUpdate(nextBatch: 'empty'));
      expect(matrix.rooms, [roomA, roomB]);
    });

    tearDown(() async {
      await matrix.dispose(closeDatabase: true);
    });
  });
}

/// Holds back the /refresh response until [release] completes.
class _HeldRefresh extends http.BaseClient {
  _HeldRefresh(this.inner);

  final http.Client inner;
  final reached = Completer<void>();
  final release = Completer<void>();
  var syncsAfterRelease = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.endsWith('/refresh')) {
      reached.complete();
      await release.future;
    }
    if (release.isCompleted && request.url.path.endsWith('/sync')) {
      syncsAfterRelease++;
    }
    return inner.send(request);
  }
}

/// Counts /refresh requests and can fail the first one like a dropped network.
class _CountedRefresh extends http.BaseClient {
  _CountedRefresh(this.inner, {this.failFirst = false});

  final http.Client inner;
  final bool failFirst;
  var count = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.endsWith('/refresh')) {
      count++;
      await Future.delayed(const Duration(milliseconds: 10));
      if (failFirst && count == 1) {
        throw http.ClientException('Network is unreachable');
      }
    }
    return inner.send(request);
  }
}

class _DeleteOldFilesCounter extends MatrixSdkDatabase {
  _DeleteOldFilesCounter(super.name, {super.database, super.sqfliteFactory})
    : super.buildWithoutOpen();

  var deleteOldFilesCalls = 0;

  @override
  Future<void> deleteOldFiles(int savedAt) async => deleteOldFilesCalls++;
}

Map<String, Object?> _lastEventChunk(RoomId roomId) => {
  'start': 's',
  'chunk': [
    {
      'content': {'body': 'last', 'msgtype': 'm.text'},
      'type': 'm.room.message',
      'event_id': '\$last$roomId',
      'room_id': roomId,
      'sender': '@example:example.org',
      'origin_server_ts': 0,
    },
  ],
};

class _FailingTransactionDatabase extends MatrixSdkDatabase {
  _FailingTransactionDatabase(Database database)
    : super.buildWithoutOpen(
        'failing_transaction',
        database: database,
        sqfliteFactory: databaseFactoryFfi,
      );

  var failNextTransaction = false;
  final failed = Completer<void>();

  @override
  Future<void> transaction(Future<void> Function() action) async {
    if (failNextTransaction) {
      failNextTransaction = false;
      failed.complete();
      throw Exception('Database unavailable');
    }
    await super.transaction(action);
  }
}
