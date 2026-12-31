// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:matrix/matrix.dart';
import 'package:test/test.dart';

// Runs without olm: only MatrixApi + FakeMatrixApi are used.
//
// Fixtures: the "Example request" / "Example response" of MSC4186
// (proposals/4186-simplified-sliding-sync.md, branch erikj/sss), translated to
// the wire format Synapse actually speaks on the unstable endpoint
// `org.matrix.simplified_msc3575` (`ranges`, `required_state` as pairs,
// `is_invite`, `invite_state`, `unstable_expanded_timeline`), completed with
// the `event_id` / `origin_server_ts` that MatrixEvent requires.

const _syncPath = '/client/unstable/org.matrix.simplified_msc3575/sync';

Map<String, Object?> _event(String type, String id, Map<String, Object?> c) => {
  'type': type,
  'event_id': id,
  'sender': '@alice:bar',
  'origin_server_ts': 1700000000000,
  'content': c,
};

Map<String, Object?> _responseJson() => {
  'pos': '11',
  'lists': {
    'foo-list': {'count': 1337},
  },
  'rooms': {
    '!sub1:bar': {
      'name': 'Alice and Bob',
      'avatar': 'mxc://bar/avatar',
      'bump_stamp': 1700000005000,
      'membership': 'join',
      'initial': true,
      'is_dm': true,
      'heroes': [
        {
          'user_id': '@alice:bar',
          'displayname': 'Alice',
          'avatar_url': 'mxc://bar/alice',
        },
        {'user_id': '@bob:bar'},
      ],
      'required_state': [
        {..._event('m.room.create', r'$create', {}), 'state_key': ''},
      ],
      'timeline': [
        _event('m.room.message', r'$m1', {'msgtype': 'm.text', 'body': 'hi'}),
        _event('m.room.message', r'$m2', {'msgtype': 'm.text', 'body': 'yo'}),
      ],
      'prev_batch': 'prev-1',
      'limited': true,
      'num_live': 2,
      'joined_count': 41,
      'invited_count': 1,
      'notification_count': 3,
      'highlight_count': 1,
    },
  },
  'extensions': {
    'to_device': {'next_batch': 't1', 'events': []},
  },
};

SlidingSyncRoom _room(Map<String, Object?> json) =>
    SlidingSyncResponse.fromJson({
      'pos': 'x',
      'rooms': {'!r:bar': json},
    }).rooms[RoomId('!r:bar')]!;

