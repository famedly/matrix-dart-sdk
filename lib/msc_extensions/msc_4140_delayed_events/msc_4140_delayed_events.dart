// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../matrix.dart';

enum DelayedEventAction { send, cancel, restart }

extension DelayedEventsHandler on Client {
  static const _unstablePrefix = 'unstable/org.matrix.msc4140';

  /// Unlike [request], also throws a [MatrixException] for a 5xx answer.
  ///
  /// Can be removed once we only support the stable endpoints: the generated
  /// methods, such as [scheduleDelayedEvent], then replace it.
  Future<Map<String, Object?>> _send(
    String method,
    String path, {
    Map<String, Object?>? query,
    Map<String, Object?>? body,
  }) async {
    final uri = Uri(path: '_matrix/client/$path', queryParameters: query);
    final request = http.Request(method, baseUri!.resolveUri(uri));
    request.headers['authorization'] = 'Bearer ${bearerToken!}';
    request.headers['content-type'] = 'application/json';
    if (body != null) request.bodyBytes = utf8.encode(jsonEncode(body));
    final response = await httpClient.send(request);
    final responseBody = await response.stream.toBytes();
    if (response.statusCode != 200) unexpectedResponse(response, responseBody);
    return jsonDecode(utf8.decode(responseBody)) as Map<String, Object?>;
  }

  /// State events can be sent using this endpoint.  These events will be
  /// overwritten if `<room id>`, `<event type>` and `<state key>` all
  /// match.
  ///
  /// Requests to this endpoint **cannot use transaction IDs**
  /// like other `PUT` paths because they cannot be differentiated from the
  /// `state_key`. Furthermore, `POST` is unsupported on state paths.
  ///
  /// The body of the request should be the content object of the event; the
  /// fields in this object will vary depending on the type of event. See
  /// [Room Events](https://spec.matrix.org/unstable/client-server-api/#room-events) for the `m.` event specification.
  ///
  /// If the event type being sent is `m.room.canonical_alias` servers
  /// SHOULD ensure that any new aliases being listed in the event are valid
  /// per their grammar/syntax and that they point to the room ID where the
  /// state event is to be sent. Servers do not validate aliases which are
  /// being removed or are already present in the state event.
  ///
  ///
  /// [roomId] The room to set the state in
  ///
  /// [eventType] The type of event to send.
  ///
  /// [stateKey] The state_key for the state to send. Defaults to the empty string. When
  /// an empty string, the trailing slash on this endpoint is optional.
  ///
  /// [delayInMs] Optional number of milliseconds the homeserver should wait before sending the event.
  /// If no delay is provided, the event is sent immediately as normal.
  ///
  /// [body]
  ///
  /// returns `event_id`:
  /// A unique identifier for the event.
  /// If a delay is provided, the homeserver schedules the event to be sent with the specified delay
  /// and responds with an opaque delay_id field (omitting the event_id as it is not available)
  Future<String> setRoomStateWithKeyWithDelay(
    String roomId,
    String eventType,
    String stateKey,
    int? delayInMs,
    Map<String, Object?> body,
  ) async {
    if (delayInMs != null) {
      try {
        final json = await _send(
          'PUT',
          '$_unstablePrefix/rooms/${Uri.encodeComponent(roomId)}/delayed_event/${Uri.encodeComponent(eventType)}/${Uri.encodeComponent(generateUniqueTransactionId())}',
          body: {'delay_ms': delayInMs, 'state_key': stateKey, 'content': body},
        );
        return json['delay_id'] as String;
      } on MatrixException catch (e) {
        if (e.error != MatrixError.M_UNRECOGNIZED) rethrow;
        // Synapse before 1.164.0 only knows the query parameter below.
      }
    }

    final json = await _send(
      'PUT',
      'v3/rooms/${Uri.encodeComponent(roomId)}/state/${Uri.encodeComponent(eventType)}/${Uri.encodeComponent(stateKey)}',
      query: {
        if (delayInMs != null) 'org.matrix.msc4140.delay': delayInMs.toString(),
      },
      body: body,
    );
    return (json['event_id'] ?? json['delay_id']) as String;
  }

  Future<void> manageDelayedEvent(
    String delayedId,
    DelayedEventAction delayedEventAction,
  ) async {
    final path = '$_unstablePrefix/delayed_events/$delayedId';
    try {
      await _send('POST', '$path/${delayedEventAction.name}', body: {});
    } on MatrixException catch (e) {
      if (e.error != MatrixError.M_UNRECOGNIZED) rethrow;
      // Synapse before 1.143.0 only takes the action in the body.
      await _send('POST', path, body: {'action': delayedEventAction.name});
    }
  }

  /// Empty when the server has no such list: it is no longer part of MSC4140,
  /// so Synapse may remove it.
  Future<ScheduledDelayedEventsResponse> getScheduledDelayedEvents({
    String? from,
  }) async {
    try {
      final json = await _send(
        'GET',
        '$_unstablePrefix/delayed_events',
        query: {'from': ?from},
      );
      return ScheduledDelayedEventsResponse.fromJson(json);
    } on MatrixException catch (e) {
      if (e.error != MatrixError.M_UNRECOGNIZED) rethrow;
      return ScheduledDelayedEventsResponse(scheduledEvents: []);
    }
  }

  /// TODO: implement the remaining APIs
  /// GET /_matrix/client/unstable/org.matrix.msc4140/delayed_events/finalised
}
