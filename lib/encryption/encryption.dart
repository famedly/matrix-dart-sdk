// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import '../matrix.dart';
import '../src/utils/copy_map.dart';
import '../src/utils/run_in_root.dart';
import 'cross_signing.dart';
import 'key_manager.dart';
import 'key_verification_manager.dart';
import 'olm_manager.dart';
import 'ssss.dart';
import 'utils/bootstrap.dart';
import 'utils/session_key.dart';

class Encryption {
  final Client client;
  final bool debug;

  bool get enabled => olmManager.enabled;

  /// Returns the base64 encoded keys to store them in a store.
  /// This String should **never** leave the device!
  String? get pickledOlmAccount => olmManager.pickledOlmAccount;

  String? get fingerprintKey => olmManager.fingerprintKey;
  String? get identityKey => olmManager.identityKey;

  /// Returns the database used to store olm sessions and the olm account.
  /// We don't want to store olm keys for dehydrated devices.
  DatabaseApi? get olmDatabase =>
      ourDeviceId == client.deviceID ? client.database : null;

  late final KeyManager keyManager;
  late final OlmManager olmManager;
  late final KeyVerificationManager keyVerificationManager;
  late final CrossSigning crossSigning;
  late SSSS ssss; // some tests mock this, which is why it isn't final

  late DeviceId ourDeviceId;

  Encryption({required this.client, this.debug = false}) {
    ssss = SSSS(this);
    keyManager = KeyManager(this);
    olmManager = OlmManager(this);
    keyVerificationManager = KeyVerificationManager(this);
    crossSigning = CrossSigning(this);
  }

  // initial login passes null to init a new olm account
  Future<void> init(
    String? olmAccount, {
    DeviceId? deviceId,
    String? pickleKey,
    String? dehydratedDeviceAlgorithm,
  }) async {
    ourDeviceId = deviceId ?? client.deviceID!;
    final isDehydratedDevice = dehydratedDeviceAlgorithm != null;
    await olmManager.init(
      olmAccount: olmAccount,
      deviceId: isDehydratedDevice ? deviceId : ourDeviceId,
      pickleKey: pickleKey,
      dehydratedDeviceAlgorithm: dehydratedDeviceAlgorithm,
    );

    if (!isDehydratedDevice) keyManager.startAutoUploadKeys();
  }

  Bootstrap bootstrap({void Function(Bootstrap)? onUpdate}) =>
      Bootstrap(encryption: this, onUpdate: onUpdate);

  void handleDeviceOneTimeKeysCount(
    Map<String, int>? countJson,
    List<String>? unusedFallbackKeyTypes,
  ) {
    runInRoot(
      () async => olmManager.handleDeviceOneTimeKeysCount(
        countJson,
        unusedFallbackKeyTypes,
      ),
    );
  }

  void onSync() {
    // ignore: discarded_futures
    keyVerificationManager.cleanup();
  }

  Future<void> handleToDeviceEvent(ToDeviceEvent event) async {
    if ([
      EventTypes.RoomKey,
      // Must be stored before the sync advances, nobody sends it again.
      EventTypes.RoomKeyBundle,
      EventTypes.RoomKeyBundleUnstable,
    ].contains(event.type)) {
      // a new room key. We need to handle this asap, before other
      // events in /sync are handled
      await keyManager.handleToDeviceEvent(event);
    }
    if ([
      EventTypes.RoomKeyRequest,
      EventTypes.ForwardedRoomKey,
    ].contains(event.type)) {
      // "just" room key request things. We don't need these asap, so we handle
      // them in the background
      runInRoot(() => keyManager.handleToDeviceEvent(event));
    }
    if (event.type == EventTypes.Dummy) {
      // the previous device just had to create a new olm session, due to olm session
      // corruption. We want to try to send it the last message we just sent it, if possible
      runInRoot(() => olmManager.handleToDeviceEvent(event));
    }
    if (event.type.startsWith('m.key.verification.')) {
      // some key verification event. No need to handle it now, we can easily
      // do this in the background

      runInRoot(() => keyVerificationManager.handleToDeviceEvent(event));
    }
    if (event.type.startsWith('m.secret.')) {
      // some ssss thing. We can do this in the background
      runInRoot(() => ssss.handleToDeviceEvent(event));
    }
    if (event.sender == client.userID) {
      // maybe we need to re-try SSSS secrets
      runInRoot(() => ssss.periodicallyRequestMissingCache());
    }
  }

