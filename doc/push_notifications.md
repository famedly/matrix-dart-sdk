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

An attacker could misuse the push gateway to see a decrypted hint of any message on a locked device's lockscreen. To prevent this, send a shared secret with every push notification.

#### Create the secret and store it in a secure storage:

```dart
final pushSecret = base64Encode(secureRandomBytes(32));

await FlutterSecureStorage().write('push_secret', pushSecret);
```

#### Upload it with the pusher:

```dart
await client.postPusher(
    PusherData(
        // ...
        data: PusherData(
            // ...
            additionalProperties: {
                'push_secret': pushSecret,
            },
        ),
    ),
);
```

#### Compare secret for incoming push notifications:

```dart
final notification = PushNotification.fromJson(data);

final pushSecret = await FlutterSecureStorage().read('push_secret');

if (pushSecret != notification.additionalProperties['push_secret']) {
    throw Exception('Malicous Push Notification received!');
}
```