// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// A model which holds the delayed event and it's timer

import 'dart:async';

class DelayedEventCanceller {
  final String delayId;
  final Timer restartTimer;

  @Deprecated('Use [delayId] instead.')
  String get delayedEventId => delayId;

  DelayedEventCanceller({required this.delayId, required this.restartTimer});
}
