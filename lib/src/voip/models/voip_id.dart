// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../../matrix_api_lite/model/room_id.dart';

class VoipId {
  final RoomId roomId;
  final String callId;

  String get id => '$roomId:$callId';

  factory VoipId.fromId(String id) {
    final lastIndex = id.lastIndexOf(':');
    return VoipId(
      roomId: RoomId(id.substring(0, lastIndex)),
      callId: id.substring(lastIndex + 1),
    );
  }

  VoipId({required this.roomId, required this.callId});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VoipId && roomId == other.roomId && callId == other.callId);

  @override
  int get hashCode => Object.hash(roomId.hashCode, callId.hashCode);
}
