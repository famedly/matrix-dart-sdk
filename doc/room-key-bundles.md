<!--
SPDX-FileCopyrightText: 2019-Present Famedly GmbH

SPDX-License-Identifier: AGPL-3.0-or-later
-->

With **room key bundles** ([MSC4268](https://github.com/matrix-org/matrix-spec-proposals/pull/4268))
an inviter shares the keys of the room history with the invited user, so that
they can read messages sent before they joined.

The feature is experimental and disabled by default. Enable it in the client:

```dart
final client = Client(
  'MyApp',
  database: database,
  shareRoomKeyBundles: true,
);
```

## Sending

`Room.invite()` shares a bundle with the cross-signed devices of the invitee
if:

- the room is encrypted and its history visibility is `shared` or
  `world_readable`,
- your own device is cross-signed,
- the online key backup is set up. The bundle is built from its keys.

Keys of times when the history was not shared are never included.

## Receiving

A bundle is only imported from the user who invited you. It is stored until
`Room.join()` is called on this device and imported after the join. A bundle
which arrives after joining is imported if you joined less than a day ago.
The sender's device must be cross-signed.

## Show who shared the keys

The inviter could have forged the history they shared. Your UI **must** show
for these events that their keys were shared by the inviter and not by the
sender:

```dart
final forwarder = event.roomKeyForwarder;
if (forwarder != null) {
  print('Keys shared by ${forwarder.userId}');
}
```

This is only known on the device which accepted the invite. Other devices get
the keys from the online key backup, without this information.
