// SPDX-FileCopyrightText: 2019-Present, 2020 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:matrix/matrix.dart';
import 'package:test/test.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import '../fake_client.dart';

void main() {
  group('Key Manager', tags: 'olm', () {
    Logs().level = Level.error;
    late Client client;

    setUpAll(() async {
      await vod.init(wasmPath: './pkg/', libraryPath: './rust/target/debug/');

      client = await getClient();
    });

    test('handle new m.room_key', () async {
      const validSessionId = 'ciM/JWTPrmiWPPZNkRLDPQYf9AW/I46bxyLSr+Bx5oU';
      const validSenderKey = 'JBG7ZaPn54OBC7TuIEiylW3BZ+7WcGQhFBPB9pogbAg';
      const sessionKey =
          'AgAAAAAQcQ6XrFJk6Prm8FikZDqfry/NbDz8Xw7T6e+/9Yf/q3YHIPEQlzv7IZMNcYb51ifkRzFejVvtphS7wwG2FaXIp4XS2obla14iKISR0X74ugB2vyb1AydIHE/zbBQ1ic5s3kgjMFlWpu/S3FQCnCrv+DPFGEt3ERGWxIl3Bl5X53IjPyVkz65oljz2TZESwz0GH/QFvyOOm8ci0q/gceaF3S7Dmafg3dwTKYwcA5xkcc+BLyrLRzB6Hn+oMAqSNSscnm4mTeT5zYibIhrzqyUTMWr32spFtI9dNR/RFSzfCw';

      client.encryption!.keyManager.clearInboundGroupSessions();
      var event = ToDeviceEvent(
        sender: UserId('@alice:example.com'),
        type: 'm.room_key',
        content: {
          'algorithm': AlgorithmTypes.megolmV1AesSha2,
          'room_id': '!726s6s6q:example.com',
          'session_id': validSessionId,
          'session_key': sessionKey,
        },
        encryptedContent: {'sender_key': validSenderKey},
      );
      await client.encryption!.keyManager.handleToDeviceEvent(event);
      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              RoomId('!726s6s6q:example.com'),
              validSessionId,
            ) !=
            null,
        true,
      );

      // `shared_history` is stored
      final shared = vod.GroupSession();
      await client.encryption!.keyManager.handleToDeviceEvent(
        ToDeviceEvent(
          sender: UserId('@alice:example.com'),
          type: 'm.room_key',
          content: {
            'algorithm': AlgorithmTypes.megolmV1AesSha2,
            'room_id': '!726s6s6q:example.com',
            'session_id': shared.sessionId,
            'session_key': shared.sessionKey,
            'shared_history': true,
          },
          encryptedContent: {'sender_key': validSenderKey},
          senderDeviceKeys: DeviceKeys.fromJson({
            'user_id': '@alice:example.com',
            'device_id': 'UNKNOWN',
            'algorithms': [AlgorithmTypes.olmV1Curve25519AesSha2],
            'keys': {
              'curve25519:UNKNOWN': validSenderKey,
              'ed25519:UNKNOWN': 'senderDeviceEd25519',
            },
          }, client),
        ),
      );
      final sharedSession = client.encryption!.keyManager
          .getInboundGroupSession(
            RoomId('!726s6s6q:example.com'),
            shared.sessionId,
          );
      expect(sharedSession?.sharedHistory, true);
      // MSC4147: ed25519 key from sender_device_keys
      expect(
        sharedSession?.senderClaimedKeys['ed25519'],
        'senderDeviceEd25519',
      );

      // now test a few invalid scenarios

      // not encrypted
      client.encryption!.keyManager.clearInboundGroupSessions();
      event = ToDeviceEvent(
        sender: UserId('@alice:example.com'),
        type: 'm.room_key',
        content: {
          'algorithm': AlgorithmTypes.megolmV1AesSha2,
          'room_id': '!726s6s6q:example.com',
          'session_id': validSessionId,
          'session_key': sessionKey,
        },
      );
      await client.encryption!.keyManager.handleToDeviceEvent(event);
      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              RoomId('!726s6s6q:example.com'),
              validSessionId,
            ) !=
            null,
        false,
      );
    });

    test('outbound group session', () async {
      const roomId = RoomId('!726s6s6q:example.com');
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        false,
      );
      var sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        true,
      );
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        true,
      );
      var inbound = client.encryption!.keyManager.getInboundGroupSession(
        roomId,
        sess.outboundGroupSession!.sessionId,
      );
      expect(inbound != null, true);
      expect(
        inbound!
            .allowedAtIndex['@alice:example.com']?['L+4+JCl8MD63dgo8z5Ta+9QAHXiANyOVSfgbHA5d3H8'],
        0,
      );
      expect(
        inbound
            .allowedAtIndex['@alice:example.com']?['wMIDhiQl5jEXQrTB03ePOSQfR8sA/KMrW0CIfFfXKEE'],
        0,
      );

      // rotate after too many messages
      for (final _ in Iterable.generate(300)) {
        sess.outboundGroupSession!.encrypt('some string');
      }
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        false,
      );

      // rotate if device is blocked
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      client
              .userDeviceKeys['@alice:example.com']!
              .deviceKeys['JLAFKJWSCS']!
              .blocked =
          true;
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        false,
      );
      client
              .userDeviceKeys['@alice:example.com']!
              .deviceKeys['JLAFKJWSCS']!
              .blocked =
          false;

      // lazy-create if it would rotate
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      final oldSessKey = sess.outboundGroupSession!.sessionKey;
      client
              .userDeviceKeys['@alice:example.com']!
              .deviceKeys['JLAFKJWSCS']!
              .blocked =
          true;
      await client.encryption!.keyManager.prepareOutboundGroupSession(roomId);
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        true,
      );
      expect(
        client.encryption!.keyManager
                .getOutboundGroupSession(roomId)!
                .outboundGroupSession!
                .sessionKey !=
            oldSessKey,
        true,
      );
      client
              .userDeviceKeys['@alice:example.com']!
              .deviceKeys['JLAFKJWSCS']!
              .blocked =
          false;

      // rotate if too far in the past
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      sess.creationTime = DateTime.now().subtract(Duration(days: 30));
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        false,
      );

      // rotate if user leaves
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      final room = client.getRoomById(roomId)!;
      room.partial = false;
      final member = room.getState('m.room.member', '@alice:example.com');
      member!.content['membership'] = 'leave';
      room.summary.mJoinedMemberCount = room.summary.mJoinedMemberCount! - 1;
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        false,
      );
      member.content['membership'] = 'join';
      room.summary.mJoinedMemberCount = room.summary.mJoinedMemberCount! + 1;

      // do not rotate if new device is added
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      sess.outboundGroupSession!.encrypt(
        'foxies',
      ); // so that the new device will have a different index
      client
          .userDeviceKeys['@alice:example.com']
          ?.deviceKeys['NEWDEVICE'] = DeviceKeys.fromJson({
        'user_id': '@alice:example.com',
        'device_id': 'NEWDEVICE',
        'algorithms': [
          AlgorithmTypes.olmV1Curve25519AesSha2,
          AlgorithmTypes.megolmV1AesSha2,
        ],
        'keys': {
          'curve25519:NEWDEVICE': 'bnKQp6pPW0l9cGoIgHpBoK5OUi4h0gylJ7upc4asFV8',
          'ed25519:NEWDEVICE': 'ZZhPdvWYg3MRpGy2MwtI+4MHXe74wPkBli5hiEOUi8Y',
        },
        'signatures': {
          '@alice:example.com': {
            'ed25519:NEWDEVICE':
                '94GSg8N9vNB8wyWHJtKaaX3MGNWPVOjBatJM+TijY6B1RlDFJT5Cl1h/tjr17AoQz0CDdOf6uFhrYsBkH1/ABg',
          },
        },
      }, client);
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        true,
      );
      inbound = client.encryption!.keyManager.getInboundGroupSession(
        roomId,
        sess.outboundGroupSession!.sessionId,
      );
      expect(
        inbound!
            .allowedAtIndex['@alice:example.com']?['L+4+JCl8MD63dgo8z5Ta+9QAHXiANyOVSfgbHA5d3H8'],
        0,
      );
      expect(
        inbound
            .allowedAtIndex['@alice:example.com']?['wMIDhiQl5jEXQrTB03ePOSQfR8sA/KMrW0CIfFfXKEE'],
        0,
      );
      expect(
        inbound
            .allowedAtIndex['@alice:example.com']?['bnKQp6pPW0l9cGoIgHpBoK5OUi4h0gylJ7upc4asFV8'],
        1,
      );

      // do not rotate if new user is added
      member.content['membership'] = 'leave';
      room.summary.mJoinedMemberCount = room.summary.mJoinedMemberCount! - 1;
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      member.content['membership'] = 'join';
      room.summary.mJoinedMemberCount = room.summary.mJoinedMemberCount! + 1;
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        true,
      );

      // force wipe
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
        wipe: true,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        false,
      );

      // rotate if history visibility changes and set `shared_history`
      void setHistoryVisibility(HistoryVisibility visibility) => room.setState(
        Event(
          type: EventTypes.HistoryVisibility,
          content: {'history_visibility': visibility.text},
          stateKey: '',
          eventId: EventId('\$history_visibility'),
          senderId: client.userID!,
          originServerTs: DateTime.now(),
          room: room,
        ),
      );
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(
              roomId,
              sess.outboundGroupSession!.sessionId,
            )
            ?.sharedHistory,
        true,
      );
      setHistoryVisibility(HistoryVisibility.joined);
      await client.encryption!.keyManager.clearOrUseOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId),
        null,
      );
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(
              roomId,
              sess.outboundGroupSession!.sessionId,
            )
            ?.sharedHistory,
        false,
      );
      setHistoryVisibility(HistoryVisibility.shared);

      // load from database
      sess = await client.encryption!.keyManager.createOutboundGroupSession(
        roomId,
      );
      client.encryption!.keyManager.clearOutboundGroupSessions();
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        false,
      );
      await client.encryption!.keyManager.loadOutboundGroupSession(roomId);
      expect(
        client.encryption!.keyManager.getOutboundGroupSession(roomId) != null,
        true,
      );
    });

    test('wipe outbound group session on leave in sync state', () async {
      const roomId = RoomId('!726s6s6q:example.com');
      final keyManager = client.encryption!.keyManager;
      await keyManager.createOutboundGroupSession(roomId);
      // Only in the database, like after a restart
      keyManager.clearOutboundGroupSessions();
      await client.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(
            join: {
              roomId: JoinedRoomUpdate(
                state: [
                  MatrixEvent(
                    senderId: UserId('@stranger:example.com'),
                    stateKey: '@stranger:example.com',
                    type: EventTypes.RoomMember,
                    eventId: EventId('\$leave'),
                    originServerTs: DateTime.now(),
                    content: {'membership': 'leave'},
                  ),
                ],
              ),
            },
          ),
        ),
      );
      expect(
        await client.database.getOutboundGroupSession(roomId, client.userID!),
        null,
      );
    });

    test('buildRoomKeyBundle', () {
      const roomId = RoomId('!726s6s6q:example.com');
      final session = {
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'sender_key': client.identityKey,
        'sender_claimed_keys': <String, String>{},
        'session_key': 'sessionKey',
      };
      final bundle = client.encryption!.keyManager.buildRoomKeyBundle(roomId, {
        'shared': {...session, 'shared_history': true},
        'notShared': session,
      });
      expect(bundle['room_keys']!.single['session_id'], 'shared');
      // Our own sessions get our ed25519 key, even if it was not stored.
      expect(bundle['room_keys']!.single['sender_claimed_keys'], {
        'ed25519': client.fingerprintKey,
      });
      expect(bundle['withheld']!.single['session_id'], 'notShared');
      expect(bundle['withheld']!.single['code'], 'm.history_not_shared');
    });

    test('inbound group session', () async {
      const roomId = RoomId('!726s6s6q:example.com');
      const sessionId = 'ciM/JWTPrmiWPPZNkRLDPQYf9AW/I46bxyLSr+Bx5oU';
      const senderKey = 'JBG7ZaPn54OBC7TuIEiylW3BZ+7WcGQhFBPB9pogbAg';
      final sessionContent = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': '!726s6s6q:example.com',
        'session_id': 'ciM/JWTPrmiWPPZNkRLDPQYf9AW/I46bxyLSr+Bx5oU',
        'session_key':
            'AgAAAAAQcQ6XrFJk6Prm8FikZDqfry/NbDz8Xw7T6e+/9Yf/q3YHIPEQlzv7IZMNcYb51ifkRzFejVvtphS7wwG2FaXIp4XS2obla14iKISR0X74ugB2vyb1AydIHE/zbBQ1ic5s3kgjMFlWpu/S3FQCnCrv+DPFGEt3ERGWxIl3Bl5X53IjPyVkz65oljz2TZESwz0GH/QFvyOOm8ci0q/gceaF3S7Dmafg3dwTKYwcA5xkcc+BLyrLRzB6Hn+oMAqSNSscnm4mTeT5zYibIhrzqyUTMWr32spFtI9dNR/RFSzfCw',
      };
      client.encryption!.keyManager.clearInboundGroupSessions();
      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              roomId,
              sessionId,
            ) !=
            null,
        false,
      );
      await client.encryption!.keyManager.setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        sessionContent,
      );
      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              roomId,
              sessionId,
            ) !=
            null,
        true,
      );

      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              roomId,
              sessionId,
            ) !=
            null,
        true,
      );

      client.encryption!.keyManager.clearInboundGroupSessions();
      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              roomId,
              sessionId,
            ) !=
            null,
        false,
      );
      await client.encryption!.keyManager.loadInboundGroupSession(
        roomId,
        sessionId,
      );
      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              roomId,
              sessionId,
            ) !=
            null,
        true,
      );

      client.encryption!.keyManager.clearInboundGroupSessions();
      expect(
        client.encryption!.keyManager.getInboundGroupSession(
              roomId,
              sessionId,
            ) !=
            null,
        false,
      );
    });

    test('setInboundGroupSession', () async {
      final session = vod.GroupSession();

      final inbound = vod.InboundGroupSession(session.sessionKey);

      final senderKey = client.identityKey;
      const roomId = RoomId('!someroom:example.org');
      final sessionId = inbound.sessionId;
      final room = Room(id: roomId, client: client);
      final nextSyncUpdateFuture = client.onSync.stream
          .firstWhere((update) => update.rooms != null)
          .timeout(const Duration(seconds: 5));
      client.rooms.add(room);
      // we build up an encrypted message so that we can test if it successfully decrypted afterwards
      await client.handleSync(
        SyncUpdate(
          nextBatch: '',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    Event(
                      senderId: UserId('@test:example.com'),
                      type: 'm.room.encrypted',
                      room: room,
                      eventId: EventId('12345'),
                      originServerTs: DateTime.now(),
                      content: {
                        'algorithm': AlgorithmTypes.megolmV1AesSha2,
                        'ciphertext': session.encrypt(
                          json.encode({
                            'type': 'm.room.message',
                            'content': {'msgtype': 'm.text', 'body': 'foxies'},
                          }),
                        ),
                        'device_id': client.deviceID,
                        'sender_key': client.identityKey,
                        'session_id': sessionId,
                      },
                      stateKey: '',
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      expect(room.lastEvent?.type, 'm.room.encrypted');
      // set a payload...
      var sessionPayload = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': roomId,
        'forwarding_curve25519_key_chain': [client.identityKey],
        'session_id': sessionId,
        'session_key': inbound.exportAt(1),
        'sender_key': senderKey,
        'sender_claimed_ed25519_key': client.fingerprintKey,
      };
      await client.encryption!.keyManager.setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        sessionPayload,
        forwarded: true,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.inboundGroupSession
            ?.firstKnownIndex,
        1,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.forwardingCurve25519KeyChain
            .length,
        1,
      );

      // not set one with a higher first known index, even if only the
      // database has the better one (e.g. after a restart)
      client.encryption!.keyManager.clearInboundGroupSessions();
      sessionPayload = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': roomId,
        'forwarding_curve25519_key_chain': [client.identityKey],
        'session_id': sessionId,
        'session_key': inbound.exportAt(2),
        'sender_key': senderKey,
        'sender_claimed_ed25519_key': client.fingerprintKey,
      };
      await client.encryption!.keyManager.setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        sessionPayload,
        forwarded: true,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.inboundGroupSession
            ?.firstKnownIndex,
        1,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.forwardingCurve25519KeyChain
            .length,
        1,
      );

      // set one with a lower first known index
      sessionPayload = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': roomId,
        'forwarding_curve25519_key_chain': [client.identityKey],
        'session_id': sessionId,
        'session_key': inbound.exportAt(0),
        'sender_key': senderKey,
        'sender_claimed_ed25519_key': client.fingerprintKey,
      };
      await client.encryption!.keyManager.setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        sessionPayload,
        forwarded: true,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.inboundGroupSession
            ?.firstKnownIndex,
        0,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.forwardingCurve25519KeyChain
            .length,
        1,
      );

      // not set one with a longer forwarding chain
      sessionPayload = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': roomId,
        'forwarding_curve25519_key_chain': [client.identityKey, 'beep'],
        'session_id': sessionId,
        'session_key': inbound.exportAt(0),
        'sender_key': senderKey,
        'sender_claimed_ed25519_key': client.fingerprintKey,
      };
      await client.encryption!.keyManager.setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        sessionPayload,
        forwarded: true,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.inboundGroupSession
            ?.firstKnownIndex,
        0,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.forwardingCurve25519KeyChain
            .length,
        1,
      );

      // set one with a shorter forwarding chain
      sessionPayload = <String, dynamic>{
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'room_id': roomId,
        'forwarding_curve25519_key_chain': [],
        'session_id': sessionId,
        'session_key': inbound.exportAt(0),
        'sender_key': senderKey,
        'sender_claimed_ed25519_key': client.fingerprintKey,
      };
      await client.encryption!.keyManager.setInboundGroupSession(
        roomId,
        sessionId,
        senderKey,
        sessionPayload,
        forwarded: true,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.inboundGroupSession
            ?.firstKnownIndex,
        0,
      );
      expect(
        client.encryption!.keyManager
            .getInboundGroupSession(roomId, sessionId)
            ?.forwardingCurve25519KeyChain
            .length,
        0,
      );

      // test that it decrypted the last event
      expect(room.lastEvent?.type, 'm.room.message');
      expect(room.lastEvent?.content['body'], 'foxies');

      // test if a fake sync has been performed to update the GUI and store the
      // decrypted last event
      final syncUpdate = await nextSyncUpdateFuture;
      expect(syncUpdate.rooms?.join?.containsKey(room.id), true);
    });

    for (final (type, body) in [
      (PollEventContent.endType, 'Poll has been ended'),
      ('org.example.custom', 'Unknown event org.example.custom'),
    ]) {
      test(
        'setInboundGroupSession decrypts last event of type $type',
        () async {
          final session = vod.GroupSession();
          final inbound = vod.InboundGroupSession(session.sessionKey);
          final roomId = RoomId('!$type:example.org');
          final sessionId = inbound.sessionId;
          final room = Room(id: roomId, client: client);
          client.rooms.add(room);
          await client.handleSync(
            SyncUpdate(
              nextBatch: '',
              rooms: RoomsUpdate(
                join: {
                  room.id: JoinedRoomUpdate(
                    timeline: TimelineUpdate(
                      events: [
                        MatrixEvent(
                          senderId: UserId('@test:example.com'),
                          type: EventTypes.Encrypted,
                          eventId: EventId('\$late'),
                          originServerTs: DateTime.now(),
                          content: {
                            'algorithm': AlgorithmTypes.megolmV1AesSha2,
                            'ciphertext': session.encrypt(
                              json.encode({'type': type, 'content': {}}),
                            ),
                            'device_id': client.deviceID,
                            'sender_key': client.identityKey,
                            'session_id': sessionId,
                          },
                        ),
                      ],
                    ),
                  ),
                },
              ),
            ),
          );
          expect(room.lastEvent?.type, EventTypes.Encrypted);

          await client.encryption!.keyManager
              .setInboundGroupSession(roomId, sessionId, client.identityKey, {
                'algorithm': AlgorithmTypes.megolmV1AesSha2,
                'room_id': roomId,
                'session_id': sessionId,
                'session_key': inbound.exportAt(0),
                'sender_key': client.identityKey,
                'sender_claimed_ed25519_key': client.fingerprintKey,
              }, forwarded: true);

          // No fallback lookup: the decrypted event is the preview and
          // localization renders it, unknown types included.
          expect(room.lastEvent?.type, type);
          expect(
            room.lastEvent?.calcLocalizedBody(
              const MatrixDefaultLocalizations(),
            ),
            body,
          );
        },
      );
    }

    test('Reused deviceID attack', () async {
      Logs().level = Level.warning;

      // Ensure the device came from sync
      expect(
        client.userDeviceKeys['@alice:example.com']?.deviceKeys['JLAFKJWSCS'] !=
            null,
        true,
      );

      // Alice removes her device
      client.userDeviceKeys['@alice:example.com']?.deviceKeys.remove(
        'JLAFKJWSCS',
      );

      // Alice adds her device with same device ID but different keys
      final oldResp =
          FakeMatrixApi.currentApi?.api['POST']?['/client/v3/keys/query'](null);
      FakeMatrixApi.currentApi?.api['POST']?['/client/v3/keys/query'] = (_) {
        oldResp['device_keys']['@alice:example.com']['JLAFKJWSCS'] = {
          'user_id': '@alice:example.com',
          'device_id': 'JLAFKJWSCS',
          'algorithms': [
            'm.olm.v1.curve25519-aes-sha2',
            'm.megolm.v1.aes-sha2',
          ],
          'keys': {
            'curve25519:JLAFKJWSCS':
                'WbwrNyD7nvtmcLQ0TTuVPFGJq6JznfjrVsjIpmBqvDw',
            'ed25519:JLAFKJWSCS': 'vl0d54pTVRcvBgUzoQFa8e6TldHWG9O8bh0iuIvgd/I',
          },
          'signatures': {
            '@alice:example.com': {
              'ed25519:JLAFKJWSCS':
                  's/L86jLa8BTroL8GsBeqO0gRLC3ZrSA7Gch6UoLI2SefC1+1ycmnP9UGbLPh3qBJOmlhczMpBLZwelg87qNNDA',
            },
          },
        };
        return oldResp;
      };
      client.userDeviceKeys['@alice:example.com']!.outdated = true;
      await client.updateUserDeviceKeys();
      expect(
        client.userDeviceKeys['@alice:example.com']?.deviceKeys['JLAFKJWSCS'],
        null,
      );
    });

    test('dispose client', () async {
      await client.dispose(closeDatabase: false);
    });
  });
}