  Future<void> handleEventUpdate(Event event, EventUpdateType type) async {
    if (type == EventUpdateType.history) {
      return;
    }
    if (event.type.startsWith('m.key.verification.') ||
        (event.type == EventTypes.Message &&
            event.content
                    .tryGet<String>('msgtype')
                    ?.startsWith('m.key.verification.') ==
                true)) {
      // "just" key verification, no need to do this in sync
      runInRoot(() => keyVerificationManager.handleEventUpdate(event));
    }
    if (event.senderId == client.userID && event.status.isSynced) {
      // maybe we need to re-try SSSS secrets
      runInRoot(() => ssss.periodicallyRequestMissingCache());
    }
    // Everyone who was invited may have got our current session in a key
    // bundle (MSC4268), so we must rotate it whenever someone leaves. In a
    // limited sync any membership but join may hide a join and leave, so we
    // rotate on all of them. The new session is only created on the next send.
    if (event.type == EventTypes.RoomMember &&
        event.stateKey != client.userID &&
        event.room.encrypted &&
        event.content['membership'] != 'join') {
      await keyManager.discardOutboundGroupSession(event.room.id);
    }
  }

  Future<ToDeviceEvent> decryptToDeviceEvent(ToDeviceEvent event) async {
    try {
      return await olmManager.decryptToDeviceEvent(event);
    } catch (e, s) {
      Logs().w(
        '[Vodozemac] Could not decrypt to device event from ${event.sender} with content: ${event.content}',
        e,
        s,
      );
      client.onEncryptionError.add(
        SdkError(exception: e is Exception ? e : Exception(e), stackTrace: s),
      );
      return event;
    }
  }

  Event decryptRoomEventSync(Event event) {
    if (event.type != EventTypes.Encrypted || event.redacted) {
      return event;
    }
    final content = event.parsedRoomEncryptedContent;
    if (event.type != EventTypes.Encrypted ||
        content.ciphertextMegolm == null) {
      return event;
    }
    Map<String, dynamic> decryptedPayload;
    var canRequestSession = false;
    String? sharedBy;
    try {
      if (content.algorithm != AlgorithmTypes.megolmV1AesSha2) {
        throw DecryptException(DecryptException.unknownAlgorithm);
      }
      final sessionId = content.sessionId;
      if (sessionId == null) {
        throw DecryptException(DecryptException.unknownSession);
      }

      final inboundGroupSession = keyManager.getInboundGroupSession(
        event.room.id,
        sessionId,
      );
      if (!(inboundGroupSession?.isValid ?? false)) {
        canRequestSession = true;
        throw DecryptException(DecryptException.unknownSession);
      }

      // decrypt errors here may mean we have a bad session key - others might have a better one
      canRequestSession = true;

      final decryptResult = inboundGroupSession!.inboundGroupSession!.decrypt(
        content.ciphertextMegolm!,
      );
      canRequestSession = false;

      // we can't have the key be an int, else json-serializing will fail, thus we need it to be a string
      final messageIndexKey = 'key-${decryptResult.messageIndex}';
      final messageIndexValue =
          '${event.eventId}|${event.originServerTs.millisecondsSinceEpoch}';
      final haveIndex = inboundGroupSession.indexes.containsKey(
        messageIndexKey,
      );
      if (haveIndex &&
          inboundGroupSession.indexes[messageIndexKey] != messageIndexValue) {
        Logs().e('[Decrypt] Could not decrypt due to a corrupted session.');
        throw DecryptException(DecryptException.channelCorrupted);
      }

      inboundGroupSession.indexes[messageIndexKey] = messageIndexValue;
      if (!haveIndex) {
        // now we persist the udpated indexes into the database.
        // the entry should always exist. In the case it doesn't, the following
        // line *could* throw an error. As that is a future, though, and we call
        // it un-awaited here, nothing happens, which is exactly the result we want
        client.database
            // ignore: discarded_futures
            .updateInboundGroupSessionIndexes(
              json.encode(inboundGroupSession.indexes),
              event.room.id,
              sessionId,
            )
            // ignore: discarded_futures
            .onError((e, _) => Logs().e('Ignoring error for updating indexes'));
      }
      decryptedPayload = json.decode(decryptResult.plaintext);
      sharedBy = inboundGroupSession.sharedBy;
    } catch (exception) {
      Logs().d('Could not decrypt event', exception);
      // alright, if this was actually by our own outbound group session, we might as well clear it
      if (exception.toString() != DecryptException.unknownSession &&
          (keyManager
                      .getOutboundGroupSession(event.room.id)
                      ?.outboundGroupSession
                      ?.sessionId ??
                  '') ==
              content.sessionId) {
        runInRoot(
          () async => keyManager.clearOrUseOutboundGroupSession(
            event.room.id,
            wipe: true,
          ),
        );
      }
      if (canRequestSession) {
        decryptedPayload = {
          // Copy, or the error fields below overwrite the caller's event.
          'content': event.content.copy(),
          'type': EventTypes.Encrypted,
        };
        decryptedPayload['content']['body'] = exception.toString();
        decryptedPayload['content']['msgtype'] = MessageTypes.BadEncrypted;
        decryptedPayload['content']['can_request_session'] = true;
      } else {
        decryptedPayload = {
          'content': <String, dynamic>{
            'msgtype': MessageTypes.BadEncrypted,
            'body': exception.toString(),
          },
          'type': EventTypes.Encrypted,
        };
      }
    }
    if (event.content['m.relates_to'] != null) {
      decryptedPayload['content']['m.relates_to'] =
          event.content['m.relates_to'];
    }
    return Event(
      content: decryptedPayload['content'],
      type: decryptedPayload['type'],
      senderId: event.senderId,
      eventId: event.eventId,
      room: event.room,
      originServerTs: event.originServerTs,
      // Stored with the event, so it survives a restart (MSC4268). Never take
      // it from the server.
      unsigned: {...?event.unsigned}
        ..remove(SessionKey.sharedByKey)
        ..addAll({SessionKey.sharedByKey: ?sharedBy}),
      stateKey: event.stateKey,
      status: event.status,
      originalSource: event,
    );
  }

