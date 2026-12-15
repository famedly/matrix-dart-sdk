// SPDX-FileCopyrightText: 2019-Present, 2022 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:matrix/matrix.dart';
import 'package:test/test.dart';

import 'fake_client.dart';

void main() async {
  group('Timeline', () {
    Logs().level = Level.error;

    final insertList = <int>[];

    late Client client;

    setUp(() async {
      client = await getClient(
        sendTimelineEventTimeout: const Duration(seconds: 5),
      );

      await client.abortSync();
      insertList.clear();
    });

    tearDown(() async => client.dispose().onError((e, s) {}));

    test('get archive', () async {
      final archive = await client.loadArchiveWithTimeline();

      expect(archive.length, 2);
      expect(archive[0].room.id, '!5345234234:example.com');
      expect(archive[0].room.membership, Membership.leave);
      expect(archive[0].room.name, 'The room name');
      expect(archive[0].room.roomAccountData.length, 1);
      expect(archive[1].room.id, '!5345234235:example.com');
      expect(archive[1].room.membership, Membership.leave);
      expect(archive[1].room.name, 'The room name 2');
      // m.room.encryption sits in the timeline, not the state block.
      expect(archive[1].room.encrypted, true);
    });

    test(
      'archived lastEvent when the event it depends on is deleted',
      () async {
        const statusType = 'com.example.task.status';
        const roomId = '!preview:example.com';
        client.roomPreviewLastEvents.add(statusType);
        client.roomPreviewDependentRelationshipTypes.add(statusType);
        final leave =
            FakeMatrixApi.archiveSyncResponse['rooms']['leave']
                as Map<String, dynamic>;
        addTearDown(() => leave.remove(roomId));
        leave[roomId] = {
          'timeline': {
            'events': [
              {
                'content': {},
                'type': 'com.example.task',
                'event_id': r'$task',
                'sender': '@example:example.org',
                'origin_server_ts': 1,
                'unsigned': {
                  'redacted_because': {
                    'content': {'redacts': r'$task'},
                    'type': EventTypes.Redaction,
                    'event_id': r'$redaction',
                    'sender': '@example:example.org',
                    'origin_server_ts': 3,
                  },
                },
              },
              {
                'content': {
                  'status': 'done',
                  'm.relates_to': {
                    'rel_type': statusType,
                    'event_id': r'$task',
                  },
                },
                'type': statusType,
                'event_id': r'$status',
                'sender': '@example:example.org',
                'origin_server_ts': 2,
              },
            ],
          },
        };

        final archive = await client.loadArchiveWithTimeline();
        final archived = archive.firstWhere((a) => a.room.id == roomId);

        expect(archived.room.lastEvent?.eventId, r'$status');
        expect(archived.room.lastEvent?.redacted, isTrue);
        expect(
          archived.timeline.events
              .firstWhere((e) => e.eventId == r'$status')
              .redacted,
          isFalse,
        );
      },
    );

    test('request history', () async {
      final archive = await client.loadArchiveWithTimeline();

      final timeline = archive.first.timeline;

      expect(timeline.events.length, 2);
      expect(timeline.events[0].eventId, '1532735824654:example.org');
      expect(timeline.events[1].eventId, '1532735824650:example.org');
      expect(archive.first.room.prev_batch, 't_1234a');
      expect(timeline.chunk.prevBatch, 't_1234a');

      await timeline.requestHistory();

      expect(timeline.events.length, 6);
      expect(timeline.events[0].eventId, '1532735824654:example.org');
      expect(timeline.events[1].eventId, '1532735824650:example.org');
      expect(timeline.events[2].eventId, '1432735824656:example.org');
      expect(timeline.events[3].eventId, '1432735824655:example.org');
      expect(timeline.events[4].eventId, '1432735824654:example.org');
      expect(timeline.events[5].eventId, '1432735824653:example.org');
    });

    test('expect database to be empty', () async {
      final archive = await client.loadArchiveWithTimeline();
      final archiveRoom = archive.first;

      final eventsFromStore = await client.database.getEventList(
        archiveRoom.room,
        start: 0,
        limit: Room.defaultHistoryCount,
      );
      expect(eventsFromStore.isEmpty, true);
    });

    test('discard room from archives when membership change', () async {
      await client.loadArchiveWithTimeline();
      await client.handleSync(
        SyncUpdate(
          nextBatch: 't_456',
          rooms: RoomsUpdate(
            invite: {'!5345234235:example.com': InvitedRoomUpdate()},
          ),
        ),
      );
    });

    test('logout', () async {
      await client.logout();
    });
  });
}
