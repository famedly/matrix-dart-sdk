// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:matrix/matrix.dart';
import 'package:matrix/src/voip/models/call_options.dart';
import 'package:test/test.dart';

import 'fake_client.dart';
import 'webrtc_stub.dart';

class _RejoinRecordingBackend extends MeshBackend {
  final rejoined = <List<CallParticipant>>[];
  final participantsWhenRejoined = <List<CallParticipant>>[];

  @override
  Future<void> onRejoinedParticipant(
    GroupCallSession groupCall,
    List<CallParticipant> rejoined,
  ) async {
    this.rejoined.add(rejoined);
    participantsWhenRejoined.add(groupCall.participants);
  }
}

class _JoinRecordingBackend extends MeshBackend {
  final joined = <List<CallParticipant>>[];

  @override
  Future<void> onNewParticipant(
    GroupCallSession groupCall,
    List<CallParticipant> anyJoined,
  ) async => joined.add(anyJoined);
}

void main() {
  late Client matrix;
  late Room room;
  late VoIP voip;
  late MeshBackend backend;
  late GroupCallSession groupCall;

  group('MatrixRTC Event Stream Tests', () {
    Logs().level = Level.info;

    setUp(() async {
      matrix = await getClient();
      await matrix.abortSync();

      voip = VoIP(matrix, MockWebRTCDelegate());
      const id = RoomId('!calls:example.com');
      room = matrix.getRoomById(id)!;
      backend = MeshBackend();
    });

    tearDown(() async {
      if (voip.groupCalls.isNotEmpty) {
        for (final groupCall in voip.groupCalls.values.toList()) {
          try {
            await groupCall.leave();
          } catch (e) {
            // ignore errors during cleanup
          }
        }
      }
    });

    group('GroupCallStateChanged Events', () {
      test(
        'emits GroupCallStateChanged when transitioning through all states',
        () async {
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-2',
          );

          final events = <GroupCallStateChanged>[];
          groupCall.matrixRTCEventStream.stream
              .where((event) => event is GroupCallStateChanged)
              .cast<GroupCallStateChanged>()
              .listen(events.add);

          // Trigger state changes
          groupCall.setState(GroupCallState.initializingLocalCallFeed);
          groupCall.setState(GroupCallState.localCallFeedInitialized);
          groupCall.setState(GroupCallState.entered);

          await pumpEventQueue();

          expect(events.length, 3);
          expect(events[0].state, GroupCallState.initializingLocalCallFeed);
          expect(events[1].state, GroupCallState.localCallFeedInitialized);
          expect(events[2].state, GroupCallState.entered);
        },
      );
    });

    group('ParticipantsJoinEvent and ParticipantsLeftEvent', () {
      test('emits ParticipantsJoinEvent when participants join', () async {
        groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test-group-call-4',
        );

        await backend.initLocalStream(groupCall);
        groupCall.setState(GroupCallState.entered);

        room.setState(
          Event(
            room: room,
            eventId: EventId('123'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            content: {
              'memberships': [
                CallMembership(
                  userId: matrix.userID!,
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: matrix.deviceID!,
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: voip.currentSessionId,
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
            senderId: matrix.userID!,
            stateKey: matrix.userID,
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        final events = <ParticipantsJoinEvent>[];
        groupCall.matrixRTCEventStream.stream
            .where((event) => event is ParticipantsJoinEvent)
            .cast<ParticipantsJoinEvent>()
            .listen(events.add);

        room.setState(
          Event(
            room: room,
            eventId: EventId('1234'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            content: {
              'memberships': [
                CallMembership(
                  userId: UserId('@remoteuser:example.com'),
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: DeviceId('DEVICE123'),
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: 'remote-session-id',
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
            senderId: UserId('@remoteuser:example.com'),
            stateKey: '@remoteuser:example.com',
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        expect(events.length, 1);
        expect(events[0].participants.length, 1);
        expect(events[0].participants[0].userId, '@remoteuser:example.com');
        expect(events[0].participants[0].deviceId, 'DEVICE123');
      });

      test('emits ParticipantsLeftEvent when participants leave', () async {
        groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test-group-call-5',
        );

        // Initialize local stream
        await backend.initLocalStream(groupCall);
        groupCall.setState(GroupCallState.entered);

        // Add a participant first
        room.setState(
          Event(
            room: room,
            eventId: EventId('1234'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            senderId: UserId('@remoteuser:example.com'),
            stateKey: '@remoteuser:example.com',
            content: {
              'memberships': [
                CallMembership(
                  userId: UserId('@remoteuser:example.com'),
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: DeviceId('DEVICE123'),
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: 'remote-session-id',
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
          ),
        );

        await groupCall.onMemberStateChanged();

        final events = <ParticipantsLeftEvent>[];
        groupCall.matrixRTCEventStream.stream
            .where((event) => event is ParticipantsLeftEvent)
            .cast<ParticipantsLeftEvent>()
            .listen(events.add);

        // Remove the participant
        room.setState(
          Event(
            room: room,
            eventId: EventId('1234'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            senderId: UserId('@remoteuser:example.com'),
            stateKey: '@remoteuser:example.com',
            content: {'memberships': []},
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        expect(events.length, 1);
        expect(events[0].participants.length, 1);
        expect(events[0].participants[0].userId, '@remoteuser:example.com');
        expect(events[0].participants[0].deviceId, 'DEVICE123');
      });
      test(
        'a device rejoining under a new membershipId is reported as rejoined, not left and joined',
        () async {
          final rejoinBackend = _RejoinRecordingBackend();
          backend = rejoinBackend;
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-rejoin',
          );
          await backend.initLocalStream(groupCall);
          groupCall.setState(GroupCallState.entered);

          // left: true empties the user's memberships.
          void setRemoteMembership(
            String membershipId, {
            UserId userId = const UserId('@remoteuser:example.com'),
            DeviceId deviceId = const DeviceId('DEVICE123'),
            bool left = false,
          }) => room.setState(
            Event(
              room: room,
              eventId: EventId('$userId-$membershipId-$left'),
              originServerTs: DateTime.now(),
              type: EventTypes.GroupCallMember,
              senderId: userId,
              stateKey: userId,
              content: {
                'memberships': [
                  if (!left)
                    CallMembership(
                      userId: userId,
                      roomId: room.id,
                      callId: groupCall.groupCallId,
                      application: groupCall.application,
                      scope: groupCall.scope,
                      backend: backend,
                      deviceId: deviceId,
                      expiresTs: DateTime.now()
                          .add(Duration(hours: 1))
                          .millisecondsSinceEpoch,
                      membershipId: membershipId,
                      feeds: [],
                      voip: voip,
                    ).toJson(),
                ],
              },
            ),
          );
          const leaver = UserId('@leaver:example.com');

          setRemoteMembership('session-before-reload');
          setRemoteMembership('leaver-session', userId: leaver);
          await groupCall.onMemberStateChanged();

          final events = <MatrixRTCCallEvent>[];
          groupCall.matrixRTCEventStream.stream
              .where((e) => e is ParticipantsChangeEvent)
              .listen(events.add);

          // A renewal keeps the session.
          setRemoteMembership('session-before-reload');
          await groupCall.onMemberStateChanged();
          expect(rejoinBackend.rejoined, isEmpty);

          // The reload lands together with someone else leaving.
          setRemoteMembership('session-after-reload');
          setRemoteMembership('leaver-session', userId: leaver, left: true);
          await groupCall.onMemberStateChanged();
          await pumpEventQueue();

          expect(rejoinBackend.rejoined.single.single.deviceId, 'DEVICE123');
          expect(
            rejoinBackend.participantsWhenRejoined.single.map((p) => p.userId),
            isNot(contains(leaver)),
            reason: 'the leave is handled before the rejoin key send',
          );
          expect(
            events.whereType<ParticipantsJoinEvent>(),
            isEmpty,
            reason: 'the rejoined participant never left',
          );
          expect(
            events
                .whereType<ParticipantsLeftEvent>()
                .expand((e) => e.participants)
                .map((p) => p.userId),
            [leaver],
          );
          expect(
            groupCall.participants.map((p) => p.deviceId),
            contains('DEVICE123'),
          );
        },
      );

      test(
        'a backend without its own rejoin handling treats it as a join',
        () async {
          final joinBackend = _JoinRecordingBackend();
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            joinBackend,
            'm.call',
            'm.room',
            'test-group-call-rejoin-default',
          );
          final rejoined = [
            CallParticipant(
              voip,
              userId: UserId('@remoteuser:example.com'),
              deviceId: DeviceId('DEVICE123'),
            ),
          ];

          await joinBackend.onRejoinedParticipant(groupCall, rejoined);

          expect(joinBackend.joined, [rejoined]);
        },
      );
    });

    group('CallAddedEvent, CallRemovedEvent, and CallReplacedEvent', () {
      test('emits CallAddedEvent when a call is added', () async {
        groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test-group-call-7',
        );

        final events = <CallAddedEvent>[];
        groupCall.matrixRTCEventStream.stream
            .where((event) => event is CallAddedEvent)
            .cast<CallAddedEvent>()
            .listen(events.add);

        await backend.initLocalStream(groupCall);
        groupCall.setState(GroupCallState.entered);

        room.setState(
          Event(
            room: room,
            eventId: EventId('local-123'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            content: {
              'memberships': [
                CallMembership(
                  userId: matrix.userID!,
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: matrix.deviceID!,
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: voip.currentSessionId,
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
            senderId: matrix.userID!,
            stateKey: matrix.userID,
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        room.setState(
          Event(
            room: room,
            eventId: EventId('remote-call-add-123'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            senderId: UserId('@zane:example.com'),
            stateKey: '@zane:example.com',
            content: {
              'memberships': [
                CallMembership(
                  userId: UserId('@zane:example.com'),
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: DeviceId('ZANEDEVICE'),
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: 'zane-session-id',
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        expect(events.length, 1);
        expect(events[0].call.remoteUserId, '@zane:example.com');
        expect(events[0].call.remoteDeviceId, 'ZANEDEVICE');
        expect(events[0].call.groupCallId, groupCall.groupCallId);
      });

      test('emits CallRemovedEvent when a call is removed', () async {
        groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test-group-call-8',
        );

        await backend.initLocalStream(groupCall);
        groupCall.setState(GroupCallState.entered);

        room.setState(
          Event(
            room: room,
            eventId: EventId('local-456'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            content: {
              'memberships': [
                CallMembership(
                  userId: matrix.userID!,
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: matrix.deviceID!,
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: voip.currentSessionId,
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
            senderId: matrix.userID!,
            stateKey: matrix.userID,
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        room.setState(
          Event(
            room: room,
            eventId: EventId('remote-call-remove-456'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            senderId: UserId('@zoe:example.com'),
            stateKey: '@zoe:example.com',
            content: {
              'memberships': [
                CallMembership(
                  userId: UserId('@zoe:example.com'),
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: DeviceId('ZOEDEVICE'),
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: 'zoe-session-id',
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        final events = <CallRemovedEvent>[];
        groupCall.matrixRTCEventStream.stream
            .where((event) => event is CallRemovedEvent)
            .cast<CallRemovedEvent>()
            .listen(events.add);

        final call = voip.calls.values.firstWhere(
          (c) =>
              c.remoteUserId == '@zoe:example.com' &&
              c.groupCallId == groupCall.groupCallId,
        );

        await call.hangup(reason: CallErrorCode.userHangup);
        await pumpEventQueue();

        expect(events.length, 1);
        expect(events[0].call.remoteUserId, '@zoe:example.com');
        expect(events[0].call.remoteDeviceId, 'ZOEDEVICE');
      });

      test('emits CallReplacedEvent when a call is replaced', () async {
        groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test-group-call-9',
        );

        final events = <CallReplacedEvent>[];
        groupCall.matrixRTCEventStream.stream
            .where((event) => event is CallReplacedEvent)
            .cast<CallReplacedEvent>()
            .listen(events.add);

        await backend.initLocalStream(groupCall);
        groupCall.setState(GroupCallState.entered);

        room.setState(
          Event(
            room: room,
            eventId: EventId('local-789'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            content: {
              'memberships': [
                CallMembership(
                  userId: matrix.userID!,
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: matrix.deviceID!,
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: voip.currentSessionId,
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
            senderId: matrix.userID!,
            stateKey: matrix.userID,
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        room.setState(
          Event(
            room: room,
            eventId: EventId('remote-call-replace-789'),
            originServerTs: DateTime.now(),
            type: EventTypes.GroupCallMember,
            senderId: UserId('@zara:example.com'),
            stateKey: '@zara:example.com',
            content: {
              'memberships': [
                CallMembership(
                  userId: UserId('@zara:example.com'),
                  roomId: room.id,
                  callId: groupCall.groupCallId,
                  application: groupCall.application,
                  scope: groupCall.scope,
                  backend: backend,
                  deviceId: DeviceId('ZARADEVICE'),
                  expiresTs: DateTime.now()
                      .add(Duration(hours: 1))
                      .millisecondsSinceEpoch,
                  membershipId: 'zara-session-id-1',
                  feeds: [],
                  voip: voip,
                ).toJson(),
              ],
            },
          ),
        );

        await groupCall.onMemberStateChanged();
        await pumpEventQueue();

        final existingCall = voip.calls.values.firstWhere(
          (c) =>
              c.remoteUserId == '@zara:example.com' &&
              c.groupCallId == groupCall.groupCallId,
        );

        final replacementCall = voip.createNewCall(
          CallOptions(
            callId: VoIP.customTxid ?? 'replacement-call-id',
            room: room,
            voip: voip,
            dir: CallDirection.kOutgoing,
            localPartyId: voip.currentSessionId,
            groupCallId: groupCall.groupCallId,
            type: CallType.kVideo,
            iceServers: [],
          ),
        );
        replacementCall.remoteUserId = UserId('@zara:example.com');
        replacementCall.remoteDeviceId = DeviceId('ZARADEVICE');

        existingCall.onCallReplaced.add(replacementCall);
        await pumpEventQueue();

        expect(events.length, 1);
        expect(events[0].existingCall.callId, existingCall.callId);
        expect(events[0].replacementCall.callId, replacementCall.callId);
        expect(events[0].existingCall.remoteUserId, '@zara:example.com');
        expect(events[0].replacementCall.remoteUserId, '@zara:example.com');
      });
    });

    group('GroupCallStreamAdded, Removed, and Replaced Events', () {
      test(
        'emits GroupCallStreamAdded when user media stream is added',
        () async {
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-10',
          );

          final events = <GroupCallStreamAdded>[];
          groupCall.matrixRTCEventStream.stream
              .where((event) => event is GroupCallStreamAdded)
              .cast<GroupCallStreamAdded>()
              .listen(events.add);

          await backend.initLocalStream(groupCall);
          await pumpEventQueue();

          expect(events.length, 1);
          expect(events[0].type, GroupCallStreamType.userMedia);
        },
      );

      test(
        'emits GroupCallStreamAdded when screenshare stream is added',
        () async {
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-11',
          );

          final events = <GroupCallStreamAdded>[];
          groupCall.matrixRTCEventStream.stream
              .where((event) => event is GroupCallStreamAdded)
              .cast<GroupCallStreamAdded>()
              .listen(events.add);

          await backend.initLocalStream(groupCall);
          groupCall.setState(GroupCallState.entered);

          await backend.setScreensharingEnabled(groupCall, true, '');
          await pumpEventQueue();

          expect(events.last.type, GroupCallStreamType.screenshare);
        },
      );

      test('emits GroupCallStreamRemoved when stream is removed', () async {
        groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test-group-call-12',
        );

        final addedEvents = <GroupCallStreamAdded>[];
        final removedEvents = <GroupCallStreamRemoved>[];

        groupCall.matrixRTCEventStream.stream
            .where((event) => event is GroupCallStreamAdded)
            .cast<GroupCallStreamAdded>()
            .listen(addedEvents.add);

        groupCall.matrixRTCEventStream.stream
            .where((event) => event is GroupCallStreamRemoved)
            .cast<GroupCallStreamRemoved>()
            .listen(removedEvents.add);

        await backend.initLocalStream(groupCall);
        groupCall.setState(GroupCallState.entered);

        await backend.setScreensharingEnabled(groupCall, true, '');
        await pumpEventQueue();

        await backend.setScreensharingEnabled(groupCall, false, '');
        await pumpEventQueue();

        expect(removedEvents.last.type, GroupCallStreamType.screenshare);
      });
    });

    group('GroupCallActiveSpeakerChanged Event', () {
      test(
        'emits GroupCallActiveSpeakerChanged when active speaker changes',
        () async {
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-14',
          );

          final events = <GroupCallActiveSpeakerChanged>[];
          groupCall.matrixRTCEventStream.stream
              .where((event) => event is GroupCallActiveSpeakerChanged)
              .cast<GroupCallActiveSpeakerChanged>()
              .listen(events.add);

          room.setState(
            Event(
              room: room,
              eventId: EventId('local-membership'),
              originServerTs: DateTime.now(),
              type: EventTypes.GroupCallMember,
              senderId: room.client.userID!,
              stateKey: room.client.userID,
              content: {
                'memberships': [
                  CallMembership(
                    userId: room.client.userID!,
                    roomId: room.id,
                    callId: groupCall.groupCallId,
                    application: groupCall.application,
                    scope: groupCall.scope,
                    backend: backend,
                    deviceId: room.client.deviceID!,
                    expiresTs: DateTime.now()
                        .add(Duration(hours: 1))
                        .millisecondsSinceEpoch,
                    membershipId: 'local-session-id',
                    feeds: [],
                    voip: voip,
                  ).toJson(),
                ],
              },
            ),
          );

          const remoteUserId = UserId('@zach:example.com');
          const remoteDeviceId = DeviceId('ZACHDEVICE');

          room.setState(
            Event(
              room: room,
              eventId: EventId('remote-member-1'),
              originServerTs: DateTime.now(),
              type: EventTypes.GroupCallMember,
              senderId: remoteUserId,
              stateKey: remoteUserId,
              content: {
                'memberships': [
                  CallMembership(
                    userId: remoteUserId,
                    roomId: room.id,
                    callId: groupCall.groupCallId,
                    application: groupCall.application,
                    scope: groupCall.scope,
                    backend: backend,
                    deviceId: remoteDeviceId,
                    expiresTs: DateTime.now()
                        .add(Duration(hours: 1))
                        .millisecondsSinceEpoch,
                    membershipId: 'remote-session-id-1',
                    feeds: [],
                    voip: voip,
                  ).toJson(),
                ],
              },
            ),
          );

          await groupCall.enter();
          await pumpEventQueue();

          final call = voip.calls.values.firstWhere(
            (c) =>
                c.remoteUserId == remoteUserId &&
                c.groupCallId == groupCall.groupCallId,
          );

          await call.onSDPStreamMetadataReceived(
            SDPStreamMetadata({
              'remote-stream-id': SDPStreamPurpose(
                purpose: SDPStreamMetadataPurpose.Usermedia,
                audio_muted: false,
                video_muted: false,
              ),
            }),
          );

          final mockRemoteStream = MockMediaStream(
            'remote-stream-id',
            'remote',
          );
          final mockPeerConnection = call.pc as MockRTCPeerConnection;
          mockPeerConnection.mockAudioLevel = 0.8;

          if (mockPeerConnection.onTrack != null) {
            mockPeerConnection.onTrack!(
              MockRTCTrackEvent(
                track: MockMediaStreamTrack(),
                streams: [mockRemoteStream],
              ),
            );
          }

          await pumpEventQueue();
          // Keep the 6-second delay as it's likely testing timer-based active speaker detection
          await Future.delayed(Duration(seconds: 6));

          expect(events.length, 1);
          expect(events[0].participant.userId, remoteUserId);
          expect(events[0].participant.deviceId, remoteDeviceId);
        },
      );
    });

    group('GroupCallLocalMutedChanged Event', () {
      test(
        'emits GroupCallLocalMutedChanged for audio and video mute/unmute',
        () async {
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-15',
          );

          final events = <GroupCallLocalMutedChanged>[];
          groupCall.matrixRTCEventStream.stream
              .where((event) => event is GroupCallLocalMutedChanged)
              .cast<GroupCallLocalMutedChanged>()
              .listen(events.add);

          await backend.initLocalStream(groupCall);
          groupCall.setState(GroupCallState.entered);

          // Test audio muting
          await backend.setDeviceMuted(
            groupCall,
            true,
            MediaInputKind.audioinput,
          );
          await pumpEventQueue();

          expect(events.length, 1);
          expect(events[0].muted, true);
          expect(events[0].kind, MediaInputKind.audioinput);

          // Test video muting
          await backend.setDeviceMuted(
            groupCall,
            true,
            MediaInputKind.videoinput,
          );
          await pumpEventQueue();

          expect(events.length, 2);
          expect(events[1].muted, true);
          expect(events[1].kind, MediaInputKind.videoinput);

          // Test audio unmuting
          await backend.setDeviceMuted(
            groupCall,
            false,
            MediaInputKind.audioinput,
          );
          await pumpEventQueue();

          expect(events.length, 3);
          expect(events[2].muted, false);
          expect(events[2].kind, MediaInputKind.audioinput);

          // Test video unmuting
          await backend.setDeviceMuted(
            groupCall,
            false,
            MediaInputKind.videoinput,
          );
          await pumpEventQueue();

          expect(events.length, 4);
          expect(events[3].muted, false);
          expect(events[3].kind, MediaInputKind.videoinput);

          // Verify all events have correct MediaInputKind
          final audioEvents = events
              .where((e) => e.kind == MediaInputKind.audioinput)
              .toList();
          final videoEvents = events
              .where((e) => e.kind == MediaInputKind.videoinput)
              .toList();

          expect(audioEvents.length, 2);
          expect(videoEvents.length, 2);
          expect(audioEvents[0].muted, true);
          expect(audioEvents[1].muted, false);
          expect(videoEvents[0].muted, true);
          expect(videoEvents[1].muted, false);
        },
      );
    });

    group('GroupCallLocalScreenshareStateChanged Event', () {
      test(
        'emits GroupCallLocalScreenshareStateChanged when screenshare is enabled and disabled',
        () async {
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-19',
          );

          final events = <GroupCallLocalScreenshareStateChanged>[];
          groupCall.matrixRTCEventStream.stream
              .where((event) => event is GroupCallLocalScreenshareStateChanged)
              .cast<GroupCallLocalScreenshareStateChanged>()
              .listen(events.add);

          await backend.initLocalStream(groupCall);
          groupCall.setState(GroupCallState.entered);

          await backend.setScreensharingEnabled(groupCall, true, '');
          await pumpEventQueue();

          expect(events.length, 1);
          expect(events[0].screensharing, true);

          await backend.setScreensharingEnabled(groupCall, false, '');
          await pumpEventQueue();

          expect(events.length, 2);
          expect(events[1].screensharing, false);
        },
      );
    });

    group('Event Stream Integration Tests', () {
      test('multiple event types can be emitted in sequence', () async {
        groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test-group-call-23',
        );

        final allEvents = <MatrixRTCCallEvent>[];
        groupCall.matrixRTCEventStream.stream.listen(allEvents.add);

        await backend.initLocalStream(groupCall);
        groupCall.setState(GroupCallState.entered);
        await backend.setDeviceMuted(
          groupCall,
          true,
          MediaInputKind.audioinput,
        );
        await backend.setDeviceMuted(
          groupCall,
          true,
          MediaInputKind.videoinput,
        );
        await pumpEventQueue();

        expect(allEvents.length, 6);

        final stateChangedEvents = allEvents
            .whereType<GroupCallStateChanged>()
            .toList();
        final streamAddedEvents = allEvents
            .whereType<GroupCallStreamAdded>()
            .toList();
        final mutedChangedEvents = allEvents
            .whereType<GroupCallLocalMutedChanged>()
            .toList();

        expect(stateChangedEvents.length, 3);
        expect(streamAddedEvents.length, 1);
        expect(mutedChangedEvents.length, 2);

        expect(allEvents[0], isA<GroupCallStateChanged>());
        expect(
          (allEvents[0] as GroupCallStateChanged).state,
          GroupCallState.initializingLocalCallFeed,
        );
        expect(allEvents[1], isA<GroupCallStreamAdded>());
        expect(
          (allEvents[1] as GroupCallStreamAdded).type,
          GroupCallStreamType.userMedia,
        );
        expect(allEvents[2], isA<GroupCallStateChanged>());
        expect(
          (allEvents[2] as GroupCallStateChanged).state,
          GroupCallState.localCallFeedInitialized,
        );
        expect(allEvents[3], isA<GroupCallStateChanged>());
        expect(
          (allEvents[3] as GroupCallStateChanged).state,
          GroupCallState.entered,
        );
        expect(allEvents[4], isA<GroupCallLocalMutedChanged>());
        expect(
          (allEvents[4] as GroupCallLocalMutedChanged).kind,
          MediaInputKind.audioinput,
        );
        expect((allEvents[4] as GroupCallLocalMutedChanged).muted, true);
        expect(allEvents[5], isA<GroupCallLocalMutedChanged>());
        expect(
          (allEvents[5] as GroupCallLocalMutedChanged).kind,
          MediaInputKind.videoinput,
        );
        expect((allEvents[5] as GroupCallLocalMutedChanged).muted, true);
      });

      test(
        'event stream supports multiple listeners and filtering by event type',
        () async {
          groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test-group-call-24',
          );

          final allEvents1 = <MatrixRTCCallEvent>[];
          final allEvents2 = <MatrixRTCCallEvent>[];
          final stateChangedEvents = <GroupCallStateChanged>[];
          final streamAddedEvents = <GroupCallStreamAdded>[];
          final mutedChangedEvents = <GroupCallLocalMutedChanged>[];

          groupCall.matrixRTCEventStream.stream.listen(allEvents1.add);
          groupCall.matrixRTCEventStream.stream.listen(allEvents2.add);

          groupCall.matrixRTCEventStream.stream
              .where((e) => e is GroupCallStateChanged)
              .cast<GroupCallStateChanged>()
              .listen(stateChangedEvents.add);
          groupCall.matrixRTCEventStream.stream
              .where((e) => e is GroupCallStreamAdded)
              .cast<GroupCallStreamAdded>()
              .listen(streamAddedEvents.add);
          groupCall.matrixRTCEventStream.stream
              .where((e) => e is GroupCallLocalMutedChanged)
              .cast<GroupCallLocalMutedChanged>()
              .listen(mutedChangedEvents.add);

          await backend.initLocalStream(groupCall);
          groupCall.setState(GroupCallState.entered);
          await backend.setDeviceMuted(
            groupCall,
            true,
            MediaInputKind.audioinput,
          );
          await pumpEventQueue();

          expect(allEvents1.length, 5);
          expect(allEvents2.length, 5);
          expect(stateChangedEvents.length, 3);
          expect(streamAddedEvents.length, 1);
          expect(mutedChangedEvents.length, 1);

          expect(
            stateChangedEvents.length +
                streamAddedEvents.length +
                mutedChangedEvents.length,
            allEvents1.length,
          );

          expect(stateChangedEvents.map((e) => e.state).toList(), [
            GroupCallState.initializingLocalCallFeed,
            GroupCallState.localCallFeedInitialized,
            GroupCallState.entered,
          ]);
          expect(streamAddedEvents[0].type, GroupCallStreamType.userMedia);
          expect(mutedChangedEvents[0].kind, MediaInputKind.audioinput);
          expect(mutedChangedEvents[0].muted, true);
        },
      );
    });
  });
}
