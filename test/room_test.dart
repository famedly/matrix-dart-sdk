// SPDX-FileCopyrightText: 2019, 2020 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' show BaseClient, BaseRequest, StreamedResponse;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show Database, OpenDatabaseOptions, databaseFactoryFfi;
import 'package:test/test.dart';

import 'fake_client.dart';

Future<void> updateLastEvent(Event event) {
  if (event.room.client.getRoomById(event.room.id) == null) {
    event.room.client.rooms.add(event.room);
  }
  return event.room.client.handleSync(
    SyncUpdate(
      rooms: RoomsUpdate(
        join: {
          event.room.id: JoinedRoomUpdate(
            timeline: TimelineUpdate(events: [event]),
          ),
        },
      ),
      nextBatch: '',
    ),
  );
}

/// Answers uploads itself, as the fake API can't take binary bodies.
class _BinaryUploadClient extends BaseClient {
  _BinaryUploadClient(this._fakeApi);

  final BaseClient _fakeApi;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    if (!request.url.path.endsWith('/upload')) return _fakeApi.send(request);
    final body = utf8.encode('{"content_uri": "mxc://example.com/encrypted"}');
    return StreamedResponse(Stream.value(body), 200);
  }
}

void main() {
  late Client matrix;
  late Room room;

  /// All Tests related to the Event
  group('Room', () {
    Logs().level = Level.error;
    test('Login', () async {
      matrix = await getClient(
        sendTimelineEventTimeout: const Duration(seconds: 10),
      );
      await matrix.abortSync();
    });

    test('Create from json', () async {
      const id = RoomId('!localpart:server.abc');
      const membership = Membership.join;
      const notificationCount = 2;
      const highlightCount = 1;
      final heroes = [
        '@alice:matrix.org',
        '@bob:example.com',
        '@charley:example.org',
      ];

      room = Room(
        client: matrix,
        id: id,
        membership: membership,
        highlightCount: highlightCount,
        notificationCount: notificationCount,
        prev_batch: '',
        summary: RoomSummary.fromJson({
          'm.joined_member_count': 2,
          'm.invited_member_count': 2,
          'm.heroes': heroes,
        }),
        roomAccountData: {
          'com.test.foo': BasicEvent(
            type: 'com.test.foo',
            content: {'foo': 'bar'},
          ),
          'm.fully_read': BasicEvent(
            type: 'm.fully_read',
            content: {'event_id': '\$event_id:example.com'},
          ),
        },
      );

      room.setState(
        Event(
          content: {'room_version': '11'},
          eventId: EventId('\$143273582443PhrSn:example.org'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1432735824653),
          senderId: UserId('@example:example.org'),
          type: 'm.room.create',
          unsigned: {'age': 1234},
          stateKey: '',
          room: room,
        ),
      );
      room.setState(
        Event(
          room: room,
          eventId: EventId('143273582443PhrSn:example.org'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1432735824653),
          senderId: UserId('@example:example.org'),
          type: 'm.room.join_rules',
          unsigned: {'age': 1234},
          content: {'join_rule': 'public'},
          stateKey: '',
        ),
      );
      room.setState(
        Event(
          room: room,
          eventId: EventId('143273582443PhrSnY:example.org'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1432735824653),
          senderId: matrix.userID!,
          type: 'm.room.member',
          unsigned: {'age': 1234},
          content: {'membership': 'join', 'displayname': 'YOU'},
          stateKey: matrix.userID,
        ),
      );
      room.setState(
        Event(
          room: room,
          eventId: EventId('143273582443PhrSnA:example.org'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1432735824653),
          senderId: UserId('@alice:matrix.org'),
          type: 'm.room.member',
          unsigned: {'age': 1234},
          content: {'membership': 'join', 'displayname': 'Alice Margatroid'},
          stateKey: '@alice:matrix.org',
        ),
      );
      room.setState(
        Event(
          room: room,
          eventId: EventId('143273582443PhrSnB:example.org'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1432735824653),
          senderId: UserId('@bob:example.com'),
          type: 'm.room.member',
          unsigned: {'age': 1234},
          content: {'membership': 'invite', 'displayname': 'Bob'},
          stateKey: '@bob:example.com',
        ),
      );
      room.setState(
        Event(
          room: room,
          eventId: EventId('143273582443PhrSnC:example.org'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1432735824653),
          senderId: UserId('@charley:example.org'),
          type: 'm.room.member',
          unsigned: {'age': 1234},
          content: {'membership': 'invite', 'displayname': 'Charley'},
          stateKey: '@charley:example.org',
        ),
      );
      room.setState(
        Event(
          room: room,
          eventId: EventId('143273582443PhrSnF:example.org'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1432735824653),
          senderId: UserId('@example:example.org'),
          type: 'io.element.functional_members',
          content: {
            'service_members': ['@charley:example.org'],
          },
          stateKey: '',
        ),
      );

      final heroUsers = await room.loadHeroUsers();
      expect(heroUsers.length, 2);

      expect(room.id, id);
      expect(room.membership, membership);
      expect(room.notificationCount, notificationCount);
      expect(room.highlightCount, highlightCount);
      expect(room.summary.mJoinedMemberCount, notificationCount);
      expect(room.summary.mInvitedMemberCount, 2);
      expect(room.summary.mHeroes, heroes);
      expect(
        room.getLocalizedDisplayname(),
        'Group with Alice Margatroid, Bob',
      );
      expect(
        room.getState('m.room.join_rules')?.content['join_rule'],
        'public',
      );
      expect(room.roomAccountData['com.test.foo']?.content['foo'], 'bar');
      expect(room.fullyRead, '\$event_id:example.com');

      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.canonical_alias',
          room: room,
          eventId: EventId('123'),
          content: {'alias': '#testalias:example.com'},
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.getLocalizedDisplayname(), 'testalias');
      expect(room.canonicalAlias, '#testalias:example.com');

      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.name',
          room: room,
          eventId: EventId('123'),
          content: {'name': 'testname'},
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.getLocalizedDisplayname(), 'testname');

      expect(room.topic, '');
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.topic',
          room: room,
          eventId: EventId('123'),
          content: {'topic': 'testtopic'},
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.topic, 'testtopic');

      expect(room.avatar, null);
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.avatar',
          room: room,
          eventId: EventId('123'),
          content: {'url': 'mxc://testurl'},
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.avatar.toString(), 'mxc://testurl');

      expect(room.pinnedEventIds, <String>[]);
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.pinned_events',
          room: room,
          eventId: EventId('123'),
          content: {
            'pinned': ['1234'],
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.pinnedEventIds.first, '1234');
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.message',
          room: room,
          eventId: EventId('12345'),
          originServerTs: DateTime.now(),
          content: {'msgtype': 'm.text', 'body': 'abc'},
        ),
      );
      expect(room.lastEvent?.eventId, '12345');
      expect(room.lastEvent?.body, 'abc');
      expect(room.latestEventReceivedTime, room.lastEvent?.originServerTs);
    });

    test('lastEvent is set properly', () async {
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.message',
          room: room,
          eventId: EventId('0'),
          originServerTs: DateTime.now(),
          content: {'msgtype': 'm.text', 'body': 'meow'},
        ),
      );
      expect(room.lastEvent?.body, 'meow');
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('1'),
          originServerTs: DateTime.now(),
          content: {'msgtype': 'm.text', 'body': 'cd'},
        ),
      );
      expect(room.hasNewMessages, true);
      expect(room.isUnreadOrInvited, true);
      room.notificationCount = room.highlightCount = 0;
      expect(room.isUnreadOrInvited, false);
      expect(room.lastEvent?.body, 'cd');
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('2'),
          originServerTs: DateTime.now(),
          content: {'msgtype': 'm.text', 'body': 'cdc'},
        ),
      );
      expect(room.lastEvent?.body, 'cdc');
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('3'),
          originServerTs: DateTime.now(),
          content: {
            'm.new_content': {'msgtype': 'm.text', 'body': 'test ok'},
            'm.relates_to': {'rel_type': 'm.replace', 'event_id': '1'},
            'msgtype': 'm.text',
            'body': '* test ok',
          },
        ),
      );
      expect(room.lastEvent?.body, 'cdc'); // because we edited the "cd" message

      // update even when status is sending
      // https://github.com/famedly/matrix-dart-sdk/pull/1852#issuecomment-2173019450
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('4'),
          originServerTs: DateTime.now(),
          content: {
            'msgtype': 'm.text',
            'body': 'edited cdc',
            'm.new_content': {'msgtype': 'm.text', 'body': 'edited cdc'},
            'm.relates_to': {'rel_type': 'm.replace', 'event_id': '2'},
          },
          unsigned: {
            messageSendingStatusKey: EventStatus.sending.intValue,
            'transaction_id': 'messageID',
          },
          status: EventStatus.sending,
        ),
      );
      expect(room.lastEvent?.body, 'edited cdc');

      // change because sent
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('5'),
          originServerTs: DateTime.now(),
          content: {
            'msgtype': 'm.text',
            'body': 'edited cdc just because',
            'm.new_content': {
              'msgtype': 'm.text',
              'body': 'edited cdc just because',
            },
            'm.relates_to': {'rel_type': 'm.replace', 'event_id': '2'},
          },
          unsigned: {
            messageSendingStatusKey: EventStatus.sent.intValue,
            'transaction_id': 'messageID',
          },
          status: EventStatus.sent,
        ),
      );
      expect(room.lastEvent?.body, 'edited cdc just because');
      expect(room.lastEvent?.status, EventStatus.sent);
      expect(room.lastEvent?.eventId, '5');

      // Status update on edits working?
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('6'),
          unsigned: {
            'transaction_id': '4',
            messageSendingStatusKey: EventStatus.sent.intValue,
          },
          originServerTs: DateTime.now(),
          content: {
            'msgtype': 'm.text',
            'body': 'edited cdc is back!',
            'm.new_content': {
              'msgtype': 'm.text',
              'body': 'edited cdc is back!',
            },
            'm.relates_to': {'rel_type': 'm.replace', 'event_id': '2'},
          },
          stateKey: '',
          status: EventStatus.sent,
        ),
      );
      expect(room.lastEvent?.eventId, '6');
      expect(room.lastEvent?.body, 'edited cdc is back!');
      expect(room.lastEvent?.status, EventStatus.sent);

      // Are reactions coming through?
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: EventTypes.Reaction,
          room: room,
          eventId: EventId('lastEvent_reactions_dont_matter'),
          originServerTs: DateTime.now(),
          content: {
            'm.relates_to': {
              'rel_type': RelationshipTypes.reaction,
              'event_id': '1234',
              'key': ':-)',
            },
          },
        ),
      );
      expect(room.lastEvent?.eventId, '6');
      expect(room.lastEvent?.body, 'edited cdc is back!');
      expect(room.lastEvent?.status, EventStatus.sent);
    });

    test(
      'MatrixRTC member leave does not overwrite call reject lastEvent',
      () async {
        final rejectEvent = Event(
          senderId: UserId('@callee:example.com'),
          type: EventTypes.CallReject,
          room: room,
          eventId: EventId('call-reject'),
          originServerTs: DateTime.now(),
          content: {'call_id': '', 'application': 'm.call.audio'},
        );
        await updateLastEvent(rejectEvent);
        expect(room.lastEvent?.eventId, 'call-reject');

        await updateLastEvent(
          Event(
            senderId: UserId('@caller:example.com'),
            type: EventTypes.GroupCallMember,
            room: room,
            eventId: EventId('caller-left-call'),
            originServerTs: rejectEvent.originServerTs.add(
              const Duration(seconds: 1),
            ),
            content: {'memberships': []},
            unsigned: {
              'prev_content': {
                'memberships': [
                  {
                    'call_id': '',
                    'application': 'm.call.audio',
                    'scope': 'm.room',
                  },
                ],
              },
            },
            stateKey: '@caller:example.com',
          ),
        );

        expect(room.lastEvent?.eventId, 'call-reject');
      },
    );

    test('lastEvent when edited and deleted', () async {
      await room.client.handleSync(
        SyncUpdate(
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    Event(
                      content: {
                        'body': 'A',
                        'm.mentions': {},
                        'msgtype': 'm.text',
                      },
                      type: 'm.room.message',
                      eventId: EventId('testLastEventBeforeEdit'),
                      senderId: UserId('@test:example.com'),
                      originServerTs: DateTime.now(),
                      room: room,
                    ),
                  ],
                ),
              ),
            },
          ),
          nextBatch: '',
        ),
      );
      expect(room.lastEvent?.eventId, 'testLastEventBeforeEdit');
      expect(room.lastEvent?.body, 'A');

      await room.client.handleSync(
        SyncUpdate(
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    Event(
                      content: {
                        'body': ' * A-edited',
                        'm.mentions': {},
                        'm.new_content': {
                          'body': 'A-edited',
                          'm.mentions': {},
                          'msgtype': 'm.text',
                        },
                        'm.relates_to': {
                          'event_id': 'testLastEventBeforeEdit',
                          'rel_type': 'm.replace',
                        },
                        'msgtype': 'm.text',
                      },
                      type: 'm.room.message',
                      eventId: EventId('testLastEventAfterEdit'),
                      senderId: UserId('@test:example.com'),
                      originServerTs: DateTime.now(),
                      room: room,
                    ),
                  ],
                ),
              ),
            },
          ),
          nextBatch: '',
        ),
      );
      expect(room.lastEvent?.eventId, 'testLastEventAfterEdit');
      expect(room.lastEvent?.body, ' * A-edited');

      await room.client.handleSync(
        SyncUpdate(
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    Event(
                      content: {'redacts': 'testLastEventBeforeEdit'},
                      type: 'm.room.redaction',
                      eventId: EventId('testLastEventAfterEditAndDelete'),
                      senderId: UserId('@test:example.com'),
                      originServerTs: DateTime.now(),
                      room: room,
                    ),
                  ],
                ),
              ),
            },
          ),
          nextBatch: '',
        ),
      );
      // We do not delete the last edited event. Manually set the last event to original redacted event.
      expect(room.lastEvent?.eventId, 'testLastEventBeforeEdit');
      expect(room.lastEvent?.body, 'Redacted');
    });

    test('lastEvent when the event it depends on is deleted', () async {
      const statusType = 'com.example.task.status';
      final room = Room(id: RoomId('!preview:example.com'), client: matrix);
      addTearDown(() => matrix.rooms.remove(room));
      matrix.roomPreviewLastEvents.add(statusType);
      addTearDown(() => matrix.roomPreviewLastEvents.remove(statusType));

      Event status(String id) => Event(
        senderId: UserId('@test:example.com'),
        type: statusType,
        room: room,
        eventId: EventId(id),
        originServerTs: DateTime.now(),
        content: {
          'status': 'done',
          'm.relates_to': {'rel_type': statusType, 'event_id': 'task'},
        },
      );
      Event redaction(String id) => Event(
        senderId: UserId('@test:example.com'),
        type: EventTypes.Redaction,
        room: room,
        eventId: EventId('redaction-$id'),
        originServerTs: DateTime.now(),
        content: {'redacts': id},
      );

      await updateLastEvent(status('status1'));
      await updateLastEvent(redaction('task'));
      expect(room.lastEvent?.eventId, 'status1');
      expect(room.lastEvent?.redacted, isFalse);

      matrix.roomPreviewDependentRelationshipTypes.add(statusType);
      addTearDown(
        () => matrix.roomPreviewDependentRelationshipTypes.remove(statusType),
      );

      final status2 = status('status2');
      await updateLastEvent(status2);
      await updateLastEvent(redaction('other'));
      expect(room.lastEvent?.redacted, isFalse);

      await updateLastEvent(redaction('task'));
      expect(room.lastEvent?.eventId, 'status2');
      expect(room.lastEvent?.redacted, isTrue);
      // The timeline shares the instance and must keep the status event.
      expect(status2.redacted, isFalse);
      expect(status2.content['status'], 'done');
    });

    test('lastEvent when reply parent edited', () async {
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('5'),
          originServerTs: DateTime.now(),
          content: {'msgtype': 'm.text', 'body': 'A'},
        ),
      );
      expect(room.lastEvent?.body, 'A');

      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('6'),
          originServerTs: DateTime.now(),
          content: {
            'msgtype': 'm.text',
            'body': 'B',
            'm.relates_to': {'rel_type': 'm.in_reply_to', 'event_id': '5'},
          },
        ),
      );
      expect(room.lastEvent?.body, 'B');
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('7'),
          originServerTs: DateTime.now(),
          content: {
            'msgtype': 'm.text',
            'body': 'edited A',
            'm.new_content': {'msgtype': 'm.text', 'body': 'edited A'},
            'm.relates_to': {'rel_type': 'm.replace', 'event_id': '5'},
          },
        ),
      );
      expect(room.lastEvent?.body, 'B');
    });

    test('lastEvent with deleted message', () async {
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('8'),
          originServerTs: DateTime.now(),
          content: {'msgtype': 'm.text', 'body': 'AA'},
          stateKey: '',
        ),
      );
      expect(room.lastEvent?.body, 'AA');

      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('9'),
          originServerTs: DateTime.now(),
          content: {
            'msgtype': 'm.text',
            'body': 'B',
            'm.relates_to': {'rel_type': 'm.in_reply_to', 'event_id': '8'},
          },
          stateKey: '',
        ),
      );
      expect(room.lastEvent?.body, 'B');

      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('10'),
          originServerTs: DateTime.now(),
          content: {
            'type': 'm.room.redaction',
            'content': {'reason': 'test'},
            'sender': '@test:example.com',
            'redacts': '9',
            'event_id': '10',
            'origin_server_ts': DateTime.now().millisecondsSinceEpoch,
          },
          stateKey: '',
        ),
      );
      expect(room.lastEvent?.eventId, '10');
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('11'),
          originServerTs: DateTime.now(),
          content: {'msgtype': 'm.text', 'body': 'BB'},
          stateKey: '',
        ),
      );
      expect(room.lastEvent?.body, 'BB');
      await updateLastEvent(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.encrypted',
          room: room,
          eventId: EventId('12'),
          originServerTs: DateTime.now(),
          content: {
            'm.new_content': {'msgtype': 'm.text', 'body': 'BBB'},
            'm.relates_to': {'rel_type': 'm.replace', 'event_id': '11'},
            'msgtype': 'm.text',
            'body': '* BBB',
          },
          stateKey: '',
        ),
      );
      expect(room.lastEvent?.body, '* BBB');
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.name',
          room: room,
          eventId: EventId('12'),
          originServerTs: DateTime.now(),
          content: {'body': 'brainfarts'},
          stateKey: '',
        ),
      );
      expect(room.lastEvent?.body, '* BBB');
    });

    test('sendReadMarker', () async {
      await room.setReadMarker(EventId('§1234:fakeServer.notExisting'));
    });

    test('requestParticipants', () async {
      final oldParticipants = room.getParticipants();
      expect(oldParticipants.length, 4);
      room.summary.mJoinedMemberCount = 5;
      final fetchedParticipants = await room.requestParticipants(
        const [Membership.join, Membership.invite, Membership.knock],
        true,
        true,
      );
      final newParticipants = room.getParticipants();
      expect(oldParticipants.length < newParticipants.length, true);
      expect(fetchedParticipants.length, newParticipants.length);
      room.summary.mJoinedMemberCount = 3;
      expect(room.participantListComplete, true);

      // Make sure we fetch participants even if sdk assumes participant list
      // is complete:
      FakeMatrixApi.calledEndpoints.clear();
      await room.getUserDeviceKeys();
      expect(
        FakeMatrixApi.calledEndpoints.containsKey(
          '/client/v3/rooms/!localpart%3Aserver.abc/members',
        ),
        true,
      );

      room.summary.mJoinedMemberCount = null;
      expect(room.participantListComplete, false);
    });

    test('calcEncryptionHealthState', () async {
      expect(
        await room.calcEncryptionHealthState(),
        EncryptionHealthState.unverifiedDevices,
      );
    }, tags: 'olm');

    test('getEventByID', () async {
      final event = await room.getEventById(EventId('1234'));
      expect(event?.eventId, '143273582443PhrSn:example.org');
    });

    test('setName', () async {
      final eventId = await room.setName('Testname');
      expect(eventId, '42');
    });

    test('setDescription', () async {
      final eventId = await room.setDescription('Testname');
      expect(eventId, '42');
    });

    test('kick', () async {
      await room.kick(UserId('Testname'));
    });

    test('ban', () async {
      await room.ban(UserId('Testname'));
    });

    test('unban', () async {
      await room.unban(UserId('Testname'));
    });

    test('PowerLevels', () async {
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123'),
          content: {
            'ban': 50,
            'events': {'m.room.name': 100, 'm.room.power_levels': 100},
            'events_default': 0,
            'invite': 50,
            'kick': 50,
            'notifications': {'room': 20},
            'redact': 50,
            'state_default': 50,
            'users': {'@test:fakeServer.notExisting': 100},
            'users_default': 10,
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.ownPowerLevel.level, 100);
      expect(room.getPowerLevelByUserId(matrix.userID!), room.ownPowerLevel);
      expect(
        room.getPowerLevelByUserId(UserId('@nouser:example.com')).level,
        10,
      );
      expect(room.ownPowerLevel.level, 100);
      expect(room.canBan, true);
      expect(room.canInvite, true);
      expect(room.canKick, true);
      expect(room.canRedact, true);
      expect(room.canSendDefaultMessages, true);
      expect(room.canChangePowerLevel, true);
      expect(room.canSendEvent('m.room.name'), true);
      expect(room.canSendEvent('m.room.power_levels'), true);
      expect(room.canSendEvent('m.room.member'), true);
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123'),
          content: {
            'ban': 50,
            'events': {
              'm.room.name': 'lannaForcedMeToTestThis',
              'm.room.power_levels': 100,
            },
            'events_default': 0,
            'invite': 50,
            'kick': 50,
            'notifications': {'room': 20},
            'redact': 50,
            'state_default': 60,
            'users': {'@test:fakeServer.notExisting': 100},
            'users_default': 10,
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.powerForChangingStateEvent('m.room.name').level, 60);
      expect(room.powerForChangingStateEvent('m.room.power_levels').level, 100);
      expect(room.powerForChangingStateEvent('m.room.nonExisting').level, 60);

      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123abc'),
          content: {
            'ban': 50,
            'events': {'m.room.name': 0, 'm.room.power_levels': 100},
            'events_default': 0,
            'invite': 50,
            'kick': 50,
            'notifications': {'room': 20},
            'redact': 50,
            'state_default': 50,
            'users': {},
            'users_default': 0,
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.ownPowerLevel.level, 0);
      expect(room.canBan, false);
      expect(room.canInvite, false);
      expect(room.canKick, false);
      expect(room.canRedact, false);
      expect(room.canSendDefaultMessages, true);
      expect(room.canChangePowerLevel, false);
      expect(room.canChangeStateEvent('m.room.name'), true);
      expect(room.canChangeStateEvent('m.room.power_levels'), false);
      expect(room.canChangeStateEvent('m.room.member'), false);
      expect(room.canSendEvent('m.room.message'), true);
      final resp = await room.setPower(
        UserId('@test:fakeServer.notExisting'),
        0,
      );
      expect(resp, '42');

      // Creator has max power level from room version 12 on:
      expect(room.creatorUserIds.contains('@example:example.org'), true);
      expect(
        room.getPowerLevelByUserId(UserId('@example:example.org')).level,
        0,
      );
      expect(room.roomVersion, '11');
      room.states[EventTypes.RoomCreate]!['']!.content['room_version'] = '12';
      expect(room.roomVersion, '12');
      expect(
        room.getPowerLevelByUserId(UserId('@example:example.org')).level,
        9007199254740991,
      );
    });

    test('invite', () async {
      final inviteCompleter = Completer();
      room
          .invite(UserId('@testuser:example.com'), waitForSync: true)
          .then(inviteCompleter.complete);
      await Future.delayed(const Duration(seconds: 1));
      expect(inviteCompleter.isCompleted, false);
      await room.client.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      roomId: room.id,
                      type: EventTypes.RoomMember,
                      content: {'membership': 'invite'},
                      senderId: room.client.userID!,
                      stateKey: '@testuser:example.com',
                      eventId: EventId('\$abcdfake'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await inviteCompleter.future.timeout(const Duration(seconds: 1));
      expect(inviteCompleter.isCompleted, true);
    });

    test('join and leave wait for sync', () async {
      final room = Room(id: RoomId('!localpart:example.com'), client: matrix);
      Future<void> expectWaitsForSync(
        Future<void> action,
        RoomsUpdate rooms,
      ) async {
        var done = false;
        unawaited(action.then((_) => done = true));
        await Future.delayed(const Duration(milliseconds: 100));
        expect(done, isFalse);
        await matrix.handleSync(SyncUpdate(nextBatch: '', rooms: rooms));
        await Future.delayed(Duration.zero);
        matrix.onSyncStatus.add(const SyncStatusUpdate(SyncStatus.finished));
        await action.timeout(const Duration(seconds: 1));
      }

      await expectWaitsForSync(
        room.leave(waitForSync: true),
        RoomsUpdate(leave: {room.id: LeftRoomUpdate()}),
      );
      await expectWaitsForSync(
        room.join(waitForSync: true),
        RoomsUpdate(join: {room.id: JoinedRoomUpdate()}),
      );
    });

    test('setPower', () async {
      final powerLevelMap = room
          .getState(EventTypes.RoomPowerLevels, '')!
          .content
          .copy();

      // Request to fake api does not update anything:
      await room.setPower(UserId('@bob:fakeServer.notExisting'), 100);

      // Original power level map has not changed:
      expect(
        powerLevelMap,
        room.getState(EventTypes.RoomPowerLevels, '')!.content.copy(),
      );
    });

    test('getParticipants', () async {
      var userList = room.getParticipants();
      // includes @testuser:example.com invited in the invite test
      expect(userList.length, 6);
      // add new user
      room.setState(
        Event(
          senderId: UserId('@alice:test.abc'),
          type: 'm.room.member',
          room: room,
          eventId: EventId('12345'),
          originServerTs: DateTime.now(),
          content: {'displayname': 'alice'},
          stateKey: '@alice:test.abc',
        ),
      );
      userList = room.getParticipants();
      expect(userList.length, 7);
      expect(userList[6].displayName, 'alice');
    });

    test('addToDirectChat', () async {
      await room.addToDirectChat(UserId('Testname'));
    });

    test('isDirectChat', () async {
      // Room !726s6s6q:example.com is in m.direct with @bob:example.com
      final dmRoom = matrix.getRoomById(RoomId('!726s6s6q:example.com'));
      expect(dmRoom, isNotNull);
      expect(dmRoom!.isDirectChat, true);
      expect(dmRoom.directChatMatrixID, '@bob:example.com');

      // Room !calls:example.com is NOT in m.direct
      final nonDmRoom = matrix.getRoomById(RoomId('!calls:example.com'));
      expect(nonDmRoom, isNotNull);
      expect(nonDmRoom!.isDirectChat, false);
      expect(nonDmRoom.directChatMatrixID, isNull);

      // Simulate m.direct update via sync - add nonDmRoom as direct chat
      await matrix.handleSync(
        SyncUpdate.fromJson(
          jsonDecode('''
          {
            "next_batch": "sync_dc1",
            "account_data": {
              "events": [{
                "type": "m.direct",
                "content": {"@alice:example.com": ["!calls:example.com"]}
              }]
            }
          }
        '''),
        ),
      );
      expect(nonDmRoom.isDirectChat, true);
      expect(nonDmRoom.directChatMatrixID, '@alice:example.com');

      // Simulate m.direct update - remove room from direct chats
      await matrix.handleSync(
        SyncUpdate.fromJson(
          jsonDecode('''
          {
            "next_batch": "sync_dc2",
            "account_data": {
              "events": [{
                "type": "m.direct",
                "content": {}
              }]
            }
          }
        '''),
        ),
      );
      expect(nonDmRoom.isDirectChat, false);
      expect(nonDmRoom.directChatMatrixID, isNull);
    });

    test('partial DM keeps hero avatar in sync', () async {
      final dmRoom = matrix.getRoomById(RoomId('!726s6s6q:example.com'))!;
      expect(dmRoom.partial, true);
      const bobId = UserId('@bob:example.com');

      // Restore m.direct after earlier tests may have cleared it.
      await matrix.handleSync(
        SyncUpdate.fromJson(
          jsonDecode('''
          {
            "next_batch": "sync_restore_dm",
            "account_data": {
              "events": [{
                "type": "m.direct",
                "content": {"@bob:example.com": ["!726s6s6q:example.com"]}
              }]
            }
          }
        '''),
        ),
      );
      expect(dmRoom.directChatMatrixID, bobId);

      // Hero already loaded in memory (room list) with an old avatar.
      dmRoom.setState(
        Event(
          senderId: bobId,
          type: EventTypes.RoomMember,
          room: dmRoom,
          eventId: EventId('\$bob_old_avatar'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(1000),
          content: {
            'membership': 'join',
            'displayname': 'Bob',
            'avatar_url': 'mxc://example.com/old',
          },
          stateKey: bobId,
        ),
      );
      expect(dmRoom.avatar.toString(), 'mxc://example.com/old');

      // Avatar change arrives via sync while the room stays partial.
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'sync_bob_avatar',
          rooms: RoomsUpdate(
            join: {
              dmRoom.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: EventTypes.RoomMember,
                      senderId: bobId,
                      eventId: EventId('\$bob_new_avatar'),
                      originServerTs: DateTime.fromMillisecondsSinceEpoch(2000),
                      stateKey: bobId,
                      content: {
                        'membership': 'join',
                        'displayname': 'Bob',
                        'avatar_url': 'mxc://example.com/new',
                      },
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      expect(dmRoom.partial, true);
      expect(
        dmRoom.getState(EventTypes.RoomMember, bobId)?.content['avatar_url'],
        'mxc://example.com/new',
      );
      expect(dmRoom.avatar.toString(), 'mxc://example.com/new');

      // Members not already in memory must still be skipped while partial.
      const unknownId = UserId('@unknown:example.com');
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'sync_unknown_member',
          rooms: RoomsUpdate(
            join: {
              dmRoom.id: JoinedRoomUpdate(
                state: [
                  MatrixEvent(
                    type: EventTypes.RoomMember,
                    senderId: unknownId,
                    eventId: EventId('\$unknown_join'),
                    originServerTs: DateTime.fromMillisecondsSinceEpoch(3000),
                    stateKey: unknownId,
                    content: {
                      'membership': 'join',
                      'displayname': 'Unknown',
                      'avatar_url': 'mxc://example.com/unknown',
                    },
                  ),
                ],
              ),
            },
          ),
        ),
      );
      expect(dmRoom.getState(EventTypes.RoomMember, unknownId), isNull);

      // Stale in-memory hero + newer DB row: requestUser must prefer DB.
      dmRoom.setState(
        Event(
          senderId: bobId,
          type: EventTypes.RoomMember,
          room: dmRoom,
          eventId: EventId('\$bob_stale_memory'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(4000),
          content: {
            'membership': 'join',
            'displayname': 'Bob',
            'avatar_url': 'mxc://example.com/stale',
          },
          stateKey: bobId,
        ),
      );
      await matrix.database.storeEventUpdate(
        dmRoom.id,
        Event(
          senderId: bobId,
          type: EventTypes.RoomMember,
          room: dmRoom,
          eventId: EventId('\$bob_db_fresh'),
          originServerTs: DateTime.fromMillisecondsSinceEpoch(5000),
          content: {
            'membership': 'join',
            'displayname': 'Bob',
            'avatar_url': 'mxc://example.com/from_db',
          },
          stateKey: bobId,
        ),
        EventUpdateType.state,
        matrix,
      );

      final refreshed = await dmRoom.requestUser(
        bobId,
        requestState: false,
        requestProfile: false,
      );
      expect(refreshed?.avatarUrl.toString(), 'mxc://example.com/from_db');
      expect(dmRoom.avatar.toString(), 'mxc://example.com/from_db');
    });

    test('partial requestUser does not loop on leave prev_content', () async {
      final dmRoom = matrix.getRoomById(RoomId('!726s6s6q:example.com'))!;
      expect(dmRoom.partial, true);
      const leftId = UserId('@left:example.com');

      final leftMember = Event(
        senderId: leftId,
        type: EventTypes.RoomMember,
        room: dmRoom,
        eventId: EventId('\$left_member'),
        originServerTs: DateTime.fromMillisecondsSinceEpoch(6000),
        content: {'membership': 'leave'},
        unsigned: {
          'prev_content': {
            'membership': 'join',
            'displayname': 'Left User',
            'avatar_url': 'mxc://example.com/left',
          },
        },
        stateKey: leftId,
      );

      // Memory and DB both have the leave member with profile only in prev_content.
      dmRoom.setState(leftMember);
      await matrix.database.storeEventUpdate(
        dmRoom.id,
        leftMember,
        EventUpdateType.state,
        matrix,
      );

      final called = <String>[];
      // ignore: deprecated_member_use_from_same_package
      final subscription = dmRoom.onUpdate.stream.listen(called.add);

      final first = await dmRoom.requestUser(
        leftId,
        requestState: false,
        requestProfile: false,
      );
      expect(first?.displayName, 'Left User');
      expect(first?.avatarUrl.toString(), 'mxc://example.com/left');

      await Future.delayed(Duration(milliseconds: 1));
      final updatesAfterFirst = called.length;

      final second = await dmRoom.requestUser(
        leftId,
        requestState: false,
        requestProfile: false,
      );
      expect(second?.displayName, 'Left User');
      expect(second?.avatarUrl.toString(), 'mxc://example.com/left');

      await Future.delayed(Duration(milliseconds: 1));
      expect(
        called.length,
        updatesAfterFirst,
        reason:
            'requestUser must not re-emit onUpdate when leave profile lives in prev_content',
      );

      await subscription.cancel();
    });

    test('getTimeline', () async {
      final timeline = await room.getTimeline();
      expect(timeline.events.length, 20);
    });

    test('Refresh last event', () async {
      expect(room.lastEvent?.eventId, '12');
      final lastEventUpdate = room.client.onSync.stream.firstWhere(
        (u) => u.nextBatch.isEmpty,
      );
      await room.client.handleSync(
        SyncUpdate(
          nextBatch: 'abcd',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(events: [], limited: true),
              ),
            },
          ),
        ),
      );
      await lastEventUpdate;
      expect(room.lastEvent?.eventId, '3143273582443PhrSn:example.org');
    });

    test(
      'Refresh last events together without waiting for a slow room',
      () async {
        const refreshedIds = [
          RoomId('!a:example.com'),
          RoomId('!b:example.com'),
        ];
        const slowId = RoomId('!slow:example.com');
        const failingId = RoomId('!fail:example.com');
        const leftWhileFetchingId = RoomId('!left:example.com');
        final slowResponse = Completer<void>();
        final filter = Uri.encodeQueryComponent(
          jsonEncode(
            StateFilter(types: matrix.roomPreviewLastEvents.toList()).toJson(),
          ),
        );
        for (final id in [...refreshedIds, slowId, leftWhileFetchingId]) {
          FakeMatrixApi
                  .currentApi!
                  .api['GET']!['/client/v3/rooms/${Uri.encodeComponent(id)}/messages?dir=b&limit=1&filter=$filter'] =
              (_) async {
                if (id == slowId) await slowResponse.future;
                if (id == leftWhileFetchingId) {
                  unawaited(
                    matrix.database.transaction(() async {
                      // Outlasts the 250 ms window, so the store waits for it.
                      await Future.delayed(const Duration(milliseconds: 400));
                      await matrix.handleSync(
                        SyncUpdate(
                          nextBatch: 'leave',
                          rooms: RoomsUpdate(leave: {id: LeftRoomUpdate()}),
                        ),
                      );
                    }),
                  );
                }
                return {
                  'start': 's',
                  'chunk': [
                    {
                      'content': {'body': 'last in $id', 'msgtype': 'm.text'},
                      'type': 'm.room.message',
                      'event_id': '\$last$id',
                      'room_id': id,
                      'sender': '@example:example.org',
                      'origin_server_ts': 1432735824653,
                    },
                  ],
                };
              };
        }
        final fakeSync = matrix.onSync.stream.firstWhere(
          (u) => u.nextBatch.isEmpty,
        );

        await matrix.handleSync(
          SyncUpdate(
            nextBatch: 'abcde',
            rooms: RoomsUpdate(
              join: {
                for (final id in [
                  ...refreshedIds,
                  slowId,
                  failingId,
                  leftWhileFetchingId,
                ])
                  id: JoinedRoomUpdate(
                    timeline: TimelineUpdate(events: [], limited: true),
                  ),
              },
            ),
          ),
        );

        expect((await fakeSync).rooms?.join?.keys, refreshedIds);
        for (final id in refreshedIds) {
          expect(matrix.getRoomById(id)?.lastEvent?.eventId, '\$last$id');
        }
        expect(
          matrix.getRoomById(failingId)?.lastEvent?.type,
          EventTypes.refreshingLastEvent,
        );
        expect(matrix.getRoomById(leftWhileFetchingId), isNull);

        expect(
          matrix.getRoomById(slowId)?.lastEvent?.type,
          EventTypes.refreshingLastEvent,
        );
        final slowFakeSync = matrix.onSync.stream.firstWhere(
          (u) => u.nextBatch.isEmpty,
        );
        slowResponse.complete();
        expect((await slowFakeSync).rooms?.join?.keys, [slowId]);
        expect(matrix.getRoomById(slowId)?.lastEvent?.eventId, '\$last$slowId');
      },
    );

    test('isFederated', () {
      expect(room.isFederated, true);
      room.setState(
        StrippedStateEvent(
          type: EventTypes.RoomCreate,
          content: {'m.federate': false},
          senderId: room.client.userID!,
          stateKey: '',
        ),
      );
      expect(room.isFederated, false);
    });

    test('getUserByMXID', () async {
      final called = <String>[];
      final called2 = <String>[];
      // ignore: deprecated_member_use_from_same_package
      final subscription = room.onUpdate.stream.listen(called.add);
      final subscription2 = room.client.onRoomState.stream.listen((i) {
        called2.add(i.roomId);
      });

      FakeMatrixApi.calledEndpoints.clear();
      final user = await room.requestUser(UserId('@getme:example.com'));
      expect(FakeMatrixApi.calledEndpoints.keys, [
        '/client/v3/rooms/!localpart%3Aserver.abc/state/m.room.member/%40getme%3Aexample.com',
      ]);
      expect(user?.stateKey, '@getme:example.com');
      expect(user?.calcDisplayname(), 'You got me');
      expect(user?.membership, Membership.knock);

      // Yield for the onUpdate
      await Future.delayed(Duration(milliseconds: 1));
      expect(called.length, 1);
      expect(called2.length, 1);

      FakeMatrixApi.calledEndpoints.clear();
      final user2 = await room.requestUser(UserId('@getmeprofile:example.com'));
      expect(FakeMatrixApi.calledEndpoints.keys, [
        '/client/v3/rooms/!localpart%3Aserver.abc/state/m.room.member/%40getmeprofile%3Aexample.com',
        '/client/v3/profile/%40getmeprofile%3Aexample.com',
      ]);
      expect(user2?.stateKey, '@getmeprofile:example.com');
      expect(user2?.calcDisplayname(), 'You got me (profile)');
      expect(user2?.membership, Membership.leave);

      // Yield for the onUpdate
      await Future.delayed(Duration(milliseconds: 1));
      expect(called.length, 2);
      expect(called2.length, 2);

      FakeMatrixApi.calledEndpoints.clear();
      final userAgain = await room.requestUser(UserId('@getme:example.com'));
      expect(FakeMatrixApi.calledEndpoints.keys, []);
      expect(userAgain?.stateKey, '@getme:example.com');
      expect(userAgain?.calcDisplayname(), 'You got me');
      expect(userAgain?.membership, Membership.knock);

      // Yield for the onUpdate
      await Future.delayed(Duration(milliseconds: 1));
      expect(called.length, 2, reason: 'onUpdate should not have been called.');
      expect(
        called2.length,
        2,
        reason: 'onRoomState should not have been called.',
      );

      FakeMatrixApi.calledEndpoints.clear();
      final user3 = await room.requestUser(UserId('@getmeempty:example.com'));
      expect(FakeMatrixApi.calledEndpoints.keys, [
        '/client/v3/rooms/!localpart%3Aserver.abc/state/m.room.member/%40getmeempty%3Aexample.com',
        '/client/v3/profile/%40getmeempty%3Aexample.com',
      ]);
      expect(user3?.stateKey, '@getmeempty:example.com');
      expect(user3?.calcDisplayname(), 'You got me (empty)');
      expect(user3?.membership, Membership.leave);

      // Yield for the onUpdate
      await Future.delayed(Duration(milliseconds: 1));
      expect(called.length, 3);
      expect(called2.length, 3);

      await subscription.cancel();
      await subscription2.cancel();
    });

    test('setAvatar', () async {
      final testFile = MatrixFile(bytes: Uint8List(0), name: 'file.jpeg');
      final dynamic resp = await room.setAvatar(testFile);
      expect(resp, 'YUwRidLecu:example.com');
    });

    test('sendEvent', () async {
      final dynamic resp = await room.sendEvent({
        'msgtype': 'm.text',
        'body': 'hello world',
      }, txid: 'testtxid');
      expect(resp?.startsWith('\$event'), true);
    });

    test('sendEvent', () async {
      FakeMatrixApi.calledEndpoints.clear();
      final dynamic resp = await room.sendTextEvent(
        'Hello world',
        txid: 'testtxid',
      );
      expect(resp?.startsWith('\$event'), true);
      final entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      final content = json.decode(entry.value.first);
      expect(content, {'body': 'Hello world', 'msgtype': 'm.text'});
    });

    test('sendEvent with room mention', () async {
      FakeMatrixApi.calledEndpoints.clear();
      final resp = await room.sendTextEvent(
        'Hello world @room',
        txid: 'testtxid',
        addMentions: true,
      );
      expect(resp?.startsWith('\$event'), true);
      final entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      final content = json.decode(entry.value.first);
      expect(content['m.mentions'], {'room': true});
    });

    test('sendEvent with user mention', () async {
      FakeMatrixApi.calledEndpoints.clear();
      final resp = await room.sendTextEvent(
        'Hello world @[Alice Margatroid] @bob:invalid~server',
        addMentions: true,
        txid: 'testtxid',
      );
      expect(resp?.startsWith('\$event'), true);
      final entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      final content = json.decode(entry.value.first);
      expect(content['m.mentions'], {
        'user_ids': ['@alice:matrix.org'],
      });
    });

    test('send edit', () async {
      FakeMatrixApi.calledEndpoints.clear();
      final dynamic resp = await room.sendTextEvent(
        'Hello world',
        txid: 'testtxid',
        editEventId: EventId('\$otherEvent'),
      );
      expect(resp?.startsWith('\$event'), true);
      final entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      final content = json.decode(entry.value.first);
      expect(content, {
        'body': '* Hello world',
        'msgtype': 'm.text',
        'm.new_content': {'body': 'Hello world', 'msgtype': 'm.text'},
        'm.relates_to': {'event_id': '\$otherEvent', 'rel_type': 'm.replace'},
      });
    });

    test('send reply', () async {
      var event = Event.fromJson({
        'event_id': '\$replyEvent',
        'content': {'body': 'Blah', 'msgtype': 'm.text'},
        'type': 'm.room.message',
        'sender': '@alice:example.org',
      }, room);
      FakeMatrixApi.calledEndpoints.clear();
      var resp = await room.sendTextEvent(
        'Hello world',
        txid: 'testtxid',
        inReplyTo: event,
      );
      expect(resp?.startsWith('\$event'), true);
      var entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      var content = json.decode(entry.value.first);
      expect(content, {
        'body': '> <@alice:example.org> Blah\n\nHello world',
        'msgtype': 'm.text',
        'm.mentions': {
          'user_ids': ['@alice:example.org'],
        },
        'format': 'org.matrix.custom.html',
        'formatted_body':
            '<mx-reply><blockquote><a href="https://matrix.to/#/!localpart:server.abc/\$replyEvent">In reply to</a> <a href="https://matrix.to/#/@alice:example.org">@alice:example.org</a><br>Blah</blockquote></mx-reply>Hello world',
        'm.relates_to': {
          'm.in_reply_to': {'event_id': '\$replyEvent'},
        },
      });

      event = Event.fromJson({
        'event_id': '\$replyEvent',
        'content': {'body': '<b>Blah</b>\nbeep', 'msgtype': 'm.text'},
        'type': 'm.room.message',
        'sender': '@alice:example.org',
      }, room);
      FakeMatrixApi.calledEndpoints.clear();
      resp = await room.sendTextEvent(
        'Hello world\nfox',
        txid: 'testtxid',
        inReplyTo: event,
      );
      expect(resp?.startsWith('\$event'), true);
      entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      content = json.decode(entry.value.first);
      expect(content, {
        'body':
            '> <@alice:example.org> <b>Blah</b>\n> beep\n\nHello world\nfox',
        'msgtype': 'm.text',
        'm.mentions': {
          'user_ids': ['@alice:example.org'],
        },
        'format': 'org.matrix.custom.html',
        'formatted_body':
            '<mx-reply><blockquote><a href="https://matrix.to/#/!localpart:server.abc/\$replyEvent">In reply to</a> <a href="https://matrix.to/#/@alice:example.org">@alice:example.org</a><br>&lt;b&gt;Blah&lt;&#47;b&gt;<br>beep</blockquote></mx-reply>Hello world<br/>fox',
        'm.relates_to': {
          'm.in_reply_to': {'event_id': '\$replyEvent'},
        },
      });

      event = Event.fromJson({
        'event_id': '\$replyEvent',
        'content': {
          'format': 'org.matrix.custom.html',
          'formatted_body': '<mx-reply>heya</mx-reply>meow',
          'body': 'plaintext meow',
          'msgtype': 'm.text',
        },
        'type': 'm.room.message',
        'sender': '@alice:example.org',
      }, room);
      FakeMatrixApi.calledEndpoints.clear();
      resp = await room.sendTextEvent(
        'Hello world',
        txid: 'testtxid',
        inReplyTo: event,
      );
      expect(resp?.startsWith('\$event'), true);
      entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      content = json.decode(entry.value.first);
      expect(content, {
        'body': '> <@alice:example.org> plaintext meow\n\nHello world',
        'msgtype': 'm.text',
        'm.mentions': {
          'user_ids': ['@alice:example.org'],
        },
        'format': 'org.matrix.custom.html',
        'formatted_body':
            '<mx-reply><blockquote><a href="https://matrix.to/#/!localpart:server.abc/\$replyEvent">In reply to</a> <a href="https://matrix.to/#/@alice:example.org">@alice:example.org</a><br>meow</blockquote></mx-reply>Hello world',
        'm.relates_to': {
          'm.in_reply_to': {'event_id': '\$replyEvent'},
        },
      });

      event = Event.fromJson({
        'event_id': '\$replyEvent',
        'content': {'body': 'Hey @room', 'msgtype': 'm.text'},
        'type': 'm.room.message',
        'sender': '@alice:example.org',
      }, room);
      FakeMatrixApi.calledEndpoints.clear();
      resp = await room.sendTextEvent(
        'Hello world',
        txid: 'testtxid',
        inReplyTo: event,
      );
      expect(resp?.startsWith('\$event'), true);
      entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      content = json.decode(entry.value.first);
      expect(content, {
        'body': '> <@alice:example.org> Hey @\u{200b}room\n\nHello world',
        'msgtype': 'm.text',
        'm.mentions': {
          'user_ids': ['@alice:example.org'],
        },
        'format': 'org.matrix.custom.html',
        'formatted_body':
            '<mx-reply><blockquote><a href="https://matrix.to/#/!localpart:server.abc/\$replyEvent">In reply to</a> <a href="https://matrix.to/#/@alice:example.org">@alice:example.org</a><br>Hey @room</blockquote></mx-reply>Hello world',
        'm.relates_to': {
          'm.in_reply_to': {'event_id': '\$replyEvent'},
        },
      });

      // Reply to a reply
      event = Event.fromJson({
        'event_id': '\$replyEvent',
        'content': {
          'body': '> <@alice:example.org> Hey\n\nHello world',
          'msgtype': 'm.text',
          'm.mentions': {
            'user_ids': ['@alice:example.org'],
          },
          'format': 'org.matrix.custom.html',
          'formatted_body':
              '<mx-reply><blockquote><a href="https://matrix.to/#/!localpart:server.abc/\$replyEvent">In reply to</a> <a href="https://matrix.to/#/@alice:example.org">@alice:example.org</a><br>Hey</blockquote></mx-reply>Hello world',
          'm.relates_to': {
            'm.in_reply_to': {'event_id': '\$replyEvent'},
          },
        },
        'type': 'm.room.message',
        'sender': '@alice:example.org',
      }, room);
      FakeMatrixApi.calledEndpoints.clear();
      resp = await room.sendTextEvent(
        'Fox',
        txid: 'testtxid',
        inReplyTo: event,
      );
      expect(resp?.startsWith('\$event'), true);
      entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      content = json.decode(entry.value.first);
      expect(content, {
        'body': '> <@alice:example.org> Hello world\n\nFox',
        'msgtype': 'm.text',
        'm.mentions': {
          'user_ids': ['@alice:example.org'],
        },
        'format': 'org.matrix.custom.html',
        'formatted_body':
            '<mx-reply><blockquote><a href="https://matrix.to/#/!localpart:server.abc/\$replyEvent">In reply to</a> <a href="https://matrix.to/#/@alice:example.org">@alice:example.org</a><br>Hello world</blockquote></mx-reply>Fox',
        'm.relates_to': {
          'm.in_reply_to': {'event_id': '\$replyEvent'},
        },
      });
    });

    test('send reaction', () async {
      FakeMatrixApi.calledEndpoints.clear();
      final dynamic resp = await room.sendReaction(
        EventId('\$otherEvent'),
        '🦊',
        txid: 'testtxid',
        shortcode: 'mep',
      );
      expect(resp?.startsWith('\$event'), true);
      final entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.reaction/'),
      );
      final content = json.decode(entry.value.first);
      expect(content, {
        'm.relates_to': {
          'event_id': '\$otherEvent',
          'rel_type': 'm.annotation',
          'key': '🦊',
        },
        'com.beeper.reaction.shortcode': 'mep',
      });
    });

    test('send location', () async {
      FakeMatrixApi.calledEndpoints.clear();

      const body = 'Middle of the ocean';
      const geoUri = 'geo:0.0,0.0';
      final ts = DateTime.now();
      final dynamic resp = await room.sendLocation(
        body,
        geoUri,
        txid: 'testtxid',
        ts: ts,
      );
      expect(resp?.startsWith('\$event'), true);

      final entry = FakeMatrixApi.calledEndpoints.entries.firstWhere(
        (p) => p.key.contains('/send/m.room.message/'),
      );
      final content = json.decode(entry.value.first);
      expect(content, {
        'msgtype': 'm.location',
        'body': body,
        'geo_uri': geoUri,
        'org.matrix.msc3488.location': {'uri': 'geo:0.0,0.0'},
        'org.matrix.msc3488.asset': {'type': 'm.self'},
        'org.matrix.msc3488.ts': ts.millisecondsSinceEpoch,
      });
    });

    test('sendFileEvent', () async {
      var testFile = MatrixFile(bytes: Uint8List(0), name: 'file.jpeg');
      final resp = await room.sendFileEvent(testFile, txid: 'testtxid');
      expect(resp.toString(), '\$event12');
      expect(
        await room.client.database.getFile(
          Uri(scheme: 'cache', host: 'file', path: 'testtxid'),
        ),
        null, // It is sent so shouldn't be in cache anymore
      );

      const txnid = 'test_send_file_txnid';
      testFile = MatrixFile(bytes: Uint8List(0), name: 'crash.jpeg');
      FakeMatrixApi
          .currentApi!
          .api['POST']!['/media/v3/upload?filename=crash.jpeg'] = {
        'errcode': 'M_UNKNOWN',
        'error': 'Boom!',
      };

      try {
        await room.sendFileEvent(testFile, txid: 'test_send_file_txnid');
      } catch (_) {}

      expect(
        await room.client.database.getFile(
          Uri(scheme: 'cache', host: 'file', path: txnid),
        ),
        testFile.bytes,
      );
    });

    group('failed file message', () {
      const sendPath =
          '/client/v3/rooms/!retry%3Aserver.abc/send/m.room.message';
      late Room room;

      setUp(() {
        room = Room(id: RoomId('!retry:server.abc'), client: matrix);
        // A retry names the thumbnail after the file.
        for (final name in ['a.jpg', 'a.jpg.thumbnail.jpg', 'thumb.jpg']) {
          FakeMatrixApi
              .currentApi!
              .api['POST']!['/media/v3/upload?filename=$name'] = (req) => {
            'content_uri': 'mxc://example.com/retry',
          };
        }
      });

      Future<Uint8List?> cached(String host, String txid) =>
          matrix.database.getFile(Uri(scheme: 'cache', host: host, path: txid));

      List<dynamic> sentBodies(String txid) => FakeMatrixApi
          .calledEndpoints['$sendPath/$txid']!
          .map((body) => json.decode(body))
          .toList();

      // Uploads work, only sending the message fails the first time.
      Future<Event> sendAndFail(
        String txid, {
        Event? inReplyTo,
        EventId? editEventId,
        int? shrinkImageMaxDimension,
        Map<String, dynamic>? extraContent,
        EventId? threadRootEventId,
        EventId? threadLastEventId,
      }) async {
        final puts = FakeMatrixApi.currentApi!.api['PUT']!;
        puts['$sendPath/$txid'] = (req) => {'errcode': 'M_UNKNOWN'};

        final eventId = await room.sendFileEvent(
          MatrixImageFile(bytes: Uint8List(10), name: 'a.jpg'),
          txid: txid,
          thumbnail: MatrixImageFile(bytes: Uint8List(3), name: 'thumb.jpg'),
          inReplyTo: inReplyTo,
          editEventId: editEventId,
          shrinkImageMaxDimension: shrinkImageMaxDimension,
          extraContent: extraContent,
          threadRootEventId: threadRootEventId,
          threadLastEventId: threadLastEventId,
        );
        expect(eventId, isNull);
        expect(await cached('file', txid), isNotNull);
        expect(await cached('thumbnail', txid), isNotNull);

        puts['$sendPath/$txid'] = (req) => {'event_id': '\$sent'};
        return (await matrix.database.getEventById(EventId(txid), room))!;
      }

      test('sendAgain sends the same message', () async {
        final dimensions = <int>[];
        matrix.customImageResizer = (arguments) async {
          dimensions.add(arguments.maxDimension);
          return MatrixImageFileResizedResponse(
            bytes: Uint8List(5),
            width: 1,
            height: 1,
          );
        };
        addTearDown(() => matrix.customImageResizer = null);
        final parent = Event(
          room: room,
          eventId: EventId('\$parent'),
          senderId: matrix.userID!,
          originServerTs: DateTime.now(),
          type: EventTypes.Message,
          content: {'msgtype': 'm.text', 'body': 'parent'},
        );
        await updateLastEvent(parent);
        addTearDown(() => matrix.rooms.remove(room));

        final failed = await sendAndFail(
          'retry',
          inReplyTo: parent,
          shrinkImageMaxDimension: 99,
          extraContent: {'com.example.extra': 1},
          threadRootEventId: EventId('\$root'),
          threadLastEventId: EventId('\$last'),
        );
        expect(failed.unsigned?['thread_last_event_id'], '\$last');
        expect(await failed.sendAgain(), '\$sent');

        final [first, second] = sentBodies('retry');
        expect(second, first);
        expect(second['m.relates_to']['event_id'], '\$root');
        expect(second['m.relates_to']['m.in_reply_to']['event_id'], '\$parent');
        expect(second['com.example.extra'], 1);
        expect(second.containsKey('unsigned'), isFalse);
        expect(dimensions, [99, 99]);
        expect(await cached('file', 'retry'), isNull);
        expect(await cached('thumbnail', 'retry'), isNull);
      });

      test('sendAgain keeps an edit', () async {
        final failed = await sendAndFail(
          'retry_edit',
          editEventId: EventId('\$original'),
        );
        await failed.sendAgain();

        final [first, second] = sentBodies('retry_edit');
        expect(second, first);
        expect(second['m.relates_to']['event_id'], '\$original');
      });

      test('cancelSend removes the cached files', () async {
        final failed = await sendAndFail('retry_cancel');
        await failed.cancelSend();

        expect(await cached('file', 'retry_cancel'), isNull);
        expect(await cached('thumbnail', 'retry_cancel'), isNull);
      });
    });

    test('sendFileEvent video with customVideoThumbnailGenerator', () async {
      // A dedicated room so the sent video events don't leak into tests
      // using the shared `room`:
      final videoRoom = Room(
        id: RoomId('!video:server.abc'),
        client: matrix,
        membership: Membership.join,
      );
      FakeMatrixApi
              .currentApi!
              .api['PUT']!['/client/v3/rooms/!video%3Aserver.abc/send/m.room.message/testtxid'] =
          (req) => {'event_id': '\$event${FakeMatrixApi.eventCounter++}'};
      FakeMatrixApi
          .currentApi!
          .api['POST']!['/media/v3/upload?filename=file.mp4'] = (req) => {
        'content_uri': 'mxc://example.com/videoTestMxcUri',
      };
      FakeMatrixApi
              .currentApi!
              .api['POST']!['/media/v3/upload?filename=file.mp4.thumbnail.jpg'] =
          (req) => {'content_uri': 'mxc://example.com/videoThumbMxcUri'};
      MatrixVideoThumbnailArguments? receivedArguments;
      matrix.customVideoThumbnailGenerator = (arguments) async {
        receivedArguments = arguments;
        return MatrixVideoThumbnailResponse(
          // Bigger than the video itself, must still be used:
          bytes: Uint8List(2000),
          width: 600,
          height: 400,
          mimeType: 'image/jpeg',
          blurhash: 'LEHV6nWB2yk8pyo0adR*.7kCMdnj',
          originalWidth: 1920,
          originalHeight: 1080,
          duration: 5000,
        );
      };

      final testFile = MatrixVideoFile(
        bytes: Uint8List(1000),
        name: 'file.mp4',
      );
      FakeMatrixApi.calledEndpoints.clear();
      final resp = await videoRoom.sendFileEvent(testFile, txid: 'testtxid');
      expect(resp, isNotNull);
      expect(receivedArguments?.fileName, 'file.mp4');
      expect(receivedArguments?.mimeType, 'video/mp4');
      expect(receivedArguments?.bytes, testFile.bytes);
      expect(
        await matrix.database.getFile(
          Uri(scheme: 'cache', host: 'thumbnail', path: 'testtxid'),
        ),
        null, // It is sent so shouldn't be in cache anymore
      );

      final content = json.decode(
        FakeMatrixApi.calledEndpoints.entries
            .firstWhere(
              (e) => e.key.startsWith(
                '/client/v3/rooms/!video%3Aserver.abc/send/m.room.message/testtxid',
              ),
            )
            .value
            .first,
      );
      expect(content, {
        'msgtype': 'm.video',
        'body': 'file.mp4',
        'filename': 'file.mp4',
        'url': 'mxc://example.com/videoTestMxcUri',
        'info': {
          'mimetype': 'video/mp4',
          'size': 1000,
          'w': 1920,
          'h': 1080,
          'duration': 5000,
          'thumbnail_url': 'mxc://example.com/videoThumbMxcUri',
          'thumbnail_info': {
            'mimetype': 'image/jpeg',
            'size': 2000,
            'w': 600,
            'h': 400,
            'xyz.amorgan.blurhash': 'LEHV6nWB2yk8pyo0adR*.7kCMdnj',
          },
          'xyz.amorgan.blurhash': 'LEHV6nWB2yk8pyo0adR*.7kCMdnj',
        },
      });
      matrix.customVideoThumbnailGenerator = null;
    });

    test('sendFileEvent video keeps generated thumbnail cached on '
        'failure', () async {
      final videoRoom = Room(
        id: RoomId('!video:server.abc'),
        client: matrix,
        membership: Membership.join,
      );
      final thumbnailBytes = Uint8List.fromList([1, 2, 3]);
      matrix.customVideoThumbnailGenerator = (arguments) async =>
          MatrixVideoThumbnailResponse(
            bytes: thumbnailBytes,
            width: 600,
            height: 400,
            mimeType: 'image/jpeg',
          );
      FakeMatrixApi
          .currentApi!
          .api['POST']!['/media/v3/upload?filename=crash.mp4'] = {
        'errcode': 'M_UNKNOWN',
        'error': 'Boom!',
      };

      const txnid = 'video_crash_txnid';
      final testFile = MatrixVideoFile(
        bytes: Uint8List(1000),
        name: 'crash.mp4',
      );
      try {
        await videoRoom.sendFileEvent(testFile, txid: txnid);
      } catch (_) {}

      expect(
        await matrix.database.getFile(
          Uri(scheme: 'cache', host: 'file', path: txnid),
        ),
        testFile.bytes,
      );
      expect(
        await matrix.database.getFile(
          Uri(scheme: 'cache', host: 'thumbnail', path: txnid),
        ),
        thumbnailBytes,
      );
      matrix.customVideoThumbnailGenerator = null;
    });

    test('sendFileEvent video ignores failing thumbnail generator', () async {
      final videoRoom = Room(
        id: RoomId('!video:server.abc'),
        client: matrix,
        membership: Membership.join,
      );
      FakeMatrixApi
              .currentApi!
              .api['PUT']!['/client/v3/rooms/!video%3Aserver.abc/send/m.room.message/testtxid'] =
          (req) => {'event_id': '\$event${FakeMatrixApi.eventCounter++}'};
      matrix.customVideoThumbnailGenerator = (arguments) async =>
          throw Exception('Unable to decode video');

      final testFile = MatrixVideoFile(
        bytes: Uint8List(1000),
        name: 'file.mp4',
      );
      FakeMatrixApi.calledEndpoints.clear();
      final resp = await videoRoom.sendFileEvent(testFile, txid: 'testtxid');
      expect(resp, isNotNull);

      final content = json.decode(
        FakeMatrixApi.calledEndpoints.entries
            .firstWhere(
              (e) => e.key.startsWith(
                '/client/v3/rooms/!video%3Aserver.abc/send/m.room.message/testtxid',
              ),
            )
            .value
            .first,
      );
      expect(content, {
        'msgtype': 'm.video',
        'body': 'file.mp4',
        'filename': 'file.mp4',
        'url': 'mxc://example.com/videoTestMxcUri',
        'info': {'mimetype': 'video/mp4', 'size': 1000},
      });
      matrix.customVideoThumbnailGenerator = null;
    });

    test(
      'encrypted file send reports fileSendingStatus',
      tags: 'olm',
      () async {
        final echoRoom = Room(
          id: RoomId('!encryptedecho:server.abc'),
          client: matrix,
          membership: Membership.join,
        );
        echoRoom.setState(
          Event(
            room: echoRoom,
            eventId: EventId('\$encryption'),
            senderId: matrix.userID!,
            originServerTs: DateTime.now(),
            type: EventTypes.Encryption,
            content: {'algorithm': AlgorithmTypes.megolmV1AesSha2},
            stateKey: '',
          ),
        );
        FakeMatrixApi
            .currentApi!
            .api['POST']!['/media/v3/upload?filename=fail.txt'] = (req) => {
          'errcode': 'M_UNKNOWN',
          'error': 'Boom!',
        };
        final statuses = <(EventStatus, FileSendingStatus?)>[];
        final sub = matrix.onTimelineEvent.stream
            .where((event) => event.transactionId == 'encrypted_file')
            .listen(
              (event) => statuses.add((event.status, event.fileSendingStatus)),
            );

        await expectLater(
          echoRoom.sendFileEvent(
            MatrixFile(bytes: Uint8List(0), name: 'fail.txt'),
            txid: 'encrypted_file',
          ),
          throwsA(isA<MatrixException>()),
        );
        await Future.delayed(Duration.zero);
        await sub.cancel();

        expect(statuses, [
          (EventStatus.sending, null),
          (EventStatus.sending, FileSendingStatus.encrypting),
          (EventStatus.error, FileSendingStatus.uploading),
        ]);
      },
    );

    test('encrypted file send ends as one sent event', tags: 'olm', () async {
      final encryptedRoom = matrix.getRoomById(
        RoomId('!726s6s6q:example.com'),
      )!;
      expect(encryptedRoom.encrypted, true);
      final fakeApi = matrix.httpClient as BaseClient;
      addTearDown(() => matrix.httpClient = fakeApi);
      matrix.httpClient = _BinaryUploadClient(fakeApi);
      FakeMatrixApi
              .currentApi!
              .api['PUT']!['/client/v3/rooms/!726s6s6q%3Aexample.com/send/m.room.encrypted/encrypted_sent'] =
          (req) => {'event_id': '\$encryptedsent'};
      final events = <Event>[];
      final sub = matrix.onTimelineEvent.stream
          .where((event) => event.transactionId == 'encrypted_sent')
          .listen(events.add);

      final eventId = await encryptedRoom.sendFileEvent(
        MatrixFile(bytes: Uint8List(10), name: 'secret.txt'),
        txid: 'encrypted_sent',
      );
      await Future.delayed(Duration.zero);
      await sub.cancel();

      expect(eventId, '\$encryptedsent');
      expect(events.last.status, EventStatus.sent);
      expect(events.last.eventId, eventId);
      final stored = await matrix.database.getEventById(
        eventId!,
        encryptedRoom,
      );
      expect(stored?.status, EventStatus.sent);
      expect(stored?.transactionId, 'encrypted_sent');
      expect(
        await matrix.database.getEventById(
          EventId('encrypted_sent'),
          encryptedRoom,
        ),
        isNull,
      );
    });

    test(
      'decryptRoomEvent keeps a local transaction ID',
      tags: 'olm',
      () async {
        final encryptedRoom = matrix.getRoomById(
          RoomId('!726s6s6q:example.com'),
        )!;
        final event = await matrix.encryption!.decryptRoomEvent(
          Event(
            room: encryptedRoom,
            eventId: EventId('\$undecryptable'),
            senderId: matrix.userID!,
            originServerTs: DateTime.now(),
            type: EventTypes.Encrypted,
            content: {
              'algorithm': AlgorithmTypes.megolmV1AesSha2,
              'ciphertext': 'invalid',
              'session_id': 'unknown',
            },
            transactionId: 'local',
          ),
        );
        expect(event.messageType, MessageTypes.BadEncrypted);
        expect(event.transactionId, 'local');
      },
    );

    test('pushRuleState', () async {
      expect(room.pushRuleState, PushRuleState.mentionsOnly);
      ((matrix.accountData['m.push_rules']?.content['global']
                  as Map<String, Object?>)['override']
              as List)
          .add(
            ((matrix.accountData['m.push_rules']?.content['global']
                    as Map<String, Object?>)['room']
                as List)[0],
          );
      expect(room.pushRuleState, PushRuleState.dontNotify);
    });

    test('enableEncryption', () async {
      await room.enableEncryption();
    });

    test('Enable encryption', () async {
      room.setState(
        Event(
          senderId: UserId('@alice:test.abc'),
          type: 'm.room.encryption',
          room: room,
          eventId: EventId('12345'),
          originServerTs: DateTime.now(),
          content: {
            'algorithm': AlgorithmTypes.megolmV1AesSha2,
            'rotation_period_ms': 604800000,
            'rotation_period_msgs': 100,
          },
          stateKey: '',
        ),
      );
      expect(room.encrypted, true);
      expect(room.encryptionAlgorithm, AlgorithmTypes.megolmV1AesSha2);
    });

    test('setPushRuleState', () async {
      await room.setPushRuleState(PushRuleState.notify);
      await room.setPushRuleState(PushRuleState.dontNotify);
      await room.setPushRuleState(PushRuleState.mentionsOnly);
      await room.setPushRuleState(PushRuleState.notify);
    });

    test('Test tag methods', () async {
      await room.addTag(TagType.favourite, order: 0.1);
      await room.removeTag(TagType.favourite);
      expect(room.isFavourite, false);
      room.roomAccountData['m.tag'] = BasicEvent.fromJson({
        'content': {
          'tags': {
            'm.favourite': {'order': 0.1},
            'm.wrong': {'order': 0.2},
            'm.lowpriority': {'order': 0.2},
          },
        },
        'type': 'm.tag',
      });
      expect(room.tags.length, 2);
      expect(room.tags[TagType.favourite]?.order, 0.1);
      expect(room.isFavourite, true);
      expect(room.isLowPriority, true);
      await room.setFavourite(false);
      await room.setLowPriority(false);
    });

    test('isFavourite and isLowPriority with partial or malformed m.tag', () {
      addTearDown(() => room.roomAccountData.remove('m.tag'));
      for (final (content, favourite, lowPriority) in [
        (
          {
            'tags': {'m.favourite': 'not a map', 'm.lowpriority': 42},
          },
          true,
          true,
        ),
        (
          {
            'tags': {'m.favourite': {}},
          },
          true,
          false,
        ),
        (
          {
            'tags': {'m.lowpriority': {}},
          },
          false,
          true,
        ),
        (
          {
            'tags': {'u.work': {}, 'm.wrong': {}},
          },
          false,
          false,
        ),
        (<String, Object?>{}, false, false),
        ({'tags': 'not a map'}, false, false),
        ({'tags': <String, Object?>{}}, false, false),
      ]) {
        room.roomAccountData['m.tag'] = BasicEvent(
          type: 'm.tag',
          content: content,
        );
        expect(room.isFavourite, favourite, reason: '$content');
        expect(room.isLowPriority, lowPriority, reason: '$content');
      }
    });

    test('Test marked unread room', () async {
      await room.markUnread(true);
      await room.markUnread(false);
      expect(room.markedUnread, false);
      room.roomAccountData['m.marked_unread'] = BasicEvent.fromJson({
        'content': {'unread': true},
        'type': 'm.marked_unread',
      });
      expect(room.markedUnread, true);
    });

    test('joinRules', () async {
      expect(room.canChangeJoinRules, false);
      expect(room.joinRules, JoinRules.public);
      room.setState(
        Event.fromJson({
          'content': {'join_rule': 'invite'},
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': '!jEsUZKDJdhlrceRyVU:example.org',
          'sender': '@example:example.org',
          'state_key': '',
          'type': 'm.room.join_rules',
          'unsigned': {'age': 1234},
        }, room),
      );
      expect(room.joinRules, JoinRules.invite);
      await room.setJoinRules(JoinRules.invite);
    });

    test('guestAccess', () async {
      expect(room.canChangeGuestAccess, false);
      expect(room.guestAccess, GuestAccess.forbidden);
      room.setState(
        Event.fromJson({
          'content': {'guest_access': 'can_join'},
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': '!jEsUZKDJdhlrceRyVU:example.org',
          'sender': '@example:example.org',
          'state_key': '',
          'type': 'm.room.guest_access',
          'unsigned': {'age': 1234},
        }, room),
      );
      expect(room.guestAccess, GuestAccess.canJoin);
      await room.setGuestAccess(GuestAccess.canJoin);
    });

    test('historyVisibility', () async {
      expect(room.canChangeHistoryVisibility, false);
      // spec default without a history visibility event
      expect(room.historyVisibility, HistoryVisibility.shared);
      room.setState(
        Event.fromJson({
          'content': {'history_visibility': 'shared'},
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': '!jEsUZKDJdhlrceRyVU:example.org',
          'sender': '@example:example.org',
          'state_key': '',
          'type': 'm.room.history_visibility',
          'unsigned': {'age': 1234},
        }, room),
      );
      expect(room.historyVisibility, HistoryVisibility.shared);
      await room.setHistoryVisibility(HistoryVisibility.joined);
    });

    test('setState', () async {
      // not set non-state-events
      try {
        room.setState(
          Event.fromJson({
            'content': {'history_visibility': 'shared'},
            'event_id': '\$143273582443PhrSn:example.org',
            'origin_server_ts': 1432735824653,
            'room_id': '!jEsUZKDJdhlrceRyVU:example.org',
            'sender': '@example:example.org',
            'type': 'm.custom',
            'unsigned': {'age': 1234},
          }, room),
        );
      } catch (_) {}
      expect(room.getState('m.custom') != null, false);

      // set state events
      room.setState(
        Event.fromJson({
          'content': {'history_visibility': 'shared'},
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': '!jEsUZKDJdhlrceRyVU:example.org',
          'sender': '@example:example.org',
          'state_key': '',
          'type': 'm.custom',
          'unsigned': {'age': 1234},
        }, room),
      );
      expect(room.getState('m.custom') != null, true);

      // sets messages as state events
      try {
        room.setState(
          Event.fromJson({
            'content': {'history_visibility': 'shared'},
            'event_id': '\$143273582443PhrSn:example.org',
            'origin_server_ts': 1432735824653,
            'room_id': '!jEsUZKDJdhlrceRyVU:example.org',
            'sender': '@example:example.org',
            'type': 'm.room.message',
            'unsigned': {'age': 1234},
          }, room),
        );
      } catch (_) {}
      expect(room.getState('m.room.message') == null, true);
    });

    test('Widgets', () {
      expect(room.widgets.isEmpty, true);
      room.setState(
        Event.fromJson({
          'content': {
            'creatorUserId': '@rxl881:matrix.org',
            'data': {'title': 'Bridges Dashboard', 'dateRange': '1y'},
            'id': 'grafana_@rxl881:matrix.org_1514573757015',
            'name': 'Grafana',
            'type': 'm.grafana',
            'url': 'https://matrix.org/grafana/whatever',
            'waitForIframeLoad': true,
          },
          'room_id': room.id,
          'event_id': '\$15104760642668662QICBu:matrix.org',
          'sender': '@rxl881:matrix.org',
          'state_key': 'test',
          'origin_server_ts': 1432735824653,
          'type': 'm.widget',
        }, room),
      );
      expect(room.widgets.length, 1);
      room.setState(
        Event.fromJson({
          'content': {
            'creatorUserId': '@rxl881:matrix.org',
            'data': {'title': 'Bridges Dashboard', 'dateRange': '1y'},
            'id': 'grafana_@rxl881:matrix.org_1514573757016',
            'type': 'm.grafana',
            'url': 'https://matrix.org/grafana/whatever',
            'waitForIframeLoad': true,
          },
          'room_id': room.id,
          'event_id': '\$15104760642668663QICBu:matrix.org',
          'sender': '@rxl881:matrix.org',
          'state_key': 'test2',
          'origin_server_ts': 1432735824653,
          'type': 'm.widget',
        }, room),
      );
      expect(room.widgets.length, 2);
      room.setState(
        Event.fromJson({
          'content': {
            'creatorUserId': '@rxl881:matrix.org',
            'data': {'title': 'Bridges Dashboard', 'dateRange': '1y'},
            'type': 'm.grafana',
            'waitForIframeLoad': true,
          },
          'room_id': room.id,
          'event_id': '\$15104760642668662QICBu:matrix.org',
          'sender': '@rxl881:matrix.org',
          'state_key': 'test3',
          'origin_server_ts': 1432735824655,
          'type': 'm.widget',
        }, room),
      );
      expect(room.widgets.length, 2);
    });

    test('states are read-only', () {
      expect(() => room.states['m.widget'] = {}, throwsUnsupportedError);
      expect(
        () => room.states[EventTypes.RoomCreate]!.remove(''),
        throwsUnsupportedError,
      );
      expect(room.getState(EventTypes.RoomCreate), isNotNull);
    });

    test('Spaces', () async {
      expect(room.isSpace, false);
      room.setState(
        Event.fromJson({
          'content': {'type': 'm.space'},
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': room.id,
          'sender': '@example:example.org',
          'type': 'm.room.create',
          'unsigned': {'age': 1234},
          'state_key': '',
        }, room),
      );
      expect(room.isSpace, true);

      expect(room.spaceParents.isEmpty, true);
      room.setState(
        Event.fromJson({
          'content': {
            'via': ['example.invalid'],
          },
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': room.id,
          'sender': '@example:example.org',
          'type': EventTypes.SpaceParent,
          'unsigned': {'age': 1234},
          'state_key': '!1234:example.invalid',
        }, room),
      );
      expect(room.spaceParents.length, 1);

      expect(room.spaceChildren.isEmpty, true);
      [
        Event.fromJson({
          'content': {
            'via': ['example.invalid'],
            'order': 'b',
          },
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': room.id,
          'sender': '@example:example.org',
          'type': EventTypes.SpaceChild,
          'unsigned': {'age': 1234},
          'state_key': '!b:example.invalid',
        }, room),
        Event.fromJson({
          'content': {
            'via': ['example.invalid'],
            'order': 'c',
          },
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': room.id,
          'sender': '@example:example.org',
          'type': EventTypes.SpaceChild,
          'unsigned': {'age': 1234},
          'state_key': '!c:example.invalid',
        }, room),
        Event.fromJson({
          'content': {
            'via': ['example.invalid'],
          },
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': room.id,
          'sender': '@example:example.org',
          'type': EventTypes.SpaceChild,
          'unsigned': {'age': 1234},
          'state_key': '!noorder:example.invalid',
        }, room),
        Event.fromJson({
          'content': {
            'via': ['example.invalid'],
            'order': 'a',
          },
          'event_id': '\$143273582443PhrSn:example.org',
          'origin_server_ts': 1432735824653,
          'room_id': room.id,
          'sender': '@example:example.org',
          'type': EventTypes.SpaceChild,
          'unsigned': {'age': 1234},
          'state_key': '!a:example.invalid',
        }, room),
      ].forEach(room.setState);
      expect(room.spaceChildren.length, 4);

      expect(room.spaceChildren[0].roomId, '!a:example.invalid');
      expect(room.spaceChildren[1].roomId, '!b:example.invalid');
      expect(room.spaceChildren[2].roomId, '!c:example.invalid');
      expect(room.spaceChildren[3].roomId, '!noorder:example.invalid');

      // TODO: Implement a more generic fake api
      /*await room.setSpaceChild(
        '!jEsUZKDJdhlrceRyVU:example.org',
        via: ['example.invalid'],
        order: '5',
        suggested: true,
      );
      await room.removeSpaceChild('!1234:example.invalid');*/
    });

    test('getMention', () async {
      expect(room.getMention('@invalid'), null);
      expect(room.getMention('@[Alice Margatroid]'), '@alice:matrix.org');
      expect(room.getMention('@[Alice Margatroid]#1667'), '@alice:matrix.org');
    });
    test('inviteLink', () async {
      // ensure we don't rerequest members
      room.summary.mJoinedMemberCount = 3;

      var matrixToLink = await room.matrixToInviteLink();
      expect(
        matrixToLink.toString(),
        'https://matrix.to/#/%23testalias%3Aexample.com',
      );

      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.canonical_alias',
          room: room,
          eventId: EventId('123'),
          content: {'alias': ''},
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );

      matrixToLink = await room.matrixToInviteLink();
      expect(
        matrixToLink.toString(),
        'https://matrix.to/#/!localpart%3Aserver.abc?via=fakeServer.notExisting&via=matrix.org&via=example.org',
      );
    });

    test('cancelSend because EventTooLarge in postLoaded room', () async {
      expect(room.partial, false);
      await room.sendTextEvent('older_event', txid: 'older_event');

      // check if persisted in db
      final sentEventFromDB = await matrix.database.getEventById(
        EventId('older_event'),
        room,
      );
      expect(sentEventFromDB?.eventId, 'older_event');
      Room? roomFromDB;

      roomFromDB = await matrix.database.getSingleRoom(matrix, room.id);
      expect(roomFromDB?.lastEvent?.eventId, 'older_event');

      expect(room.lastEvent?.body, 'older_event');
      // status will be error here because fakeapi
      // but enough for us to fallback after calling cancelSend below
      expect(room.lastEvent?.eventId, 'older_event');

      try {
        await room.sendTextEvent(
          txid: 'event_too_large',
          // data just bigger than maxBodySize. Fixed, so it never starts with
          // `/` (a command, nothing sent); spaces keep markdown parsing fast.
          'x ' * 30001,
        );
      } catch (e) {
        expect(e.runtimeType, EventTooLarge);
        expect(room.lastEvent?.eventId, 'event_too_large');
        expect(room.lastEvent?.status, EventStatus.error);

        roomFromDB = await matrix.database.getSingleRoom(matrix, room.id);
        expect(roomFromDB?.lastEvent?.eventId, 'event_too_large');

        // force null because except would have caught it anyway
        await room.lastEvent?.cancelSend();
      }

      // work in postLoaded room
      expect(room.lastEvent?.eventId, 'event_too_large');
      expect(
        room.lastEvent?.calcLocalizedBody(MatrixDefaultLocalizations()),
        'Cancelled sending message',
      );

      // check if persisted in db
      final lastEventFromDB = await matrix.database.getEventById(
        EventId('event_too_large'),
        room,
      );

      // null here because cancelSend removes event.
      expect(lastEventFromDB, null);

      roomFromDB = await matrix.database.getSingleRoom(matrix, room.id);

      expect(roomFromDB?.partial, true);

      expect(roomFromDB?.lastEvent?.eventId, 'event_too_large');
      expect(
        room.lastEvent?.calcLocalizedBody(MatrixDefaultLocalizations()),
        'Cancelled sending message',
      );

      roomFromDB = await matrix.database.getSingleRoom(matrix, room.id);

      await roomFromDB?.postLoad();
      expect(roomFromDB?.partial, false);

      expect(roomFromDB?.lastEvent?.eventId, 'event_too_large');
      expect(
        room.lastEvent?.calcLocalizedBody(MatrixDefaultLocalizations()),
        'Cancelled sending message',
      );
    });

    test('searchEvents', () async {
      FakeMatrixApi
              .currentApi!
              .api['GET']!['/client/v3/rooms/!localpart%3Aserver.abc/messages?from&dir=b&limit=1000&filter=%7B%22types%22%3A%5B%22m.room.message%22%2C%22m.room.encrypted%22%5D%7D'] =
          (_) => {
            'chunk': [
              {
                'content': {
                  'body': 'This is an example text message',
                  'format': 'org.matrix.custom.html',
                  'formatted_body': '<b>This is an example text message</b>',
                  'msgtype': 'm.text',
                },
                'event_id': '\$history1',
                'origin_server_ts': 1432735824653,
                'room_id': '!636q39766251:example.com',
                'sender': '@example:example.org',
                'type': 'm.room.message',
                'unsigned': {'age': 1234, 'membership': 'join'},
              },
              {
                'content': {'name': 'The room name'},
                'event_id': '\$history2',
                'origin_server_ts': 1432735824653,
                'room_id': '!636q39766251:example.com',
                'sender': '@example:example.org',
                'state_key': '',
                'type': 'm.room.name',
                'unsigned': {'age': 1234, 'membership': 'join'},
              },
              {
                'content': {
                  'body': 'Gangnam Style',
                  'info': {
                    'duration': 2140786,
                    'h': 320,
                    'mimetype': 'video/mp4',
                    'size': 1563685,
                    'thumbnail_info': {
                      'h': 300,
                      'mimetype': 'image/jpeg',
                      'size': 46144,
                      'w': 300,
                    },
                    'thumbnail_url':
                        'mxc://example.org/FHyPlCeYUSFFxlgbQYZmoEoe',
                    'w': 480,
                  },
                  'msgtype': 'm.video',
                  'url': 'mxc://example.org/a526eYUSFFxlgbQYZmo442',
                },
                'event_id': '\$history3',
                'origin_server_ts': 1432735824653,
                'room_id': '!636q39766251:example.com',
                'sender': '@example:example.org',
                'type': 'm.room.message',
                'unsigned': {'age': 1234, 'membership': 'join'},
              },
            ],
            'end': 't47409-4357353_219380_26003_2265',
            'start': 't47429-4392820_219380_26003_2265',
          };
      final searchResult = await room.searchEvents(searchFunc: (_) => true);
      expect(searchResult.events.length, 19);
      expect(searchResult.nextBatch, 't47409-4357353_219380_26003_2265');
      expect(searchResult.searchedUntil!.millisecondsSinceEpoch, 1432735824653);
      expect(
        searchResult.events.any(
          (event1) => searchResult.events.any(
            (event2) => event1 != event2 && event1.eventId == event2.eventId,
          ),
        ),
        false,
        reason: 'No events are duplicated',
      );

      FakeMatrixApi
              .currentApi!
              .api['GET']!['/client/v3/rooms/!localpart%3Aserver.abc/messages?from=t47409-4357353_219380_26003_2265&dir=b&limit=1000&filter=%7B%22types%22%3A%5B%22m.room.message%22%2C%22m.room.encrypted%22%5D%7D'] =
          (_) => {'start': 't47409-4357353_219380_26003_2265', 'chunk': []};
      final secondResult = await room.searchEvents(
        searchFunc: (_) => true,
        nextBatch: searchResult.nextBatch,
      );
      expect(secondResult.events.isEmpty, true);
      expect(secondResult.searchedUntil, null);
      expect(secondResult.nextBatch, null);
    });

    test('logout', () async {
      await matrix.logout();
    });
  });

  for (final status in [200, 403]) {
    test(
      'sendEvent releases the queue when storing HTTP $status fails',
      () async {
        final database = _SendDatabase(
          await databaseFactoryFfi.openDatabase(
            ':memory:',
            options: OpenDatabaseOptions(singleInstance: false),
          ),
        );
        await database.open();
        final client = await getClient(database: database);
        addTearDown(client.dispose);
        final room = Room(
          id: RoomId('!send:example.com'),
          client: client,
          membership: Membership.join,
        );
        client.httpClient = MockClient((request) async {
          if (request.url.pathSegments.last == 'first') {
            database.failNextTransaction = true;
            if (status == 403) {
              return http.Response(
                '{"errcode":"M_FORBIDDEN","error":"Denied"}',
                403,
              );
            }
          }
          return http.Response(r'{"event_id":"$sent"}', 200);
        });

        await expectLater(
          room.sendTextEvent('one', txid: 'first'),
          throwsA(same(database.failure)),
        );
        final second = await room
            .sendTextEvent('two', txid: 'second')
            .timeout(const Duration(seconds: 3));
        expect(second, r'$sent');
        expect(room.sendingQueue, isEmpty);
        expect(room.sendingQueueEventsByTxId, isEmpty);
      },
    );
  }
}

class _SendDatabase extends MatrixSdkDatabase {
  _SendDatabase(Database database)
    : super.buildWithoutOpen(
        'send',
        database: database,
        sqfliteFactory: databaseFactoryFfi,
      );

  var failNextTransaction = false;
  final failure = Exception('Database unavailable');

  @override
  Future<void> transaction(Future<void> Function() action) async {
    if (failNextTransaction) {
      failNextTransaction = false;
      throw failure;
    }
    await super.transaction(action);
  }
}
