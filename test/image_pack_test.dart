// SPDX-FileCopyrightText: 2019-Present, 2021 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/matrix.dart';
import 'package:test/test.dart';

import 'fake_client.dart';

void main() {
  group('Image Pack', () {
    late Client client;
    late Room room;
    late Room room2;

    test('setupClient', () async {
      client = await getClient();
      room = Room(id: RoomId('!1234:fakeServer.notExisting'), client: client);
      room2 = Room(id: RoomId('!abcd:fakeServer.notExisting'), client: client);
      room.setState(
        Event(
          type: 'm.room.power_levels',
          content: {},
          room: room,
          stateKey: '',
          senderId: client.userID!,
          eventId: EventId('\$fakeid1:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      room.setState(
        Event(
          type: 'm.room.member',
          content: {'membership': 'join'},
          room: room,
          stateKey: client.userID,
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid2:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      room2.setState(
        Event(
          type: 'm.room.power_levels',
          content: {},
          room: room2,
          stateKey: '',
          senderId: client.userID!,
          eventId: EventId('\$fakeid3:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      room2.setState(
        Event(
          type: 'm.room.member',
          content: {'membership': 'join'},
          room: room2,
          stateKey: client.userID,
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid4:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      client.rooms.add(room);
      client.rooms.add(room2);
    });

    test('Single room', () async {
      room.setState(
        Event(
          type: EventTypes.RoomImagePack,
          content: {
            'images': {
              'room_plain': {'url': 'mxc://room_plain'},
            },
          },
          room: room,
          stateKey: '',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid5:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      final packs = room.getImagePacks();
      expect(packs.length, 1);
      expect(packs['room']?.images.length, 1);
      expect(
        packs['room']?.images['room_plain']?.url.toString(),
        'mxc://room_plain',
      );
      var packsFlat = room.getImagePacksFlat();
      expect(packsFlat, {
        'room': {'room_plain': 'mxc://room_plain'},
      });
      room.setState(
        Event(
          type: EventTypes.RoomImagePack,
          content: {
            'images': {
              'emote': {
                'url': 'mxc://emote',
                'usage': ['emoticon'],
              },
              'sticker': {
                'url': 'mxc://sticker',
                'usage': ['sticker'],
              },
            },
          },
          room: room,
          stateKey: '',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid6:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      packsFlat = room.getImagePacksFlat(ImagePackUsage.emoticon);
      expect(packsFlat, {
        'room': {'emote': 'mxc://emote'},
      });
      packsFlat = room.getImagePacksFlat(ImagePackUsage.sticker);
      expect(packsFlat, {
        'room': {'sticker': 'mxc://sticker'},
      });
      room.setState(
        Event(
          type: EventTypes.RoomImagePack,
          content: {
            'images': {
              'emote': {'url': 'mxc://emote'},
              'sticker': {'url': 'mxc://sticker'},
            },
            'pack': {
              'usage': ['emoticon'],
            },
          },
          room: room,
          stateKey: '',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid7:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      packsFlat = room.getImagePacksFlat(ImagePackUsage.emoticon);
      expect(packsFlat, {
        'room': {'emote': 'mxc://emote', 'sticker': 'mxc://sticker'},
      });
      packsFlat = room.getImagePacksFlat(ImagePackUsage.sticker);
      expect(packsFlat, {});

      room.setState(
        Event(
          type: EventTypes.RoomImagePack,
          content: {
            'images': {
              'fox': {'url': 'mxc://fox'},
            },
            'pack': {
              'usage': ['emoticon'],
            },
          },
          room: room,
          stateKey: 'fox',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid8:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      packsFlat = room.getImagePacksFlat(ImagePackUsage.emoticon);
      expect(packsFlat, {
        'room': {'emote': 'mxc://emote', 'sticker': 'mxc://sticker'},
        'fox': {'fox': 'mxc://fox'},
      });
    });

    test('user pack', () async {
      client.accountData['im.ponies.user_emotes'] = BasicEvent.fromJson({
        'type': 'im.ponies.user_emotes',
        'content': {
          'images': {
            'user': {'url': 'mxc://user'},
          },
        },
      });
      final packsFlat = room.getImagePacksFlat(ImagePackUsage.emoticon);
      expect(packsFlat, {
        'room': {'emote': 'mxc://emote', 'sticker': 'mxc://sticker'},
        'fox': {'fox': 'mxc://fox'},
        'user': {'user': 'mxc://user'},
      });
    });

    test('other rooms', () async {
      room2.setState(
        Event(
          type: EventTypes.RoomImagePack,
          content: {
            'images': {
              'other_room_emote': {'url': 'mxc://other_room_emote'},
            },
            'pack': {
              'usage': ['emoticon'],
            },
          },
          room: room2,
          stateKey: '',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid9:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      client.accountData[EventTypes.UserImagePackRooms] = BasicEvent.fromJson({
        'type': EventTypes.UserImagePackRooms,
        'content': {
          'rooms': {
            '!abcd:fakeServer.notExisting': {'': {}},
          },
        },
      });
      var packsFlat = room.getImagePacksFlat(ImagePackUsage.emoticon);
      expect(packsFlat, {
        'room': {'emote': 'mxc://emote', 'sticker': 'mxc://sticker'},
        'fox': {'fox': 'mxc://fox'},
        'user': {'user': 'mxc://user'},
        'empty-chat-abcdfakeservernotexisting': {
          'other_room_emote': 'mxc://other_room_emote',
        },
      });
      room2.setState(
        Event(
          type: EventTypes.RoomImagePack,
          content: {
            'images': {
              'other_fox': {'url': 'mxc://other_fox'},
            },
            'pack': {
              'usage': ['emoticon'],
            },
          },
          room: room2,
          stateKey: 'fox',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid10:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      client.accountData[EventTypes.UserImagePackRooms] = BasicEvent.fromJson({
        'type': EventTypes.UserImagePackRooms,
        'content': {
          'rooms': {
            '!abcd:fakeServer.notExisting': {'': {}, 'fox': {}},
          },
        },
      });
      packsFlat = room.getImagePacksFlat(ImagePackUsage.emoticon);
      expect(packsFlat, {
        'room': {'emote': 'mxc://emote', 'sticker': 'mxc://sticker'},
        'fox': {'fox': 'mxc://fox'},
        'user': {'user': 'mxc://user'},
        'empty-chat-abcdfakeservernotexisting': {
          'other_room_emote': 'mxc://other_room_emote',
        },
        'empty-chat-fox-abcdfakeservernotexisting': {
          'other_fox': 'mxc://other_fox',
        },
      });
    });

    test('image packs by state key', () async {
      room.setState(
        Event(
          type: 'im.ponies.room_emotes',
          content: {
            'images': {
              'legacy': {'url': 'mxc://legacy'},
            },
          },
          room: room,
          stateKey: 'legacy',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid11:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      room.setState(
        Event(
          type: 'im.ponies.room_emotes',
          content: {
            'images': {
              'outdated': {'url': 'mxc://outdated'},
            },
          },
          room: room,
          stateKey: 'fox',
          senderId: UserId('@fakeuser:fakeServer.notExisting'),
          eventId: EventId('\$fakeid12:fakeServer.notExisting'),
          originServerTs: DateTime.now(),
        ),
      );
      expect(room.imagePackStateKeys, ['', 'fox', 'legacy']);
      expect(
        room.getImagePackByStateKey('legacy')?.images['legacy']?.url,
        Uri.parse('mxc://legacy'),
      );
      // the stable event wins over the unstable one
      expect(room.getImagePackByStateKey('fox')?.images.keys, ['fox']);
      expect(room.getImagePackByStateKey('unknown'), null);

      final pack = room.getImagePackByStateKey('legacy')!;
      FakeMatrixApi.calledEndpoints.clear();
      await room.setImagePack(pack, stateKey: 'legacy');
      expect(
        FakeMatrixApi.calledEndpoints.keys,
        contains(
          '/client/v3/rooms/!1234%3AfakeServer.notExisting/state/m.room.image_pack/legacy',
        ),
      );
    });

    test('dispose client', () async {
      await client.dispose(closeDatabase: true);
    });
  });
}
