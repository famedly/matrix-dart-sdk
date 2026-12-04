// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../utils/map_copy_extension.dart';
import '../utils/try_get_map_extension.dart';
import 'event_id.dart';
import 'room_id.dart';
import 'stripped_state_event.dart';

class MatrixEvent extends StrippedStateEvent {
  /// Pending events carry their transaction ID here until the server echo.
  EventId eventId;
  RoomId? roomId;
  DateTime originServerTs;
  Map<String, Object?>? unsigned;
  EventId? redacts;

  MatrixEvent({
    required super.type,
    required super.content,
    required super.senderId,
    super.stateKey,
    required this.eventId,
    this.roomId,
    required this.originServerTs,
    this.unsigned,
    EventId? redacts,
  }) : redacts = content.tryGet<EventId>('redacts') ?? redacts;

  MatrixEvent.fromJson(super.json)
    : eventId = EventId(json['event_id'] as String),
      roomId = json['room_id'] as RoomId?,
      originServerTs = DateTime.fromMillisecondsSinceEpoch(
        json['origin_server_ts'] as int,
      ),
      unsigned = (json['unsigned'] as Map<String, Object?>?)?.copy(),
      // Room v11 moved `redacts` into the content; top-level survives content stripping.
      redacts =
          (json['content'] as Map<String, Object?>).tryGet<EventId>(
            'redacts',
          ) ??
          json['redacts'] as EventId?,
      super.fromJson();

  @override
  Map<String, Object?> toJson() {
    final data = super.toJson();
    data['event_id'] = eventId;
    data['origin_server_ts'] = originServerTs.millisecondsSinceEpoch;
    if (unsigned != null) {
      data['unsigned'] = unsigned;
    }
    if (roomId != null) {
      data['room_id'] = roomId;
    }
    if (data['state_key'] == null) {
      data.remove('state_key');
    }
    if (redacts != null) {
      data['redacts'] = redacts;
    }
    return data;
  }
}
