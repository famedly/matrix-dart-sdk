// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../utils/map_copy_extension.dart';
import '../utils/try_get_map_extension.dart';
import 'room_id.dart';
import 'stripped_state_event.dart';

class MatrixEvent extends StrippedStateEvent {
  String eventId;
  RoomId? roomId;
  DateTime originServerTs;
  Map<String, Object?>? unsigned;
  String? redacts;

  MatrixEvent({
    required super.type,
    required super.content,
    required super.senderId,
    super.stateKey,
    required this.eventId,
    this.roomId,
    required this.originServerTs,
    this.unsigned,
    String? redacts,
  }) : redacts = content.tryGet<String>('redacts') ?? redacts;

  MatrixEvent.fromJson(super.json)
    : eventId = json['event_id'] as String,
      roomId = switch (json['room_id']) {
        final String id => RoomId(id),
        _ => null,
      },
      originServerTs = DateTime.fromMillisecondsSinceEpoch(
        json['origin_server_ts'] as int,
      ),
      unsigned = (json['unsigned'] as Map<String, Object?>?)?.copy(),
      // Room v11 moved `redacts` into the content; top-level survives content stripping.
      redacts =
          (json['content'] as Map<String, Object?>).tryGet<String>('redacts') ??
          json['redacts'] as String?,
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
