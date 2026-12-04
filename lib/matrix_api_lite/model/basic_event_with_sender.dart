// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'basic_event.dart';
import 'user_id.dart';

class BasicEventWithSender extends BasicEvent {
  UserId senderId;

  BasicEventWithSender({
    required super.type,
    required super.content,
    required this.senderId,
  });

  BasicEventWithSender.fromJson(super.json)
    : senderId = json['sender'] as UserId,
      super.fromJson();

  @override
  Map<String, Object?> toJson() {
    final data = super.toJson();
    data['sender'] = senderId;
    return data;
  }
}
