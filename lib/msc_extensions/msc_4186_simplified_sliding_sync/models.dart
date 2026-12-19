// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../matrix_api_lite.dart';

/// Body of a sliding sync request. Unstable endpoint, wire format of the
/// current Synapse implementation.
class SlidingSyncRequest {
  /// Identifies the connection when several run with the same access token.
  final String? connId;

  /// Room lists, by name.
  final Map<String, SlidingSyncList>? lists;

  /// Rooms to receive regardless of the lists.
  final Map<RoomId, SlidingSyncRoomSubscription>? roomSubscriptions;

  /// Extension configuration, passed through untouched.
  final Map<String, Map<String, Object?>>? extensions;

  const SlidingSyncRequest({
    this.connId,
    this.lists,
    this.roomSubscriptions,
    this.extensions,
  });

  Map<String, Object?> toJson() => {
    'conn_id': ?connId,
    if (lists != null) 'lists': lists!.map((k, v) => MapEntry(k, v.toJson())),
    if (roomSubscriptions != null)
      'room_subscriptions': roomSubscriptions!.map(
        (k, v) => MapEntry(k.value, v.toJson()),
      ),
    'extensions': ?extensions,
  };
}

/// A room list to keep in sync.
class SlidingSyncList {
  /// State events to receive, as `[type, state_key]` pairs (`*`, `$LAZY` and
  /// `$ME` are allowed).
  final List<List<String>> requiredState;

  /// Number of timeline events to receive per room.
  final int timelineLimit;

  /// Windows of the list, as `[start, end]` index pairs.
  final List<List<int>>? ranges;

  final SlidingSyncFilters? filters;

  const SlidingSyncList({
    required this.requiredState,
    required this.timelineLimit,
    this.ranges,
    this.filters,
  });

  Map<String, Object?> toJson() => {
    'ranges': ?ranges,
    'required_state': requiredState,
    'timeline_limit': timelineLimit,
    if (filters != null) 'filters': filters!.toJson(),
  };
}

/// What to receive for a room that is subscribed to explicitly.
class SlidingSyncRoomSubscription {
  final List<List<String>> requiredState;
  final int timelineLimit;

  const SlidingSyncRoomSubscription({
    required this.requiredState,
    required this.timelineLimit,
  });

  Map<String, Object?> toJson() => {
    'required_state': requiredState,
    'timeline_limit': timelineLimit,
  };
}

/// Filters of a [SlidingSyncList]; unset fields are not sent.
class SlidingSyncFilters {
  final bool? isDm;
  final List<String>? spaces;
  final bool? isEncrypted;
  final bool? isInvite;
  final List<String?>? roomTypes;
  final List<String?>? notRoomTypes;
  final List<String>? tags;
  final List<String>? notTags;

  const SlidingSyncFilters({
    this.isDm,
    this.spaces,
    this.isEncrypted,
    this.isInvite,
    this.roomTypes,
    this.notRoomTypes,
    this.tags,
    this.notTags,
  });

  Map<String, Object?> toJson() => {
    'is_dm': ?isDm,
    'spaces': ?spaces,
    'is_encrypted': ?isEncrypted,
    'is_invite': ?isInvite,
    'room_types': ?roomTypes,
    'not_room_types': ?notRoomTypes,
    'tags': ?tags,
    'not_tags': ?notTags,
  };
}

/// Body of a sliding sync response.
class SlidingSyncResponse {
  /// Token to send as `pos` in the next request.
  final String pos;

  /// Total number of rooms of each list, by list name.
  final Map<String, int> listCounts;

  /// Rooms with updates.
  final Map<RoomId, SlidingSyncRoom> rooms;

  /// Extension results, passed through untouched.
  final Map<String, Object?>? extensions;

  const SlidingSyncResponse({
    required this.pos,
    this.listCounts = const {},
    this.rooms = const {},
    this.extensions,
  });

  factory SlidingSyncResponse.fromJson(
    Map<String, Object?> json,
  ) => SlidingSyncResponse(
    pos: json['pos'] as String,
    listCounts: {
      for (final e in (json.tryGetMap<String, Object?>('lists') ?? {}).entries)
        if ((e.value as Map?)?['count'] case final int count) e.key: count,
    },
    rooms: {
      for (final e in (json.tryGetMap<String, Object?>('rooms') ?? {}).entries)
        RoomId(e.key): SlidingSyncRoom.fromJson(
          e.value as Map<String, Object?>,
        ),
    },
    extensions: json.tryGetMap<String, Object?>('extensions'),
  );
}

