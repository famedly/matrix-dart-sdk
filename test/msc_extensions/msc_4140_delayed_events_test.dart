// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:test/test.dart';

import '../fake_database.dart';

void main() {
  group('MSC4140 delayed events', () {
    const msc4140 = '/_matrix/client/unstable/org.matrix.msc4140';
    const schedule = 'PUT $msc4140/rooms/!r%3Ax/delayed_event/m.type/<txn>';
    const oldSchedule =
        'PUT /_matrix/client/v3/rooms/!r%3Ax/state/m.type/key?org.matrix.msc4140.delay=400';
    const restart = 'POST $msc4140/delayed_events/id1/restart';
    const oldRestart = 'POST $msc4140/delayed_events/id1';
    const list = 'GET $msc4140/delayed_events';

    late List<(String, Object?)> requests;

    /// A client whose server answers [responses] and does not know any other
    /// request, all of them recorded in [requests].
    Future<Client> clientFor(
      Map<String, Map<String, Object?>> responses,
    ) async {
      requests = [];
      return Client(
          'delayed events',
          database: await getDatabase(),
          httpClient: MockClient((request) async {
            final uri = request.url;
            final path = uri.path.replaceFirst(
              RegExp(r'(?<=/delayed_event/m\.type/)[^/]+$'),
              '<txn>',
            );
            final call =
                '${request.method} $path${uri.query.isEmpty ? '' : '?${uri.query}'}';
            requests.add((
              call,
              request.body.isEmpty ? null : jsonDecode(request.body),
            ));
            final response = responses[call] ?? {'errcode': 'M_UNRECOGNIZED'};
            return http.Response(
              jsonEncode(response),
              switch (response['errcode']) {
                null => 200,
                'M_UNKNOWN' => 500,
                _ => 404,
              },
            );
          }),
        )
        ..homeserver = Uri.parse('https://example.org')
        ..accessToken = 'token';
    }

    Future<String> scheduleWith(Client client) => client
        .setRoomStateWithKeyWithDelay('!r:x', 'm.type', 'key', 400, {'a': 1});

    test('schedules and restarts through the dedicated endpoints', () async {
      final client = await clientFor({
        schedule: {'delay_id': 'id1'},
        restart: {},
      });

      expect(await scheduleWith(client), 'id1');
      await client.manageDelayedEvent('id1', DelayedEventAction.restart);

      expect(requests.map((r) => r.$1), [schedule, restart]);
      expect(requests.first.$2, {
        'delay_ms': 400,
        'state_key': 'key',
        'content': {'a': 1},
      });
    });

    test('falls back to the old requests on older servers', () async {
      final client = await clientFor({
        oldSchedule: {'delay_id': 'id1'},
        oldRestart: {},
      });

      expect(await scheduleWith(client), 'id1');
      await client.manageDelayedEvent('id1', DelayedEventAction.restart);

      expect(requests.map((r) => r.$1), [
        schedule,
        oldSchedule,
        restart,
        oldRestart,
      ]);
      expect(requests[1].$2, {'a': 1});
      expect(requests[3].$2, {'action': 'restart'});
    });

    test('does not fall back on other errors', () async {
      final client = await clientFor({
        schedule: {'errcode': 'M_LIMIT_EXCEEDED'},
        restart: {'errcode': 'M_NOT_FOUND'},
        list: {'errcode': 'M_LIMIT_EXCEEDED'},
      });
      Matcher throwsError(MatrixError error) => throwsA(
        isA<MatrixException>().having((e) => e.error, 'error', error),
      );

      await expectLater(
        scheduleWith(client),
        throwsError(MatrixError.M_LIMIT_EXCEEDED),
      );
      await expectLater(
        client.manageDelayedEvent('id1', DelayedEventAction.restart),
        throwsError(MatrixError.M_NOT_FOUND),
      );
      await expectLater(
        client.getScheduledDelayedEvents(),
        throwsError(MatrixError.M_LIMIT_EXCEEDED),
      );
      expect(requests.map((r) => r.$1), [schedule, restart, list]);
    });

    test('does not fall back when the server fails', () async {
      final client = await clientFor({
        schedule: {'errcode': 'M_UNKNOWN', 'error': 'Internal server error'},
      });

      await expectLater(scheduleWith(client), throwsException);
      expect(requests.map((r) => r.$1), [schedule]);
    });

    test('sends the event right away without a delay', () async {
      const send = 'PUT /_matrix/client/v3/rooms/!r%3Ax/state/m.type/key';
      final client = await clientFor({
        send: {'event_id': r'$sent'},
      });

      expect(
        await client.setRoomStateWithKeyWithDelay(
          '!r:x',
          'm.type',
          'key',
          null,
          {'a': 1},
        ),
        r'$sent',
      );
      expect(requests.map((r) => r.$1), [send]);
    });

    for (final (delay, since) in [
      ('delay_ms', 'delayed_since_ts'),
      ('delay', 'running_since'),
    ]) {
      test('reads a scheduled event with $delay and $since', () async {
        final client = await clientFor({
          list: {
            'delayed_events': [
              {
                'delay_id': 'id1',
                'room_id': '!r:x',
                'type': 'm.type',
                'state_key': 'key',
                delay: 400,
                since: 1000,
                'content': {'a': 1},
              },
            ],
          },
        });

        final response = await client.getScheduledDelayedEvents();
        expect(response.scheduledEvents.single.delay, 400);
        expect(response.scheduledEvents.single.runningSince, 1000);
      });
    }

    test('lists every page once', () async {
      Map<String, Object?> page(String delayId, String nextBatch) => {
        'delayed_events': [
          {
            'delay_id': delayId,
            'room_id': '!r:x',
            'type': 'm.type',
            'delay_ms': 400,
            'delayed_since_ts': 1000,
            'content': <String, Object?>{},
          },
        ],
        'next_batch': nextBatch,
      };
      final client = await clientFor({
        list: page('id1', 'page2'),
        '$list?from=page2': page('id2', ''),
      });

      final events = await client.getAllScheduledDelayedEvents();
      expect(events.map((e) => e.delayId), ['id1', 'id2']);
      expect(requests.map((r) => r.$1), [list, '$list?from=page2']);
    });

    test('a server without the list has nothing scheduled', () async {
      final client = await clientFor({});
      final response = await client.getScheduledDelayedEvents();
      expect(response.scheduledEvents, isEmpty);
      expect(response.nextBatch, isNull);
    });
  });
}