void main() {
  group('SlidingSyncRequest.toJson', () {
    test('an MSC example request serialises to the deployed wire format', () {
      const request = SlidingSyncRequest(
        connId: 'main',
        lists: {
          'foo-list': SlidingSyncList(
            ranges: [
              [0, 99],
            ],
            requiredState: [
              ['m.room.create', ''],
              ['m.room.member', r'$LAZY'],
            ],
            timelineLimit: 10,
            filters: SlidingSyncFilters(isDm: true),
          ),
        },
        roomSubscriptions: {
          RoomId('!sub1:bar'): SlidingSyncRoomSubscription(
            requiredState: [
              ['m.room.create', ''],
            ],
            timelineLimit: 1,
          ),
        },
      );

      expect(request.toJson(), {
        'conn_id': 'main',
        'lists': {
          'foo-list': {
            'ranges': [
              [0, 99],
            ],
            'required_state': [
              ['m.room.create', ''],
              ['m.room.member', r'$LAZY'],
            ],
            'timeline_limit': 10,
            'filters': {'is_dm': true},
          },
        },
        'room_subscriptions': {
          '!sub1:bar': {
            'required_state': [
              ['m.room.create', ''],
            ],
            'timeline_limit': 1,
          },
        },
      });
    });

    test('unset optional fields are omitted, not sent as null', () {
      const request = SlidingSyncRequest(
        lists: {'l': SlidingSyncList(requiredState: [], timelineLimit: 1)},
      );

      final json = request.toJson();
      expect(json.containsKey('conn_id'), false);
      expect(json.containsKey('room_subscriptions'), false);
      expect(json.containsKey('extensions'), false);
      final list = (json['lists']! as Map)['l'] as Map;
      expect(list, {'required_state': [], 'timeline_limit': 1});
    });

    test('every filter uses the key Synapse reads', () {
      const filters = SlidingSyncFilters(
        isDm: false,
        spaces: ['!space:bar'],
        isEncrypted: true,
        isInvite: true,
        roomTypes: ['m.space', null],
        notRoomTypes: ['m.foo'],
        tags: ['m.favourite'],
        notTags: ['m.lowpriority'],
      );

      expect(filters.toJson(), {
        'is_dm': false,
        'spaces': ['!space:bar'],
        'is_encrypted': true,
        'is_invite': true,
        'room_types': ['m.space', null],
        'not_room_types': ['m.foo'],
        'tags': ['m.favourite'],
        'not_tags': ['m.lowpriority'],
      });
    });
  });

  group('SlidingSyncResponse.fromJson', () {
    test('the pos token and the list size are readable', () {
      final response = SlidingSyncResponse.fromJson(_responseJson());

      expect(response.pos, '11');
      expect(response.listCounts, {'foo-list': 1337});
    });

    test('a room carries its display data, counts and paging flags', () {
      final room = SlidingSyncResponse.fromJson(
        _responseJson(),
      ).rooms[RoomId('!sub1:bar')]!;

      expect(room.name, 'Alice and Bob');
      expect(room.avatar, Uri.parse('mxc://bar/avatar'));
      expect(room.bumpStamp, 1700000005000);
      expect(room.membership, Membership.join);
      expect(room.initial, true);
      expect(room.isDm, true);
      expect(room.prevBatch, 'prev-1');
      expect(room.limited, true);
      expect(room.numLive, 2);
      expect(room.joinedCount, 41);
      expect(room.invitedCount, 1);
      expect(room.notificationCount, 3);
      expect(room.highlightCount, 1);
    });

    test('a room carries its heroes, state and timeline events', () {
      final room = SlidingSyncResponse.fromJson(
        _responseJson(),
      ).rooms[RoomId('!sub1:bar')]!;

      expect(room.heroes!.map((h) => h.userId), [
        UserId('@alice:bar'),
        UserId('@bob:bar'),
      ]);
      expect(room.heroes!.first.displayname, 'Alice');
      expect(room.heroes!.first.avatarUrl, Uri.parse('mxc://bar/alice'));
      expect(room.heroes!.last.displayname, isNull);
      expect(room.heroes!.last.avatarUrl, isNull);
      expect(room.requiredState!.single.type, 'm.room.create');
      expect(room.timeline!.map((e) => e.eventId), [r'$m1', r'$m2']);
      expect(room.timeline!.first.content['body'], 'hi');
    });

    test('extensions are handed over untouched', () {
      final response = SlidingSyncResponse.fromJson(_responseJson());

      expect(response.extensions, {
        'to_device': {'next_batch': 't1', 'events': []},
      });
    });
  });

  group('SlidingSyncResponse tolerance', () {
    test('a response with only a pos has no rooms and no list counts', () {
      final response = SlidingSyncResponse.fromJson({'pos': 'x'});

      expect(response.pos, 'x');
      expect(response.rooms, isEmpty);
      expect(response.listCounts, isEmpty);
      expect(response.extensions, isNull);
    });

    test('invite_state (deployed) and stripped_state (MSC) both fill the '
        'invite state', () {
      final stripped = {
        'type': 'm.room.name',
        'sender': '@alice:bar',
        'state_key': '',
        'content': {'name': 'Party'},
      };

      final deployed = _room({
        'invite_state': [stripped],
      });
      final msc = _room({
        'stripped_state': [stripped],
      });

      expect(deployed.strippedState!.single.content['name'], 'Party');
      expect(msc.strippedState!.single.content['name'], 'Party');
    });

    test('unstable_expanded_timeline (deployed) and expanded_timeline (MSC) '
        'both fill the expanded timeline', () {
      final deployed = _room({'unstable_expanded_timeline': true});
      final msc = _room({'expanded_timeline': true});

      expect(deployed.expandedTimeline, true);
      expect(msc.expandedTimeline, true);
    });

    test('a room without membership or optional fields still parses', () {
      final room = _room({'initial': false});

      expect(room.membership, isNull);
      expect(room.name, isNull);
      expect(room.heroes, isNull);
      expect(room.timeline, isNull);
      expect(room.strippedState, isNull);
    });

    test('a state stub in required_state is skipped without failing the '
        'whole response', () {
      final room = _room({
        'required_state': [
          {'type': 'm.room.topic', 'state_key': ''}, // no event_id: stub
          {..._event('m.room.create', r'$create', {}), 'state_key': ''},
        ],
      });

      expect(room.requiredState!.map((e) => e.type), ['m.room.create']);
    });
  });

  group('MatrixApi.slidingSync', () {
    late MatrixApi api;

    setUp(() {
      api = MatrixApi(
        homeserver: Uri.parse('https://fakeserver.notexisting'),
        accessToken: '1234',
        httpClient: FakeMatrixApi(),
      );
    });

    test('pos and timeout travel as query parameters and the body as JSON, '
        'the response is parsed', () async {
      FakeMatrixApi
          .currentApi!
          .api['POST']!['$_syncPath?pos=p1&timeout=30000'] = (_) =>
          _responseJson();
      const body = SlidingSyncRequest(
        connId: 'main',
        lists: {
          'foo-list': SlidingSyncList(
            ranges: [
              [0, 99],
            ],
            requiredState: [
              ['m.room.create', ''],
            ],
            timelineLimit: 10,
          ),
        },
      );

      final response = await api.slidingSync(body, pos: 'p1', timeout: 30000);

      final sent =
          FakeMatrixApi.calledEndpoints['$_syncPath?pos=p1&timeout=30000'];
      expect(sent, isNotNull);
      expect(jsonDecode(sent!.last as String), body.toJson());
      expect(response.pos, '11');
      expect(response.listCounts['foo-list'], 1337);
    });

    test(
      'a first request without pos nor timeout has no query string',
      () async {
        FakeMatrixApi.currentApi!.api['POST']![_syncPath] = (_) => {'pos': '0'};

        final response = await api.slidingSync(
          const SlidingSyncRequest(
            lists: {'l': SlidingSyncList(requiredState: [], timelineLimit: 1)},
          ),
        );

        expect(FakeMatrixApi.calledEndpoints[_syncPath], isNotEmpty);
        expect(response.pos, '0');
      },
    );

    test('a server error is raised as a MatrixException', () async {
      FakeMatrixApi.currentApi!.api['POST']!['$_syncPath?pos=old'] = (_) =>
          throw MatrixException.fromJson({
            'errcode': 'M_UNKNOWN_POS',
            'error': 'Unknown pos',
          });

      await expectLater(
        api.slidingSync(const SlidingSyncRequest(), pos: 'old'),
        throwsA(isA<MatrixException>()),
      );
    });
  });

  group('MatrixApi.supportsSimplifiedSlidingSync', () {
    late MatrixApi api;

    setUp(() {
      api = MatrixApi(
        homeserver: Uri.parse('https://fakeserver.notexisting'),
        accessToken: '1234',
        httpClient: FakeMatrixApi(),
      );
    });

    test('is false when the server does not advertise the flag', () async {
      expect(await api.supportsSimplifiedSlidingSync(), false);
    });

    test(
      'is true when the server advertises org.matrix.simplified_msc3575',
      () async {
        FakeMatrixApi.currentApi!.api['GET']!['/client/versions'] = (_) => {
          'versions': ['v1.11'],
          'unstable_features': {'org.matrix.simplified_msc3575': true},
        };

        expect(await api.supportsSimplifiedSlidingSync(), true);
      },
    );
  });
}