/// Update of one room. Both the field names of the MSC and those of the
/// current Synapse implementation are read.
class SlidingSyncRoom {
  final String? name;
  final Uri? avatar;
  final int? bumpStamp;
  final Membership? membership;
  final bool? isDm;

  /// Whether this is the first time the room is sent on this connection.
  final bool? initial;

  /// Whether the timeline was extended with older events.
  final bool? expandedTimeline;
  final List<SlidingSyncHero>? heroes;

  /// State events, without the stubs of removed state (no `event_id`).
  final List<MatrixEvent>? requiredState;
  final List<MatrixEvent>? timeline;
  final String? prevBatch;

  /// Whether the timeline has a gap before it.
  final bool? limited;

  /// Number of timeline events that are new, not history.
  final int? numLive;
  final int? joinedCount;
  final int? invitedCount;
  final int? notificationCount;
  final int? highlightCount;

  /// State of the room as seen by an invited user.
  final List<StrippedStateEvent>? strippedState;

  const SlidingSyncRoom({
    this.name,
    this.avatar,
    this.bumpStamp,
    this.membership,
    this.isDm,
    this.initial,
    this.expandedTimeline,
    this.heroes,
    this.requiredState,
    this.timeline,
    this.prevBatch,
    this.limited,
    this.numLive,
    this.joinedCount,
    this.invitedCount,
    this.notificationCount,
    this.highlightCount,
    this.strippedState,
  });

  factory SlidingSyncRoom.fromJson(Map<String, Object?> json) {
    List<MatrixEvent>? events(String key) => json
        .tryGetList<Map<String, Object?>>(key)
        ?.where((e) => e.containsKey('event_id'))
        .map(MatrixEvent.fromJson)
        .toList();
    final avatar = json.tryGet<String>('avatar');
    final membership = json.tryGet<String>('membership');
    return SlidingSyncRoom(
      name: json.tryGet<String>('name'),
      avatar: avatar == null ? null : Uri.tryParse(avatar),
      bumpStamp: json.tryGet<int>('bump_stamp'),
      membership: membership == null
          ? null
          : Membership.values.fromString(membership),
      isDm: json.tryGet<bool>('is_dm'),
      initial: json.tryGet<bool>('initial'),
      expandedTimeline:
          json.tryGet<bool>('expanded_timeline') ??
          json.tryGet<bool>('unstable_expanded_timeline'),
      heroes: json
          .tryGetList<Map<String, Object?>>('heroes')
          ?.map(SlidingSyncHero.fromJson)
          .toList(),
      requiredState: events('required_state'),
      timeline: events('timeline'),
      prevBatch: json.tryGet<String>('prev_batch'),
      limited: json.tryGet<bool>('limited'),
      numLive: json.tryGet<int>('num_live'),
      joinedCount: json.tryGet<int>('joined_count'),
      invitedCount: json.tryGet<int>('invited_count'),
      notificationCount: json.tryGet<int>('notification_count'),
      highlightCount: json.tryGet<int>('highlight_count'),
      strippedState:
          (json.tryGetList<Map<String, Object?>>('stripped_state') ??
                  json.tryGetList<Map<String, Object?>>('invite_state'))
              ?.map(StrippedStateEvent.fromJson)
              .toList(),
    );
  }
}

/// A member used to name a room that has no name.
class SlidingSyncHero {
  final UserId userId;
  final String? displayname;
  final Uri? avatarUrl;

  const SlidingSyncHero({
    required this.userId,
    this.displayname,
    this.avatarUrl,
  });

  factory SlidingSyncHero.fromJson(Map<String, Object?> json) {
    final avatarUrl = json.tryGet<String>('avatar_url');
    return SlidingSyncHero(
      userId: UserId(json['user_id'] as String),
      displayname: json.tryGet<String>('displayname'),
      avatarUrl: avatarUrl == null ? null : Uri.tryParse(avatarUrl),
    );
  }
}