  /// Decrypts [event] if it is encrypted.
  ///
  /// If the session is unknown, this by default fires off a key request in
  /// the background and returns the undecryptable event right away. Pass
  /// [waitForKeyBackupAndRetry] as `true` to instead await the online key backup
  /// lookup and retry decryption once before returning.
  Future<Event> decryptRoomEvent(
    Event event, {
    bool store = false,
    EventUpdateType updateType = EventUpdateType.timeline,
    bool waitForKeyBackupAndRetry = false,
  }) async {
    try {
      if (client.encryption == null ||
          event.type != EventTypes.Encrypted ||
          event.redacted) {
        return event;
      }
      final content = event.parsedRoomEncryptedContent;
      final sessionId = content.sessionId;
      if (sessionId != null &&
          !(keyManager
                  .getInboundGroupSession(event.room.id, sessionId)
                  ?.isValid ??
              false)) {
        await keyManager.loadInboundGroupSession(event.room.id, sessionId);
      }
      final encryptedEvent = event;
      event = decryptRoomEventSync(encryptedEvent);
      if (event.canRequestSessionKey) {
        await keyManager.maybeAutoRequest(
          event.room,
          sessionId!,
          content.senderKey,
          awaitRequest: waitForKeyBackupAndRetry,
        );
        if (waitForKeyBackupAndRetry) {
          event = decryptRoomEventSync(encryptedEvent);
        }
      }
      if (event.type != EventTypes.Encrypted && store) {
        await client.database.storeEventUpdate(
          event.room.id,
          event,
          updateType,
          client,
        );
      }
      return event;
    } catch (e, s) {
      Logs().e('[Decrypt] Could not decrpyt event', e, s);
      return event;
    }
  }

