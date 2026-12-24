// SPDX-FileCopyrightText: 2019, 2020 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/matrix.dart';
import 'package:test/test.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import 'fake_database.dart';

void main() async {
  /// All Tests related to the Event
  group('User', () {
    late Client client;
    late Room room;
    late User user1, user2;
    Future? vodInit;
    setUp(() async {
      try {
        vodInit ??= vod.init(
          wasmPath: './pkg/',
          libraryPath: './rust/target/debug/',
        );
        await vodInit;
      } catch (_) {
        Logs().d('Encryption via Vodozemac not enabled');
      }
      client = Client(
        'testclient',
        httpClient: FakeMatrixApi(),
        database: await getDatabase(),
      );
      room = Room(id: RoomId('!localpart:server.abc'), client: client);
      user1 = User(
        UserId('@alice:example.com'),
        membership: 'join',
        displayName: 'Alice M',
        avatarUrl: 'mxc://bla',
        room: room,
      );
      user2 = User(
        UserId('@bob:example.com'),
        membership: 'join',
        displayName: 'Bob',
        avatarUrl: 'mxc://bla',
        room: room,
      );
      room.setState(user1);
      room.setState(user2);
      await client.checkHomeserver(
        Uri.parse('https://fakeserver.notexisting'),
        checkWellKnown: false,
      );
      await client.login(
        LoginType.mLoginPassword,
        identifier: AuthenticationUserIdentifier(user: 'test'),
        password: '1234',
      );
      await client.abortSync();
    });
    tearDown(() async {
      await client.logout();
    });
    test('create', () async {
      expect(user1.powerLevel, 0);
      expect(user1.stateKey, '@alice:example.com');
      expect(user1.id, '@alice:example.com');
      expect(user1.membership, Membership.join);
      expect(user1.avatarUrl.toString(), 'mxc://bla');
      expect(user1.displayName, 'Alice M');
    });
    test('Create from json', () async {
      const id = '@alice:server.abc';
      const membership = Membership.join;
      const displayName = 'Alice';
      const avatarUrl = '';

      final jsonObj = {
        'content': {
          'membership': 'join',
          'avatar_url': avatarUrl,
          'displayname': displayName,
        },
        'type': 'm.room.member',
        'event_id': '143273582443PhrSn:example.org',
        'room_id': '!636q39766251:example.com',
        'sender': id,
        'origin_server_ts': 1432735824653,
        'unsigned': {'age': 1234},
        'state_key': id,
      };

      final user = Event.fromJson(jsonObj, room).asUser;

      expect(user.id, id);
      expect(user.membership, membership);
      expect(user.displayName, displayName);
      expect(user.avatarUrl.toString(), avatarUrl);
      expect(user.calcDisplayname(), displayName);
    });

    test('calcDisplayname', () async {
      final user1 = User(UserId('@alice:example.com'), room: room);
      final user2 = User(UserId('@SuperAlice:example.com'), room: room);
      final user3 = User(UserId('@alice_mep:example.com'), room: room);
      expect(user1.calcDisplayname(), 'Alice');
      expect(user2.calcDisplayname(), 'SuperAlice');
      expect(user3.calcDisplayname(), 'Alice Mep');
      expect(user3.calcDisplayname(formatLocalpart: false), 'alice_mep');
      expect(
        user3.calcDisplayname(mxidLocalPartFallback: false),
        'Unknown user',
      );
    });
    test('kick', () async {
      await user1.kick();
    });
    test('ban', () async {
      await user1.ban();
    });
    test('unban', () async {
      await user1.unban();
    });
    test('setPower', () async {
      await user1.setPower(50);
    });
    test('startDirectChat', () async {
      FakeMatrixApi.client = user1.room.client;
      await user1.startDirectChat(waitForSync: false);
    });
    test('getPresence', () async {
      await client.handleSync(
        SyncUpdate.fromJson({
          'next_batch': 'fake',
          'presence': {
            'events': [
              {
                'sender': '@alice:example.com',
                'type': 'm.presence',
                'content': {'presence': 'online'},
              },
            ],
          },
        }),
      );
      expect(
        (await user1.fetchCurrentPresence()).presence,
        PresenceType.online,
      );
    });
    test('canBan', () async {
      expect(user1.canBan, false);
    });
    test('canKick', () async {
      expect(user1.canKick, false);
    });
    test('canChangePowerLevel', () async {
      expect(user1.canChangeUserPowerLevel, false);
    });
    test('mention', () async {
      User rename(User user, String displayName) {
        final renamed = User(
          user.id,
          membership: 'join',
          displayName: displayName,
          avatarUrl: 'mxc://bla',
          room: room,
        );
        room.setState(renamed);
        return renamed;
      }

      expect(user1.mention, '@[Alice M]');
      expect(user2.mention, '@Bob');
      user1 = rename(user1, '[Alice M]');
      expect(user1.mention, '@alice:example.com');
      user1 = rename(user1, 'Alice:M');
      expect(user1.mention, '@alice:example.com');
      user1 = rename(user1, 'Alice M');
      user2 = rename(user2, 'Alice M');
      expect(user1.mention, '@[Alice M]#1745');
      user1 = rename(user1, 'Bob');
      user2 = rename(user2, 'Bob');
      expect(user1.mention, '@Bob#1745');
      user1 = rename(user1, 'Alice M');
    });
    test('mentionFragments', () async {
      expect(user1.mentionFragments, {'@[Alice M]', '@[Alice M]#1745'});
      expect(user2.mentionFragments, {'@Bob', '@Bob#1542'});
    });
    test(
      'fetched members keep their prev_content name in the database',
      () async {
        FakeMatrixApi
                .currentApi!
                .api['GET']!['/client/v3/rooms/${Uri.encodeComponent(room.id)}/members'] =
            (_) => {
              'chunk': [
                {
                  'type': EventTypes.RoomMember,
                  'content': {'membership': 'leave'},
                  'sender': '@carol:example.com',
                  'state_key': '@carol:example.com',
                  'event_id': '\$carol_leave',
                  'origin_server_ts': 1,
                  'unsigned': {
                    'prev_content': {
                      'membership': 'invite',
                      'displayname': 'Carol C',
                    },
                  },
                },
              ],
            };

        await room.requestParticipants(Membership.values, true, true);
        final loaded = await client.database.getUser(
          UserId('@carol:example.com'),
          room,
        );

        expect(loaded?.displayName, 'Carol C');
      },
    );
  });
}
