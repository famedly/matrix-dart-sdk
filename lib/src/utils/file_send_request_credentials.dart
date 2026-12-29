// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../../matrix_api_lite/model/event_id.dart';

class FileSendRequestCredentials {
  final EventId? inReplyTo;
  final EventId? editEventId;
  final int? shrinkImageMaxDimension;
  final Map<String, dynamic>? extraContent;
  final EventId? threadRootEventId;
  final EventId? threadLastEventId;

  const FileSendRequestCredentials({
    this.inReplyTo,
    this.editEventId,
    this.shrinkImageMaxDimension,
    this.extraContent,
    this.threadRootEventId,
    this.threadLastEventId,
  });

  factory FileSendRequestCredentials.fromJson(Map<String, dynamic> json) =>
      FileSendRequestCredentials(
        inReplyTo: json['in_reply_to'],
        editEventId: json['edit_event_id'],
        shrinkImageMaxDimension: json['shrink_image_max_dimension'],
        extraContent: json['extra_content'],
        threadRootEventId: json['thread_root_event_id'],
        threadLastEventId: json['thread_last_event_id'],
      );

  Map<String, dynamic> toJson() => {
    if (inReplyTo != null) 'in_reply_to': inReplyTo,
    if (editEventId != null) 'edit_event_id': editEventId,
    if (shrinkImageMaxDimension != null)
      'shrink_image_max_dimension': shrinkImageMaxDimension,
    if (extraContent != null) 'extra_content': extraContent,
    if (threadRootEventId != null) 'thread_root_event_id': threadRootEventId,
    if (threadLastEventId != null) 'thread_last_event_id': threadLastEventId,
  };
}
