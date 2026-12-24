// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:matrix/matrix.dart';
import 'package:path/path.dart';
import 'package:test/test.dart';

import 'fake_client.dart';

void main() {
  group('Event timeout tests', () {
    late Client client;
    late Room room;

    setUp(() async {
      client = await getClient(
        sendTimelineEventTimeout: const Duration(seconds: 5),
        databasePath: join(Directory.current.path, 'test.sqlite'),
      );
      room = Room(
        id: RoomId('!1234:example.com'),
        client: client,
        roomAccountData: {},
      );
      client.rooms.add(room);
    });

    tearDown(() async {
      await client.logout();
      await client.dispose(closeDatabase: true);
    });

    test('a timed out event keeps its transaction ID', () async {
      Event event(EventStatus status, DateTime originServerTs) => Event(
        room: room,
        status: status,
        eventId: EventId('timedout'),
        transactionId: 'timedout',
        senderId: client.userID!,
        originServerTs: originServerTs,
        type: EventTypes.Message,
        content: {'msgtype': 'm.text', 'body': 'test'},
      );
      // The timeout is only checked once the room has a last event.
      room.lastEvent = event(EventStatus.synced, DateTime.now());

      event(
        EventStatus.sending,
        DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await Future.delayed(const Duration(seconds: 1));

      final stored = await client.database.getEventById(
        EventId('timedout'),
        room,
      );
      expect(stored?.status, EventStatus.error);
      expect(stored?.transactionId, 'timedout');
      expect(stored?.unsigned, anyOf(isNull, isEmpty));
    });

    test(
      'a queued event stored by an older version does not time out',
      () async {
        room.lastEvent = Event(
          room: room,
          eventId: EventId('last'),
          senderId: client.userID!,
          originServerTs: DateTime.now(),
          type: EventTypes.Message,
          content: {},
        );
        room.sendingQueueEventsByTxId.add('queued');

        Event.fromJson({
          'event_id': 'queued',
          'sender': client.userID,
          'origin_server_ts': 0,
          'type': EventTypes.Message,
          'content': {'msgtype': 'm.text', 'body': 'test'},
          'unsigned': {
            'transaction_id': 'queued',
            messageSendingStatusKey: EventStatus.sending.intValue,
          },
        }, room);
        await Future.delayed(const Duration(seconds: 1));

        // Timing out would have stored the event as failed.
        expect(
          await client.database.getEventById(EventId('queued'), room),
          isNull,
        );
        room.sendingQueueEventsByTxId.remove('queued');
      },
    );

    test('a slow file send never shows as failed', () async {
      room.lastEvent = Event(
        room: room,
        eventId: EventId('last'),
        senderId: client.userID!,
        originServerTs: DateTime.now(),
        type: EventTypes.Message,
        content: {},
      );
      client.customVideoThumbnailGenerator = (arguments) async {
        await Future.delayed(
          client.sendTimelineEventTimeout + const Duration(seconds: 1),
        );
        return null;
      };
      FakeMatrixApi
          .currentApi!
          .api['POST']!['/media/v3/upload?filename=slow.mp4'] = (req) => {
        'content_uri': 'mxc://example.com/slow',
      };
      FakeMatrixApi
              .currentApi!
              .api['PUT']!['/client/v3/rooms/!1234%3Aexample.com/send/m.room.message/slowfile'] =
          (req) => {'event_id': '\$slowfile'};
      final statuses = <EventStatus>[];
      final sub = client.onTimelineEvent.stream.listen(
        (event) => statuses.add(event.status),
      );

      await room.sendFileEvent(
        MatrixVideoFile(bytes: Uint8List(10), name: 'slow.mp4'),
        txid: 'slowfile',
      );
      await Future.delayed(const Duration(seconds: 1));
      await sub.cancel();

      expect(statuses, isNot(contains(EventStatus.error)));
      expect(statuses.last, EventStatus.sent);
      expect(room.sendingQueueEventsByTxId, isEmpty);
    });

    test('Event constructor correctly checks timeout from originServerTs', () async {
      final completer = Completer();
      room.sendingQueue.add(completer); // to block the events from being sent

      EventId? eventId;
      // we don't await this because the actual sending will only be done after
      // `sendingQueue` is unblocked.
      // but the fake sync will be called with this event in sending state right away
      unawaited(
        room.sendTextEvent('test', txid: '1234').then((value) {
          eventId = value == null ? null : EventId(value);
        }),
      );

      // do the timeout
      final timeout = Duration(
        seconds: client.sendTimelineEventTimeout.inSeconds + 2,
      );
      await Future.delayed(timeout);

      // this will trigger the check in the Event constructor to see if the
      // event is in error state (and call fake sync with updated error status)
      await client.oneShotSync();
      var timeline = await room.getTimeline();
      expect(timeline.events.length, 1);
      expect(timeline.events.first.status, EventStatus.sending);

      // fake sync would have been triggered by now (if there was one), which shouldn't happen
      await client.oneShotSync();
      timeline = await room.getTimeline();
      expect(timeline.events.length, 1);
      expect(timeline.events.first.status, EventStatus.sending);

      // now we unblock the sending queue and this will make `sendTextEvent`
      // actually send the event and the fake sync that's used to update the
      // event status to sent
      completer.complete();
      room.sendingQueue.remove(completer);
      await FakeMatrixApi.firstWhere(
        (a) => a.startsWith(
          '/client/v3/rooms/!1234%3Aexample.com/send/m.room.message/1234',
        ),
      );
      await Future.delayed(const Duration(seconds: 1));
      expect(eventId, isNotNull);

      // now the event should be in sent state after the fake sync is called
      await client.oneShotSync();
      timeline = await room.getTimeline();
      expect(timeline.events.length, 1);
      expect(timeline.events.first.status, EventStatus.sent);

      // simulate the event being synced from server
      await client.handleSync(
        SyncUpdate(
          nextBatch: '1',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    Event(
                      eventId: eventId!,
                      content: {'msgtype': 'm.text', 'body': 'test'},
                      type: 'm.room.message',
                      senderId: UserId('@test:example.com'),
                      originServerTs: DateTime.now(),
                      room: room,
                      unsigned: {'transaction_id': '1234'},
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      timeline = await room.getTimeline();
      expect(timeline.events.length, 1);
      expect(timeline.events.first.status, EventStatus.synced);
    });
  });
}
