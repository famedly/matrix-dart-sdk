<!--
SPDX-FileCopyrightText: 2019-Present Famedly GmbH

SPDX-License-Identifier: AGPL-3.0-or-later
-->

Follow these steps to use push notifications via Firebase Cloud Messaging (FCM) or Apple Push Notification Service (APNS).

## Step 1: Add the package

As the database can get broken if we have write access from multiple isolates, we use [fcm_shared_isolate](https://pub.dev/packages/fcm_shared_isolate)

```sh
flutter pub add fcm_shared_isolate
```

## Step 2: Post the pusher

Register for push notifications once (you should recheck on app start).

```dart
await client.postPusher(
    PusherData(
        pushkey: token, // Your push token (e.g. Hedwig, Sygnal or FluffyGate)
        appId: '...',
        appDisplayName: '...',
        deviceDisplayName: '...',
        lang: 'en',
        kind: 'http',
        data: PusherData(
            url: gatewayUrl, // URL of your push gateway
            format: 'event_id_only', // !Important! To not share event content with push providers
        ),
    ),
);
```

## Protect against malicious Push Notifications

An attacker who knows the pushkey (e.g. from leaked logs, a compromised push gateway or a malicious homeserver) can send a push notification for any **old** event ID. The device then fetches and decrypts this event and shows its content on the lockscreen, where anyone holding the locked device can read it.

This can't be prevented by checking the push itself. The homeserver is allowed to trigger pushes at any time and also provides the read receipts, so neither a shared secret nor a "was this already read?" check helps against a malicious server. Instead, never show decrypted content on a locked device: hide the notification content on the lockscreen.

#### Android

`private` is the Android default and leaves the decision to the user's lockscreen setting ("Show sensitive content when locked"), which is enabled by default. So on default settings the content is still visible. Only `secret` hides the notification on a secure lockscreen regardless of the user's setting:

```dart
await flutterLocalNotificationsPlugin.show(
    id: id,
    title: title,
    body: body,
    notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
            'messages',
            'Messages',
            visibility: NotificationVisibility.secret,
        ),
    ),
);
```

Whether to use `private` or `secret` is a product decision. There is no redacted-preview middle ground, as the plugin has no `publicVersion`.

#### iOS

iOS hides the notification body on a locked device by default (Settings > Notifications > Show Previews: "When Unlocked"). Don't ask users to switch this to "Always". Optionally keep the title visible while the preview is hidden:

```dart
await flutterLocalNotificationsPlugin.initialize(
    settings: InitializationSettings(
        iOS: DarwinInitializationSettings(
            notificationCategories: [
                DarwinNotificationCategory(
                    'message',
                    options: {DarwinNotificationCategoryOption.hiddenPreviewShowTitle},
                ),
            ],
        ),
    ),
);

await flutterLocalNotificationsPlugin.show(
    id: id,
    title: title,
    body: body,
    notificationDetails: NotificationDetails(
        iOS: DarwinNotificationDetails(categoryIdentifier: 'message'),
    ),
);
```

Keep in mind that the title (usually the room or sender name) is still visible on the lockscreen if you enable `hiddenPreviewShowTitle`.
