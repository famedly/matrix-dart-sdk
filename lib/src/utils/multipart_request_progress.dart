// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

extension ToBytesWithProgress on http.ByteStream {
  /// Collects the data of this stream in a [Uint8List]. Stops reading once
  /// more than [maxBytes] arrived, so a longer result is incomplete.
  Future<Uint8List> toBytesWithProgress(
    void Function(int)? onProgress, {
    int? maxBytes,
  }) {
    var length = 0;
    final completer = Completer<Uint8List>();
    final sink = ByteConversionSink.withCallback(
      (bytes) => completer.complete(Uint8List.fromList(bytes)),
    );
    late final StreamSubscription<List<int>> subscription;
    subscription = listen(
      (bytes) {
        sink.add(bytes);
        onProgress?.call(length += bytes.length);
        if (maxBytes != null && length > maxBytes) {
          unawaited(subscription.cancel());
          sink.close();
        }
      },
      onError: completer.completeError,
      onDone: sink.close,
      cancelOnError: true,
    );
    return completer.future;
  }
}