  /// Encrypts the given json payload and creates a send-ready m.room.encrypted
  /// payload. This will create a new outgoingGroupSession if necessary.
  Future<Map<String, dynamic>> encryptGroupMessagePayload(
    RoomId roomId,
    Map<String, dynamic> payload, {
    String type = EventTypes.Message,
  }) async {
    payload = copyMap(payload);
    final Map<String, dynamic>? mRelatesTo = payload.remove('m.relates_to');

    // Events which only contain a m.relates_to like reactions don't need to
    // be encrypted.
    const allowedUnencryptedRelationKeys = {'com.beeper.reaction.shortcode'};
    if (mRelatesTo != null &&
        payload.keys.every(allowedUnencryptedRelationKeys.contains)) {
      return {...payload, 'm.relates_to': mRelatesTo};
    }
    final room = client.getRoomById(roomId);
    if (room == null || !room.encrypted || !enabled) {
      return payload;
    }
    if (room.encryptionAlgorithm != AlgorithmTypes.megolmV1AesSha2) {
      throw ('Unknown encryption algorithm');
    }
    if (keyManager.getOutboundGroupSession(roomId)?.isValid != true) {
      await keyManager.loadOutboundGroupSession(roomId);
    }
    await keyManager.clearOrUseOutboundGroupSession(roomId);
    if (keyManager.getOutboundGroupSession(roomId)?.isValid != true) {
      await keyManager.createOutboundGroupSession(roomId);
    }
    final sess = keyManager.getOutboundGroupSession(roomId);
    if (sess?.isValid != true) {
      throw ('Unable to create new outbound group session');
    }
    // we clone the payload as we do not want to remove 'm.relates_to' from the
    // original payload passed into this function
    payload = payload.copy();
    final payloadContent = {
      'content': payload,
      'type': type,
      'room_id': roomId,
    };
    final encryptedPayload = <String, dynamic>{
      'algorithm': AlgorithmTypes.megolmV1AesSha2,
      'ciphertext': sess!.outboundGroupSession!.encrypt(
        json.encode(payloadContent),
      ),
      // device_id + sender_key should be removed at some point in future since
      // they're deprecated. Just left here for compatibility
      'device_id': client.deviceID,
      'sender_key': identityKey,
      'session_id': sess.outboundGroupSession!.sessionId,
      'm.relates_to': ?mRelatesTo,
    };
    await keyManager.storeOutboundGroupSession(roomId, sess);
    return encryptedPayload;
  }

  Future<Map<String, Map<String, Map<String, dynamic>>>> encryptToDeviceMessage(
    List<DeviceKeys> deviceKeys,
    String type,
    Map<String, dynamic> payload,
  ) async {
    return await olmManager.encryptToDeviceMessage(deviceKeys, type, payload);
  }

  Future<void> autovalidateMasterOwnKey() async {
    // check if we can set our own master key as verified, if it isn't yet
    final userId = client.userID;
    final masterKey = client.userDeviceKeys[userId]?.masterKey;
    if (masterKey != null &&
        userId != null &&
        !masterKey.directVerified &&
        masterKey.hasValidSignatureChain(onlyValidateUserIds: {userId})) {
      await masterKey.setVerified(true);
    }
  }

  Future<void> dispose() async {
    keyManager.dispose();
    await olmManager.dispose();
    keyVerificationManager.dispose();
  }
}

class DecryptException implements Exception {
  String cause;
  String? libolmMessage;
  DecryptException(this.cause, [this.libolmMessage]);

  @override
  String toString() =>
      cause + (libolmMessage != null ? ': $libolmMessage' : '');

  static const String notEnabled = 'Encryption is not enabled in your client.';
  static const String unknownAlgorithm = 'Unknown encryption algorithm.';
  static const String unknownSession =
      'The sender has not sent us the session key.';
  static const String channelCorrupted =
      'The secure channel with the sender was corrupted.';
  static const String unableToDecryptWithAnyOlmSession =
      'Unable to decrypt with any existing OLM session';
  static const String senderDoesntMatch =
      "Message was decrypted but sender doesn't match";
  static const String recipientDoesntMatch =
      "Message was decrypted but recipient doesn't match";
  static const String ownFingerprintDoesntMatch =
      "Message was decrypted but own fingerprint Key doesn't match";
  static const String isntSentForThisDevice =
      "The message isn't sent for this device";
  static const String unknownMessageType = 'Unknown message type';
  static const String decryptionFailed = 'Decryption failed';
  static const String invalidSenderDeviceKeys =
      "Message was decrypted but sender_device_keys don't match";
}
