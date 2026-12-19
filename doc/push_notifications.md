<!--
SPDX-FileCopyrightText: 2019-Present Famedly GmbH

SPDX-License-Identifier: AGPL-3.0-or-later
-->

Follow these steps to use push notifications via Firebase Cloud Messaging (FCM) or Apple Push Notification Service (APNS).

## Step 1: Add the package

As the database can get broken if we have write access from multiple isolates, we use [fcm_shared_isolate](https://pub.dev/pacakges/fcm_shared_isolate)

```sh
flutter pub add fcm_shared_isolate
```

## Step 2: Post the pusher

Register for push notification once (you should recheck on app start).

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

This can't be prevented by checking the push itself. The homeserver is allowed to trigger pushes at any time and also provides the read receipts, so neither a shared secret nor a "was this already read?" check helps against a malicious server. Instead, never show decrypted content on a locked device: mark the notification as private, so the OS only shows the content once the device is unlocked.

#### Android

Set the visibility of the notification to `private`. On a secure lockscreen Android then shows only the app name and "Contents hidden":

```dart
await flutterLocalNotificationsPlugin.show(
    id,
    title,
    body,
    NotificationDetails(
        android: AndroidNotificationDetails(
            'messages',
            'Messages',
            visibility: NotificationVisibility.private,
        ),
    ),
);
```

`private` respects the user's lockscreen setting ("Show sensitive content only when unlocked"). If the content must never appear on the lockscreen, regardless of the user's setting, use `NotificationVisibility.secret`, which hides the whole notification on a secure lockscreen.

#### iOS

iOS hides the notification body on a locked device by default (Settings > Notifications > Show Previews: "When Unlocked"). Don't ask users to switch this to "Always". Optionally keep the title visible while the preview is hidden:

```dart
await flutterLocalNotificationsPlugin.initialize(
    InitializationSettings(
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
    id,
    title,
    body,
    NotificationDetails(
        iOS: DarwinNotificationDetails(categoryIdentifier: 'message'),
    ),
);
```

Keep in mind that the title (usually the room or sender name) is still visible on the lockscreen if you enable `hiddenPreviewShowTitle`.