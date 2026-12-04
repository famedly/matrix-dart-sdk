// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Extensions related to widgets in a room. Widgets are not part of the Matrix specification yet.
library;

import '../../matrix.dart';

export 'src/widget.dart';

extension MatrixWidgets on Room {
  /// Returns all present Widgets in the room.
  List<MatrixWidget> get widgets =>
      {
        ...states['m.widget'] ?? states['im.vector.modular.widgets'] ?? {},
      }.values.expand((e) {
        try {
          return [MatrixWidget.fromJson(e.content, this)];
        } catch (_) {
          return <MatrixWidget>[];
        }
      }).toList();

  Future<EventId> addWidget(MatrixWidget widget) {
    final user = client.userID;
    final widgetId =
        '${widget.name!.toLowerCase().replaceAll(RegExp(r'\W'), '_')}_${user!}';

    final json = widget.toJson();
    json['creatorUserId'] = user;
    json['id'] = widgetId;
    return client
        .setRoomStateWithKey(id, 'im.vector.modular.widgets', widgetId, json)
        .then(EventId.new);
  }

  Future<EventId> deleteWidget(String widgetId) async {
    return EventId(
      await client.setRoomStateWithKey(
        id,
        'im.vector.modular.widgets',
        widgetId,
        {},
      ),
    );
  }
}
