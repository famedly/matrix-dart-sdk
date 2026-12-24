// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/src/voip/models/call_options.dart';
import 'package:matrix/src/voip/models/delayed_event_canceller.dart';
import 'package:matrix/src/voip/models/voip_id.dart';
import 'package:test/test.dart';
import 'package:webrtc_interface/webrtc_interface.dart';

import 'fake_client.dart';
import 'webrtc_stub.dart';

class MockMutatingGroupCallSession extends GroupCallSession {
  MockMutatingGroupCallSession({
    required super.client,
    required super.room,
    required super.voip,
    required super.backend,
    required super.groupCallId,
    required super.application,
    required super.scope,
    this.onMemberStateChangedHook,
  });

  final FutureOr<void> Function()? onMemberStateChangedHook;
  int onMemberStateChangedCalls = 0;

  @override
  Future<void> onMemberStateChanged() async {
    onMemberStateChangedCalls++;
    await onMemberStateChangedHook?.call();
  }
}

class HeldDisposeBackend extends MeshBackend {
  final release = Completer<void>();

  @override
  Future<void> dispose(GroupCallSession groupCall) async {
    await release.future;
    await super.dispose(groupCall);
  }
}

/// Holds enter() before the local stream exists, like a permission prompt.
class HeldInitBackend extends MeshBackend {
  final release = Completer<void>();

  @override
  Future<WrappedMediaStream?> initLocalStream(
    GroupCallSession groupCall, {
    WrappedMediaStream? stream,
  }) async {
    await release.future;
    return super.initLocalStream(groupCall, stream: stream);
  }
}

class CallbackDelegate extends MockWebRTCDelegate {
  Future<void> Function(GroupCallSession)? onNew;
  Future<void> Function(GroupCallSession)? onEnded;

  @override
  Future<void> handleNewGroupCall(GroupCallSession groupCall) async =>
      onNew?.call(groupCall);

  @override
  Future<void> handleGroupCallEnded(GroupCallSession groupCall) async =>
      onEnded?.call(groupCall);
}

/// Re-enters onMemberStateChanged from preShareKey like LiveKitBackend does.
class ReentrantPreShareKeyBackend extends MeshBackend {
  Completer<void>? hold;

  @override
  Future<void> preShareKey(GroupCallSession groupCall) async {
    await hold?.future;
    await groupCall.onMemberStateChanged();
  }
}

class ParticipantsAtJoinBackend extends MeshBackend {
  List<CallParticipant>? participantsAtJoin;

  @override
  Future<void> onNewParticipant(
    GroupCallSession groupCall,
    List<CallParticipant> anyJoined,
  ) async {
    participantsAtJoin = groupCall.participants;
  }
}

void main() {
  late Client matrix;
  late Room room;
  late VoIP voip;
  group('Call tests', () {
    Logs().level = Level.info;
    setUp(() async {
      matrix = await getClient();
      await matrix.abortSync();

      voip = VoIP(matrix, MockWebRTCDelegate());
      VoIP.customTxid = '1234';
      const id = RoomId('!calls:example.com');
      room = matrix.getRoomById(id)!;
    });

    test('Test call methods', () async {
      final call = CallSession(
        CallOptions(
          callId: '1234',
          type: CallType.kVoice,
          dir: CallDirection.kOutgoing,
          localPartyId: '4567',
          voip: voip,
          room: room,
          iceServers: [],
        ),
      );
      await call.sendInviteToCall(
        room,
        '1234',
        1234,
        '4567',
        'sdp',
        txid: '1234',
      );
      await call.sendAnswerCall(room, '1234', 'sdp', '4567', txid: '1234');
      await call.sendCallCandidates(room, '1234', '4567', [], txid: '1234');
      await call.sendSelectCallAnswer(
        room,
        '1234',
        '4567',
        '6789',
        txid: '1234',
      );
      await call.sendCallReject(room, '1234', '4567', txid: '1234');
      await call.sendCallNegotiate(
        room,
        '1234',
        1234,
        '4567',
        'sdp',
        txid: '1234',
      );
      await call.sendHangupCall(
        room,
        '1234',
        '4567',
        'userHangup',
        txid: '1234',
      );
      await call.sendAssertedIdentity(
        room,
        '1234',
        '4567',
        AssertedIdentity()
          ..displayName = 'name'
          ..id = 'some_id',
        txid: '1234',
      );
      await call.sendCallReplaces(
        room,
        '1234',
        '4567',
        CallReplaces(),
        txid: '1234',
      );
      await call.sendSDPStreamMetadataChanged(
        room,
        '1234',
        '4567',
        SDPStreamMetadata({}),
        txid: '1234',
      );
    });

    test('Call lifetime and age', () async {
      expect(voip.currentCID, null);
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': '1702472924955oq1uQbNAfU7wAaEA',
                        'party_id': 'DPCIPPBGPO',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('newevent'),
                      originServerTs: DateTime.utc(1969),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await Future.delayed(Duration(seconds: 2));
      // confirm that no call got created after 3 seconds, which is
      // expected in this case because the originTs was old asf
      expect(voip.currentCID, null);

      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      unsigned: {'age': 60001},
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': 'unsignedTsInvalidCall',
                        'party_id': 'DPCIPPBGPO',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('newevent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await Future.delayed(Duration(seconds: 2));
      // confirm that no call got created after 3 seconds, which is
      // expected in this case because age was older than lifetime
      expect(voip.currentCID, null);
    });
    test('Call connection and hanging up', () async {
      expect(voip.currentCID, null);
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': 'originTsValidCall',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerInviteEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.candidates',
                      content: {
                        'call_id': 'originTsValidCall',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'candidates': [
                          {
                            'candidate':
                                'candidate:01UDP2122252543uwu50184typhost',
                            'sdpMid': '0',
                            'sdpMLineIndex': 0,
                          },
                          {
                            'candidate':
                                'candidate:31TCP2105524479uwu9typhosttcptypeactive',
                            'sdpMid': '0',
                            'sdpMLineIndex': 0,
                          },
                        ],
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerCallCandidatesEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      while (voip.currentCID !=
          VoipId(roomId: room.id, callId: 'originTsValidCall')) {
        // call invite looks valid, call should be created now :D
        await Future.delayed(Duration(milliseconds: 50));
        Logs().d('Waiting for currentCID to update');
      }
      expect(
        voip.currentCID,
        VoipId(roomId: room.id, callId: 'originTsValidCall'),
      );
      final call = voip.calls[voip.currentCID]!;
      expect(call.state, CallState.kRinging);
      await call.answer(txid: '1234');

      call.pc!.onIceGatheringState!.call(
        RTCIceGatheringState.RTCIceGatheringStateComplete,
      );
      // we send them manually anyway because our stub sends empty list of
      // candidates
      await call.sendCallCandidates(room, 'originTsValidCall', 'GHTYAJCE', [
        {
          'candidate': 'candidate:0 1 UDP 2122252543 uwu 50184 typ host',
          'sdpMid': '0',
          'sdpMLineIndex': 0,
        },
        {
          'candidate':
              'candidate:3 1 TCP 2105524479 uwu 9 typ host tcptype active',
          'sdpMid': '0',
          'sdpMLineIndex': 0,
        },
      ], txid: '1234');

      expect(call.state, CallState.kConnecting);

      // caller sends select answer
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.select_answer',
                      content: {
                        'call_id': 'originTsValidCall',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'lifetime': 10000,
                        'selected_party_id': 'GHTYAJCE',
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerSelectAnswerEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );

      call.pc!.onIceConnectionState!.call(
        RTCIceConnectionState.RTCIceConnectionStateChecking,
      );
      call.pc!.onIceConnectionState!.call(
        RTCIceConnectionState.RTCIceConnectionStateConnected,
      );
      // just to make sure there are no errors after running functions
      // that are supposed to run once iceConnectionState is connected
      await Future.delayed(Duration(seconds: 2));

      expect(call.state, CallState.kConnected);

      await call.hangup(reason: CallErrorCode.userHangup);
      expect(call.state, CallState.kEnded);
      expect(voip.currentCID, null);
    });

    test('Call answered elsewhere', () async {
      expect(voip.currentCID, null);
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': 'answer_elseWhere',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerInviteEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.candidates',
                      content: {
                        'call_id': 'answer_elseWhere',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'candidates': [
                          {
                            'candidate':
                                'candidate:01UDP2122252543uwu50184typhost',
                            'sdpMid': '0',
                            'sdpMLineIndex': 0,
                          },
                          {
                            'candidate':
                                'candidate:31TCP2105524479uwu9typhosttcptypeactive',
                            'sdpMid': '0',
                            'sdpMLineIndex': 0,
                          },
                        ],
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerCallCandidatesEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      while (voip.currentCID !=
          VoipId(roomId: room.id, callId: 'answer_elseWhere')) {
        // call invite looks valid, call should be created now :D
        await Future.delayed(Duration(milliseconds: 50));
        Logs().d('Waiting for currentCID to update');
      }
      expect(
        voip.currentCID,
        VoipId(roomId: room.id, callId: 'answer_elseWhere'),
      );
      final call = voip.calls[voip.currentCID]!;
      expect(call.state, CallState.kRinging);

      // caller sends select answer
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.select_answer',
                      content: {
                        'call_id': 'answer_elseWhere',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'lifetime': 10000,
                        'selected_party_id':
                            'not_us', // selected some other device for answer
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerSelectAnswerEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      // wait for select answer to end the call
      await Future.delayed(Duration(seconds: 2));
      // call ended because answered elsewhere
      expect(call.state, CallState.kEnded);
      expect(voip.currentCID, null);
    });

    test('Reject incoming call', () async {
      expect(voip.currentCID, null);
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': 'reject_call',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerInviteEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.candidates',
                      content: {
                        'call_id': 'reject_call',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'candidates': [
                          {
                            'candidate':
                                'candidate:01UDP2122252543uwu50184typhost',
                            'sdpMid': '0',
                            'sdpMLineIndex': 0,
                          },
                          {
                            'candidate':
                                'candidate:31TCP2105524479uwu9typhosttcptypeactive',
                            'sdpMid': '0',
                            'sdpMLineIndex': 0,
                          },
                        ],
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerCallCandidatesEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      while (voip.currentCID !=
          VoipId(roomId: room.id, callId: 'reject_call')) {
        // call invite looks valid, call should be created now :D
        await Future.delayed(Duration(milliseconds: 50));
        Logs().d('Waiting for currentCID to update');
      }
      expect(voip.currentCID, VoipId(roomId: room.id, callId: 'reject_call'));
      final call = voip.calls[voip.currentCID]!;
      expect(call.state, CallState.kRinging);

      await call.reject();

      // call ended because answered elsewhere
      expect(call.state, CallState.kEnded);
      expect(voip.currentCID, null);
    });

    test('Glare after invite was sent', () async {
      expect(voip.currentCID, null);
      final firstCall = await voip.inviteToCall(
        room,
        CallType.kVoice,
        userId: UserId('@alice:testing.com'),
      );
      await firstCall.pc!.onRenegotiationNeeded!.call();
      expect(firstCall.state, CallState.kInviteSent);
      // KABOOM YOU JUST GLARED
      await Future.delayed(Duration(seconds: 3));
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': 'zzzz_glare_2nd_call',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerInviteEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await Future.delayed(Duration(seconds: 3));
      expect(
        voip.currentCID,
        VoipId(roomId: room.id, callId: firstCall.callId),
      );
      await firstCall.hangup(reason: CallErrorCode.userBusy);
    });
    test('Glare before invite was sent', () async {
      expect(voip.currentCID, null);
      final firstCall = await voip.inviteToCall(
        room,
        CallType.kVoice,
        userId: UserId('@alice:testing.com'),
      );
      expect(firstCall.state, CallState.kCreateOffer);
      // KABOOM YOU JUST GLARED, but this tiem you were still preparing your call
      // so just cancel that instead
      await Future.delayed(Duration(seconds: 3));
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': 'zzzz_glare_2nd_call',
                        'party_id': 'GHTYAJCE_caller',
                        'version': '1',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('callerInviteEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );
      await Future.delayed(Duration(seconds: 3));
      expect(
        voip.currentCID,
        VoipId(roomId: room.id, callId: 'zzzz_glare_2nd_call'),
      );
    });

    test('getFamedlyCallEvents sort order', () {
      room.setState(
        Event(
          content: {
            'memberships': [
              CallMembership(
                userId: UserId('@test1:example.com'),
                callId: '1111',
                backend: MeshBackend(),
                deviceId: DeviceId('1111'),
                expiresTs: DateTime.now()
                    .add(Duration(hours: 12))
                    .millisecondsSinceEpoch,
                roomId: room.id,
                membershipId: voip.currentSessionId,
                voip: voip,
              ).toJson(),
            ],
          },
          type: EventTypes.GroupCallMember,
          eventId: EventId('asdfasdf'),
          senderId: UserId('@test1:example.com'),
          originServerTs: DateTime.now().add(Duration(hours: 12)),
          room: room,
          stateKey: '@test1:example.com',
        ),
      );
      room.setState(
        Event(
          content: {
            'memberships': [
              CallMembership(
                userId: UserId('@test2:example.com'),
                callId: '1111',
                backend: MeshBackend(),
                deviceId: DeviceId('1111'),
                expiresTs: DateTime.now().millisecondsSinceEpoch,
                roomId: room.id,
                membershipId: voip.currentSessionId,
                voip: voip,
              ).toJson(),
            ],
          },
          type: EventTypes.GroupCallMember,
          eventId: EventId('asdfasdf'),
          senderId: UserId('@test2:example.com'),
          originServerTs: DateTime.now(),
          room: room,
          stateKey: '@test2:example.com',
        ),
      );
      room.setState(
        Event(
          content: {
            'memberships': [
              CallMembership(
                userId: UserId('@test2.0:example.com'),
                callId: '1111',
                backend: MeshBackend(),
                deviceId: DeviceId('1111'),
                expiresTs: DateTime.now().millisecondsSinceEpoch,
                roomId: room.id,
                membershipId: voip.currentSessionId,
                voip: voip,
              ).toJson(),
            ],
          },
          type: EventTypes.GroupCallMember,
          eventId: EventId('asdfasdf'),
          senderId: UserId('@test2.0:example.com'),
          originServerTs: DateTime.now(),
          room: room,
          stateKey: '@test2.0:example.com',
        ),
      );
      room.setState(
        Event(
          content: {
            'memberships': [
              CallMembership(
                userId: UserId('@test3:example.com'),
                callId: '1111',
                backend: MeshBackend(),
                deviceId: DeviceId('1111'),
                expiresTs: DateTime.now()
                    .subtract(Duration(hours: 1))
                    .millisecondsSinceEpoch,
                roomId: room.id,
                membershipId: voip.currentSessionId,
                voip: voip,
              ).toJson(),
            ],
          },
          type: EventTypes.GroupCallMember,
          eventId: EventId('asdfasdf'),
          senderId: UserId('@test3:example.com'),
          originServerTs: DateTime.now().subtract(Duration(hours: 1)),
          room: room,
          stateKey: '@test3:example.com',
        ),
      );
      expect(
        room.getFamedlyCallEvents(voip).entries.elementAt(0).key,
        '@test3:example.com',
      );
      expect(
        room.getFamedlyCallEvents(voip).entries.elementAt(1).key,
        '@test2:example.com',
      );
      expect(
        room.getFamedlyCallEvents(voip).entries.elementAt(2).key,
        '@test2.0:example.com',
      );
      expect(
        room.getFamedlyCallEvents(voip).entries.elementAt(3).key,
        '@test1:example.com',
      );
      expect(
        room.getCallMembershipsFromRoom(voip).entries.elementAt(0).key,
        '@test3:example.com',
      );
      expect(
        room.getCallMembershipsFromRoom(voip).entries.elementAt(1).key,
        '@test2:example.com',
      );
      expect(
        room.getCallMembershipsFromRoom(voip).entries.elementAt(2).key,
        '@test2.0:example.com',
      );
      expect(
        room.getCallMembershipsFromRoom(voip).entries.elementAt(3).key,
        '@test1:example.com',
      );
    });

    test('Enabling group calls', () async {
      // users default is 0 and so group calls not enabled
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123a'),
          content: {
            'events': {EventTypes.GroupCallMember: 100},
            'state_default': 50,
            'users_default': 0,
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.canJoinGroupCall, false);
      expect(room.groupCallsEnabledForEveryone, false);

      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123a'),
          content: {
            'events': {EventTypes.GroupCallMember: 27},
            'state_default': 50,
            'users_default': 49,
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.canJoinGroupCall, true);
      expect(room.groupCallsEnabledForEveryone, true);

      // state_default 50 and user_default 0, use enableGroupCall
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123'),
          content: {
            'state_default': 50,
            'users': {'@test:fakeServer.notExisting': 100},
            'users_default': 0,
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.canJoinGroupCall, true); // because admin
      expect(room.groupCallsEnabledForEveryone, false);
      await room.enableGroupCalls();
      expect(room.canJoinGroupCall, true);
      expect(room.groupCallsEnabledForEveryone, true);

      // state_default 50 and user_default unspecified, use enableGroupCall
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123'),
          content: {
            'state_default': 50,
            'users': {'@test:fakeServer.notExisting': 100},
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );

      expect(room.canJoinGroupCall, true); // because admin
      expect(room.groupCallsEnabledForEveryone, false);
      await room.enableGroupCalls();
      expect(room.canJoinGroupCall, true);
      expect(room.groupCallsEnabledForEveryone, true);

      // state_default is 0 so users should be able to send state events
      room.setState(
        Event(
          senderId: UserId('@test:example.com'),
          type: 'm.room.power_levels',
          room: room,
          eventId: EventId('123'),
          content: {
            'state_default': 0,
            'users': {'@test:fakeServer.notExisting': 100},
          },
          originServerTs: DateTime.now(),
          stateKey: '',
        ),
      );
      expect(room.canJoinGroupCall, true);
      expect(room.groupCallsEnabledForEveryone, true);
    });

    test('group call participants count', () {
      room.setState(
        Event(
          senderId: UserId('@test1:example.com'),
          type: EventTypes.GroupCallMember,
          room: room,
          eventId: EventId('1234177'),
          content: {
            'memberships': [
              CallMembership(
                userId: UserId('@test1:example.com'),
                callId: 'participants_count',
                backend: MeshBackend(),
                deviceId: DeviceId('1111'),
                expiresTs: DateTime.now()
                    .subtract(Duration(hours: 1))
                    .millisecondsSinceEpoch,
                roomId: room.id,
                membershipId: voip.currentSessionId,
                voip: voip,
              ).toJson(),
            ],
          },
          originServerTs: DateTime.now(),
          stateKey: '@test1:example.com',
        ),
      );

      expect(room.groupCallParticipantCount('participants_count', voip), 0);
      expect(room.hasActiveGroupCall(voip), false);

      room.setState(
        Event(
          senderId: UserId('@test2:example.com'),
          type: EventTypes.GroupCallMember,
          room: room,
          eventId: EventId('1234177'),
          content: {
            'memberships': [
              CallMembership(
                userId: UserId('@test2:example.com'),
                callId: 'participants_count',
                backend: MeshBackend(),
                deviceId: DeviceId('1111'),
                expiresTs: DateTime.now()
                    .add(Duration(hours: 1))
                    .millisecondsSinceEpoch,
                roomId: room.id,
                membershipId: voip.currentSessionId,
                voip: voip,
              ).toJson(),
            ],
          },
          originServerTs: DateTime.now(),
          stateKey: '@test2:example.com',
        ),
      );
      expect(room.groupCallParticipantCount('participants_count', voip), 1);
      expect(room.hasActiveGroupCall(voip), true);

      room.setState(
        Event(
          senderId: UserId('@test3:example.com'),
          type: EventTypes.GroupCallMember,
          room: room,
          eventId: EventId('1231234124123'),
          content: {
            'memberships': [
              CallMembership(
                userId: UserId('@test3:example.com'),
                callId: 'participants_count',
                backend: MeshBackend(),
                deviceId: DeviceId('1111'),
                expiresTs: DateTime.now().millisecondsSinceEpoch,
                roomId: room.id,
                membershipId: voip.currentSessionId,
                voip: voip,
              ).toJson(),
            ],
          },
          originServerTs: DateTime.now(),
          stateKey: '@test3:example.com',
        ),
      );

      expect(room.groupCallParticipantCount('participants_count', voip), 2);
      expect(room.hasActiveGroupCall(voip), true);
    });

    group('application-agnostic membership tests', () {
      test('CallMembership equality does not depend on application field', () {
        final expiresTs = DateTime.now()
            .add(Duration(hours: 1))
            .millisecondsSinceEpoch;

        final mem1 = CallMembership(
          userId: UserId('@alice:example.com'),
          callId: 'test_eq_call',
          backend: MeshBackend(),
          deviceId: DeviceId('DEVICE_A'),
          expiresTs: expiresTs,
          roomId: room.id,
          membershipId: 'session1',
          voip: voip,
          application: 'm.call',
          scope: 'm.room',
        );
        final mem2 = CallMembership(
          userId: UserId('@alice:example.com'),
          callId: 'test_eq_call',
          backend: MeshBackend(),
          deviceId: DeviceId('DEVICE_A'),
          expiresTs: expiresTs,
          roomId: room.id,
          membershipId: 'session1',
          voip: voip,
          application: 'com.custom.app',
          scope: 'm.room',
        );

        expect(mem1, equals(mem2));
      });

      test(
        'onMemberStateChanged counts participants regardless of their application',
        () async {
          final groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            MeshBackend(),
            'm.call',
            'm.room',
            'test_app_agnostic',
          );
          await MeshBackend().initLocalStream(groupCall);
          groupCall.setState(GroupCallState.entered);

          room.setState(
            Event(
              room: room,
              eventId: EventId('local_mem_app_test'),
              originServerTs: DateTime.now(),
              type: EventTypes.GroupCallMember,
              content: {
                'memberships': [
                  CallMembership(
                    userId: matrix.userID!,
                    roomId: room.id,
                    callId: 'test_app_agnostic',
                    application: 'm.call',
                    scope: 'm.room',
                    backend: MeshBackend(),
                    deviceId: matrix.deviceID!,
                    expiresTs: DateTime.now()
                        .add(Duration(hours: 1))
                        .millisecondsSinceEpoch,
                    membershipId: voip.currentSessionId,
                    voip: voip,
                  ).toJson(),
                ],
              },
              senderId: matrix.userID!,
              stateKey: matrix.userID,
            ),
          );

          // Remote user joins with a different application value
          room.setState(
            Event(
              room: room,
              eventId: EventId('remote_mem_app_test'),
              originServerTs: DateTime.now(),
              type: EventTypes.GroupCallMember,
              content: {
                'memberships': [
                  CallMembership(
                    userId: UserId('@remoteuser:example.com'),
                    roomId: room.id,
                    callId: 'test_app_agnostic',
                    application: 'com.example.upgraded',
                    scope: 'm.room',
                    backend: MeshBackend(),
                    deviceId: DeviceId('REMOTE_DEVICE'),
                    expiresTs: DateTime.now()
                        .add(Duration(hours: 1))
                        .millisecondsSinceEpoch,
                    membershipId: 'remoteSession',
                    voip: voip,
                  ).toJson(),
                ],
              },
              senderId: UserId('@remoteuser:example.com'),
              stateKey: '@remoteuser:example.com',
            ),
          );

          await groupCall.onMemberStateChanged();

          expect(groupCall.participants.length, 2);
          expect(
            groupCall.participants.any((p) => p.userId == matrix.userID!),
            isTrue,
          );
          expect(
            groupCall.participants.any(
              (p) => p.userId == '@remoteuser:example.com',
            ),
            isTrue,
          );
        },
      );

      test(
        'onNewParticipant already sees the joiners among the participants',
        () async {
          final backend = ParticipantsAtJoinBackend();
          final groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            backend,
            'm.call',
            'm.room',
            'test_joiner_keys',
          );
          await backend.initLocalStream(groupCall);
          groupCall.setState(GroupCallState.entered);

          for (final (userId, deviceId) in [
            (matrix.userID!, matrix.deviceID!),
            (UserId('@joiner:example.com'), DeviceId('JOINER_DEVICE')),
          ]) {
            room.setState(
              Event(
                room: room,
                eventId: EventId('mem_$deviceId'),
                originServerTs: DateTime.now(),
                type: EventTypes.GroupCallMember,
                content: {
                  'memberships': [
                    CallMembership(
                      userId: userId,
                      roomId: room.id,
                      callId: 'test_joiner_keys',
                      application: 'm.call',
                      scope: 'm.room',
                      backend: MeshBackend(),
                      deviceId: deviceId,
                      expiresTs: DateTime.now()
                          .add(Duration(hours: 1))
                          .millisecondsSinceEpoch,
                      membershipId: 'session_$deviceId',
                      voip: voip,
                    ).toJson(),
                  ],
                },
                senderId: userId,
                stateKey: userId,
              ),
            );
          }

          await groupCall.onMemberStateChanged();

          expect(
            backend.participantsAtJoin?.map((p) => p.deviceId),
            contains('JOINER_DEVICE'),
          );
        },
      );

      test(
        'sendMemberStateEvent resend loop keeps firing after call is entered',
        () async {
          final shortTimerVoip = VoIP(
            matrix,
            MockWebRTCDelegate(),
            timeouts: CallTimeouts(
              updateExpireTsTimerDuration: Duration(milliseconds: 50),
            ),
          );

          final groupCall = GroupCallSession.withAutoGenId(
            room,
            shortTimerVoip,
            MeshBackend(),
            'm.call',
            'm.room',
            'test_resend_timer',
          );

          FakeMatrixApi.calledEndpoints.clear();

          await groupCall.enter();

          // 1 send from enter() itself
          final countAfterEnter = FakeMatrixApi.calledEndpoints.entries
              .where((e) => e.key.contains('/state/com.famedly.call.member/'))
              .fold<int>(0, (sum, e) => sum + e.value.length);

          // Wait long enough for the 50ms timer to fire at least twice more
          await Future.delayed(Duration(milliseconds: 200));

          final countAfterWait = FakeMatrixApi.calledEndpoints.entries
              .where((e) => e.key.contains('/state/com.famedly.call.member/'))
              .fold<int>(0, (sum, e) => sum + e.value.length);

          // The periodic timer should have fired and called sendMemberStateEvent
          // at least twice beyond the initial call from enter()
          expect(countAfterWait, greaterThan(countAfterEnter + 1));

          await groupCall.leave();
        },
      );

      test(
        'delayed event canceller is cleaned up when removeFamedlyCallMemberEvent is called',
        () async {
          const callId = 'test_delayed_cleanup';

          // Simulate a delayed event canceller that was set up for this call
          voip.delayedEventCancellers['${room.id}|$callId|m.room'] =
              DelayedEventCanceller(
                delayId: 'fake_delayed_event_id',
                restartTimer: Timer.periodic(
                  Duration(hours: 1),
                  (_) {}, // intentionally long; will be cancelled
                ),
              );

          expect(
            voip.delayedEventCancellers.containsKey(
              '${room.id}|$callId|m.room',
            ),
            isTrue,
          );

          // removeFamedlyCallMemberEvent will try to cancel the delayed event
          // via manageDelayedEvent. Since the fake client doesn't support the
          // msc4140 endpoint, that call throws and the catch block removes the
          // canceller from the map.
          await room.removeFamedlyCallMemberEvent(callId, voip);

          expect(
            voip.delayedEventCancellers.containsKey(
              '${room.id}|$callId|m.room',
            ),
            isFalse,
          );
        },
      );

      test(
        'delayed leave heartbeat stops when the delayed event is gone (M_NOT_FOUND)',
        () async {
          const callId = 'test_delayed_not_found';

          // advertise msc4140 support via the cached versions response
          await matrix.database.cacheCustomObject('get_versions', {
            'versions': ['v1.1', 'v1.2', 'v1.11'],
            'unstable_features': {'org.matrix.msc4140': true},
          });

          final api = FakeMatrixApi.currentApi!;
          // no already scheduled delayed events
          api.api['GET']!['/client/unstable/org.matrix.msc4140/delayed_events'] =
              (req) => {'delayed_events': []};
          // the delayed leave state event returns a known delay id
          api.api['PUT']!['/client/v3/rooms/${Uri.encodeComponent(room.id)}/state/${Uri.encodeComponent(EventTypes.GroupCallMember)}/${Uri.encodeComponent(matrix.userID!)}?org.matrix.msc4140.delay=400'] =
              (req) => {'delay_id': 'faildelayid'};
          // every restart heartbeat fails because the delayed event is gone
          var restartCalls = 0;
          api.api['POST']!['/client/unstable/org.matrix.msc4140/delayed_events/faildelayid/restart'] =
              (req) {
                restartCalls++;
                return {
                  'errcode': 'M_NOT_FOUND',
                  'error': 'Delayed event not found',
                };
              };

          final shortTimerVoip = VoIP(
            matrix,
            MockWebRTCDelegate(),
            timeouts: CallTimeouts(
              delayedEventApplyLeave: Duration(milliseconds: 400),
              delayedEventRestart: Duration(milliseconds: 50),
            ),
          );

          await room.setFamedlyCallMemberEvent(
            {'memberships': []},
            shortTimerVoip,
            callId,
          );

          expect(
            shortTimerVoip.delayedEventCancellers.containsKey(
              '${room.id}|$callId|m.room',
            ),
            isTrue,
          );

          // let the heartbeat fire; the M_NOT_FOUND response must stop the
          // timer and remove the canceller instead of throwing unhandled
          // errors forever
          await Future.delayed(Duration(milliseconds: 300));

          expect(shortTimerVoip.delayedEventCancellers, isEmpty);
          expect(restartCalls, 1);
        },
      );

      test(
        'application change mid-call: sendMemberStateEvent still works and loop continues',
        () async {
          final shortTimerVoip = VoIP(
            matrix,
            MockWebRTCDelegate(),
            timeouts: CallTimeouts(
              updateExpireTsTimerDuration: Duration(milliseconds: 50),
            ),
          );

          const callId = 'test_app_upgrade';

          // Set up our own membership with application = 'm.call'
          room.setState(
            Event(
              room: room,
              eventId: EventId('own_mem_before_upgrade'),
              originServerTs: DateTime.now(),
              type: EventTypes.GroupCallMember,
              content: {
                'memberships': [
                  CallMembership(
                    userId: matrix.userID!,
                    roomId: room.id,
                    callId: callId,
                    application: 'm.call',
                    scope: 'm.room',
                    backend: MeshBackend(),
                    deviceId: matrix.deviceID!,
                    expiresTs: DateTime.now()
                        .add(Duration(hours: 1))
                        .millisecondsSinceEpoch,
                    membershipId: shortTimerVoip.currentSessionId,
                    voip: shortTimerVoip,
                  ).toJson(),
                ],
              },
              senderId: matrix.userID!,
              stateKey: matrix.userID,
            ),
          );

          final groupCall = GroupCallSession.withAutoGenId(
            room,
            shortTimerVoip,
            MeshBackend(),
            'm.call',
            'm.room',
            callId,
          );

          await groupCall.enter();
          expect(groupCall.state, GroupCallState.entered);

          // Simulate application upgrade
          groupCall.application = 'com.example.upgraded';

          FakeMatrixApi.calledEndpoints.clear();

          // sendMemberStateEvent should still succeed after the application change
          await expectLater(groupCall.sendMemberStateEvent(), completes);

          // Resend timer should still be firing with the updated application
          await Future.delayed(Duration(milliseconds: 200));

          final stateEventCalls = FakeMatrixApi.calledEndpoints.entries
              .where((e) => e.key.contains('/state/com.famedly.call.member/'))
              .fold<int>(0, (sum, e) => sum + e.value.length);

          // At least the explicit sendMemberStateEvent() call plus timer firings
          expect(stateEventCalls, greaterThan(1));

          await groupCall.leave();
        },
      );
    });

    group('delayed leave', () {
      const unstable = '/_matrix/client/unstable/org.matrix.msc4140';
      const unrecognized = {'errcode': 'M_UNRECOGNIZED', 'error': 'Unknown'};
      const notFound = {'errcode': 'M_NOT_FOUND', 'error': 'Not found'};

      late VoIP delayedVoip;

      /// Responses for the delayed events endpoints
      late (int, Map<String, Object?>) scheduleResponse;
      late (int, Map<String, Object?>) listResponse;
      late (int, Map<String, Object?>) actionResponse;

      /// The requests which change something, in order
      late List<http.Request> requests;

      bool isLegacyLeave(http.Request request) =>
          request.url.queryParameters.containsKey('org.matrix.msc4140.delay');
      Iterable<String> paths() => requests.map((request) => request.url.path);

      Future<void> join() => room.setFamedlyCallMemberEvent(
        {'memberships': []},
        delayedVoip,
        'delayed_leave',
      );

      setUp(() async {
        requests = [];
        scheduleResponse = (200, {'delay_id': 'delay1'});
        listResponse = (200, {'delayed_events': <Object?>[]});
        actionResponse = (200, {});
        delayedVoip = VoIP(
          matrix,
          MockWebRTCDelegate(),
          timeouts: CallTimeouts(
            delayedEventApplyLeave: Duration(milliseconds: 400),
            delayedEventRestart: Duration(milliseconds: 50),
          ),
        );
        addTearDown(() {
          for (final canceller in delayedVoip.delayedEventCancellers.values) {
            canceller.restartTimer.cancel();
          }
        });
        await matrix.database.cacheCustomObject('get_versions', {
          'versions': ['v1.11'],
          'unstable_features': {'org.matrix.msc4140': true},
        });
        matrix.httpClient = MockClient((request) async {
          final path = request.url.path;
          if (request.method != 'GET') requests.add(request);
          final (statusCode, body) = switch (path) {
            _ when path.contains('/delayed_event/') => scheduleResponse,
            _ when path.endsWith('/delayed_events') => listResponse,
            _ when path.contains('/delayed_events/') => actionResponse,
            _ when isLegacyLeave(request) => (200, {'delay_id': 'legacy'}),
            _ => (200, {'event_id': r'$event'}),
          };
          return http.Response(jsonEncode(body), statusCode);
        });
      });

      test('is scheduled with the dedicated endpoint before joining', () async {
        await join();
        final [leave, membership] = requests;
        expect(
          leave.url.path,
          startsWith(
            '$unstable/rooms/${Uri.encodeComponent(room.id)}/delayed_event/${EventTypes.GroupCallMember}/',
          ),
        );
        expect(jsonDecode(leave.body), {
          'delay_ms': 400,
          'state_key': matrix.userID,
          'content': {'memberships': []},
        });
        expect(membership.url.path, contains('/state/'));
        expect(isLegacyLeave(membership), false);
        expect(
          delayedVoip.delayedEventCancellers.values.single.delayId,
          'delay1',
        );
      });

      test('falls back to the delay parameter on older homeservers', () async {
        scheduleResponse = (404, unrecognized);
        await join();
        expect(requests.where(isLegacyLeave).length, 1);
        expect(
          delayedVoip.delayedEventCancellers.values.single.delayId,
          'legacy',
        );
      });

      test('cancels leftovers and ignores finalised ones', () async {
        listResponse = (
          200,
          {
            'delayed_events': [
              {
                'delay_id': 'old',
                'room_id': room.id,
                'type': EventTypes.GroupCallMember,
                'state_key': matrix.userID,
                'delay_ms': 400,
                'delayed_since_ts': 1,
                'content': <String, Object?>{},
              },
            ],
          },
        );
        actionResponse = (409, {'errcode': 'M_UNKNOWN', 'error': 'Sent'});
        await join();
        expect(paths().first, '$unstable/delayed_events/old/cancel');
        expect(delayedVoip.delayedEventCancellers, isNotEmpty);
      });

      test('is skipped if too many events are scheduled', () async {
        scheduleResponse = (
          429,
          {'errcode': 'M_LIMIT_EXCEEDED', 'error': 'Too many delayed events'},
        );
        await join();
        expect(paths().last, contains('/state/'));
        expect(requests.where(isLegacyLeave), isEmpty);
        expect(delayedVoip.delayedEventCancellers, isEmpty);
      });

      test('does not need the listing endpoint', () async {
        listResponse = (404, unrecognized);
        await join();
        expect(delayedVoip.delayedEventCancellers, isNotEmpty);
      });

      for (final response in [
        (404, notFound),
        (409, {'errcode': 'M_UNKNOWN', 'error': 'Already sent'}),
      ]) {
        test('heartbeat stops on status ${response.$1}', () async {
          await join();
          actionResponse = response;
          await Future.delayed(Duration(milliseconds: 250));
          expect(delayedVoip.delayedEventCancellers, isEmpty);
          expect(
            paths().where((path) => path.endsWith('/delay1/restart')).length,
            1,
          );
        });
      }
    });

    group('leaving and rejoining', () {
      String ownMemberStatePath() =>
          '/client/v3/rooms/${Uri.encodeComponent(room.id)}/state/${Uri.encodeComponent(EventTypes.GroupCallMember)}/${Uri.encodeComponent(matrix.userID!)}';

      void setMemberships(UserId userId, List<CallMembership> memberships) =>
          room.setState(
            Event(
              room: room,
              eventId: EventId('mem_${userId}_${memberships.length}'),
              originServerTs: DateTime.now(),
              type: EventTypes.GroupCallMember,
              content: {
                'memberships': memberships.map((m) => m.toJson()).toList(),
              },
              senderId: userId,
              stateKey: userId,
            ),
          );

      CallMembership membership(
        UserId userId,
        DeviceId deviceId,
        String callId, {
        String? membershipId,
      }) => CallMembership(
        userId: userId,
        roomId: room.id,
        callId: callId,
        application: 'm.call',
        scope: 'm.room',
        backend: MeshBackend(),
        deviceId: deviceId,
        expiresTs: DateTime.now()
            .add(Duration(hours: 1))
            .millisecondsSinceEpoch,
        membershipId: membershipId ?? 'session_$deviceId',
        voip: voip,
      );

      test('a refused leave still tears the session down', () async {
        const callId = 'test_refused_leave';
        final groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          MeshBackend(),
          'm.call',
          'm.room',
          callId,
        );
        voip.setGroupCallById(groupCall);
        await groupCall.enter();

        FakeMatrixApi.currentApi!.api['PUT']![ownMemberStatePath()] = (_) => {
          'errcode': 'M_LIMIT_EXCEEDED',
          'error': 'Too Many Requests',
        };

        await expectLater(groupCall.leave(), throwsA(isA<MatrixException>()));
        expect(groupCall.state, GroupCallState.ended);
        expect(voip.getGroupCallById(room.id, callId), isNull);
        await expectLater(groupCall.left, completes);
      });

      test('a slow leave keeps the call entered meanwhile current', () async {
        final backend = HeldDisposeBackend();
        final groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test_slow_leave',
        );
        await groupCall.enter();
        final leaving = groupCall.leave();
        await pumpEventQueue();

        final next = VoipId(roomId: room.id, callId: 'test_next_call');
        voip.currentGroupCID = next;
        backend.release.complete();
        await leaving;

        expect(voip.currentGroupCID, next);
      });

      test('a second leave while leaving does nothing', () async {
        final backend = HeldDisposeBackend();
        final groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test_double_leave',
        );
        await groupCall.enter();

        final firstLeave = groupCall.leave();
        await pumpEventQueue();
        await groupCall.leave();
        expect(groupCall.state, GroupCallState.leaving);

        backend.release.complete();
        await firstLeave;
        expect(groupCall.state, GroupCallState.ended);
      });

      test(
        'fetchOrCreateGroupCall hands out a fresh session, not a leaving one',
        () async {
          final backend = HeldDisposeBackend();
          final previous = await voip.fetchOrCreateGroupCall(
            '',
            room,
            backend,
            'm.call',
            'm.room',
            preShareKey: false,
          );
          await previous.enter();
          final leaving = previous.leave();
          await pumpEventQueue();

          final next = voip.fetchOrCreateGroupCall(
            '',
            room,
            MeshBackend(),
            'm.call',
            'm.room',
            preShareKey: false,
          );
          backend.release.complete();
          await leaving;

          final fresh = await next;
          expect(fresh, isNot(same(previous)));
          expect(fresh.state, GroupCallState.localCallFeedUninitialized);
          expect(voip.getGroupCallById(room.id, ''), same(fresh));
        },
      );

      test(
        'a call starting while the previous one leaves gets its own session',
        () async {
          final backend = HeldDisposeBackend();
          final previous = await voip.fetchOrCreateGroupCall(
            '',
            room,
            backend,
            'm.call',
            'm.room',
            preShareKey: false,
          );
          await previous.enter();
          final leaving = previous.leave();
          await pumpEventQueue();

          final caller = membership(
            UserId('@caller:example.com'),
            DeviceId('CALLER'),
            '',
          );
          setMemberships(UserId('@caller:example.com'), [caller]);
          final incoming = <GroupCallSession>[];
          final sub = voip.onIncomingGroupCall.stream.listen(incoming.add);
          final created = voip.createGroupCallFromRoomStateEvent(caller);
          await pumpEventQueue();
          expect(incoming, isEmpty);

          backend.release.complete();
          await leaving;
          await created;
          await sub.cancel();

          expect(incoming, hasLength(1));
          expect(incoming.single, isNot(same(previous)));
          expect(voip.getGroupCallById(room.id, ''), same(incoming.single));
        },
      );

      test(
        'a call withdrawn while the previous one leaves gets no session',
        () async {
          final backend = HeldDisposeBackend();
          final previous = await voip.fetchOrCreateGroupCall(
            '',
            room,
            backend,
            'm.call',
            'm.room',
            preShareKey: false,
          );
          await previous.enter();
          final leaving = previous.leave();
          await pumpEventQueue();

          final caller = membership(
            UserId('@caller:example.com'),
            DeviceId('CALLER'),
            '',
          );
          setMemberships(UserId('@caller:example.com'), [caller]);
          final incoming = <GroupCallSession>[];
          final sub = voip.onIncomingGroupCall.stream.listen(incoming.add);
          final created = voip.createGroupCallFromRoomStateEvent(caller);
          await pumpEventQueue();

          // the caller hung up before our leave finished
          setMemberships(UserId('@caller:example.com'), []);
          backend.release.complete();
          await leaving;
          await created;
          await sub.cancel();

          expect(incoming, isEmpty);
          expect(voip.getGroupCallById(room.id, ''), isNull);
        },
      );

      test('hanging up while entering tears the call down', () async {
        final backend = HeldInitBackend();
        final groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          'test_leave_while_entering',
        );
        final sentMemberships = <List>[];
        FakeMatrixApi.currentApi!.api['PUT']![ownMemberStatePath()] = (body) {
          sentMemberships.add(jsonDecode(body)['memberships'] as List);
          return {'event_id': r'$event'};
        };

        final states = <GroupCallState>[];
        final sub = groupCall.matrixRTCEventStream.stream.listen((e) {
          if (e is GroupCallStateChanged) states.add(e.state);
        });
        final entering = groupCall.enter();
        await pumpEventQueue();
        final leaving = groupCall.leave();
        await pumpEventQueue();
        backend.release.complete();
        await entering;
        await leaving;
        await sub.cancel();

        expect(groupCall.state, GroupCallState.ended);
        expect(
          states.skipWhile((s) => s != GroupCallState.leaving),
          isNot(contains(GroupCallState.localCallFeedInitialized)),
        );
        expect(sentMemberships.where((m) => m.isNotEmpty), isEmpty);
        expect(voip.currentGroupCID, isNull);
      });

      test('an echo of our own membership is no incoming call', () async {
        final backend = HeldDisposeBackend();
        final previous = await voip.fetchOrCreateGroupCall(
          '',
          room,
          backend,
          'm.call',
          'm.room',
          preShareKey: false,
        );
        await previous.enter();
        final own = membership(
          matrix.userID!,
          matrix.deviceID!,
          '',
          membershipId: voip.currentSessionId,
        );
        final incoming = <GroupCallSession>[];
        final sub = voip.onIncomingGroupCall.stream.listen(incoming.add);
        final leaving = previous.leave();
        await pumpEventQueue();

        // sync echoes our membership while leaving and after
        setMemberships(matrix.userID!, [own]);
        await pumpEventQueue();
        backend.release.complete();
        await leaving;
        setMemberships(matrix.userID!, [own]);
        await pumpEventQueue();
        await sub.cancel();

        expect(incoming, isEmpty);
        expect(voip.getGroupCallById(room.id, ''), isNull);
      });

      test('the delegate can start the next call for the same id', () async {
        final delegate = CallbackDelegate();
        final callbackVoip = VoIP(matrix, delegate);
        final previous = await callbackVoip.fetchOrCreateGroupCall(
          '',
          room,
          MeshBackend(),
          'm.call',
          'm.room',
          preShareKey: false,
        );
        await previous.enter();

        GroupCallSession? next;
        delegate.onEnded = (_) async {
          next = await callbackVoip.fetchOrCreateGroupCall(
            '',
            room,
            MeshBackend(),
            'm.call',
            'm.room',
            preShareKey: false,
          );
        };
        await previous.leave().timeout(Duration(seconds: 5));

        expect(next, isNot(same(previous)));
        expect(callbackVoip.getGroupCallById(room.id, ''), same(next));
      });

      test('the delegate can leave from handleNewGroupCall', () async {
        final delegate = CallbackDelegate()..onNew = (call) => call.leave();
        final groupCall = GroupCallSession.withAutoGenId(
          room,
          VoIP(matrix, delegate),
          MeshBackend(),
          'm.call',
          'm.room',
          'test_leave_from_delegate',
        );

        await groupCall.enter().timeout(Duration(seconds: 5));
        await groupCall.left.timeout(Duration(seconds: 5));
        expect(groupCall.state, GroupCallState.ended);
      });

      test(
        'a failed membership removal stops the heartbeat but keeps the delayed leave',
        () async {
          const callId = 'test_failed_removal_heartbeat';
          final heartbeat = Timer.periodic(Duration(hours: 1), (_) {});
          voip.delayedEventCancellers['${room.id}|$callId|m.room'] =
              DelayedEventCanceller(
                delayId: 'pending_leave',
                restartTimer: heartbeat,
              );

          final api = FakeMatrixApi.currentApi!;
          api.api['PUT']![ownMemberStatePath()] = (_) => {
            'errcode': 'M_LIMIT_EXCEEDED',
            'error': 'Too Many Requests',
          };
          var delayedEventCalls = 0;
          api.api['POST']!['/client/unstable/org.matrix.msc4140/delayed_events/pending_leave/cancel'] =
              (_) {
                delayedEventCalls++;
                return {};
              };

          await expectLater(
            room.removeFamedlyCallMemberEvent(callId, voip),
            throwsA(isA<MatrixException>()),
          );

          expect(heartbeat.isActive, isFalse);
          expect(voip.delayedEventCancellers, isEmpty);
          expect(delayedEventCalls, 0, reason: 'the delayed leave must fire');
        },
      );

      test(
        'force rejoin runs once at a time and backs off when rate limited',
        () async {
          const callId = 'test_force_rejoin';
          final own = membership(matrix.userID!, matrix.deviceID!, callId);
          setMemberships(matrix.userID!, [own]);

          final groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            MeshBackend(),
            'm.call',
            'm.room',
            callId,
          );
          await groupCall.enter();
          expect(groupCall.hasLocalParticipant(), isTrue);

          var rejoinAttempts = 0;
          var rateLimited = true;
          FakeMatrixApi.currentApi!.api['PUT']![ownMemberStatePath()] = (_) {
            rejoinAttempts++;
            if (!rateLimited) return {'event_id': r'$rejoined'};
            return {
              'errcode': 'M_LIMIT_EXCEEDED',
              'error': 'Too Many Requests',
              'retry_after_ms': 200,
            };
          };

          // the homeserver applied our delayed leave
          setMemberships(matrix.userID!, []);
          await Future.wait([
            groupCall.onMemberStateChanged(),
            groupCall.onMemberStateChanged(),
          ]);
          expect(rejoinAttempts, 1);

          // more member updates during the back-off do not retry early
          await groupCall.onMemberStateChanged();
          expect(rejoinAttempts, 1);

          rateLimited = false;
          await Future.delayed(Duration(milliseconds: 300));
          expect(rejoinAttempts, 2);

          await groupCall.leave();
        },
      );

      test(
        'a rejoin whose preShareKey re-enters member handling completes once',
        () async {
          const callId = 'test_force_rejoin_reentrant';
          setMemberships(matrix.userID!, [
            membership(matrix.userID!, matrix.deviceID!, callId),
          ]);
          final groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            ReentrantPreShareKeyBackend(),
            'm.call',
            'm.room',
            callId,
          );
          await groupCall.enter();

          var rejoinAttempts = 0;
          FakeMatrixApi.currentApi!.api['PUT']![ownMemberStatePath()] = (_) {
            rejoinAttempts++;
            return {'event_id': r'$rejoined'};
          };

          // sync has not delivered the re-sent membership yet
          setMemberships(matrix.userID!, []);
          await groupCall.onMemberStateChanged().timeout(Duration(seconds: 5));
          expect(rejoinAttempts, 1);

          await groupCall.leave();
        },
      );

      test("leave does not wait for a rejoin's key sharing", () async {
        const callId = 'test_force_rejoin_then_leave';
        setMemberships(matrix.userID!, [
          membership(matrix.userID!, matrix.deviceID!, callId),
        ]);
        final backend = ReentrantPreShareKeyBackend();
        final groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          backend,
          'm.call',
          'm.room',
          callId,
        );
        await groupCall.enter();

        final sentMemberships = <List>[];
        FakeMatrixApi.currentApi!.api['PUT']![ownMemberStatePath()] = (body) {
          sentMemberships.add(jsonDecode(body)['memberships'] as List);
          return {'event_id': r'$event'};
        };

        backend.hold = Completer<void>();
        setMemberships(matrix.userID!, []);
        final rejoin = groupCall.onMemberStateChanged();
        await pumpEventQueue();
        expect(sentMemberships, hasLength(1));

        await groupCall.leave().timeout(Duration(seconds: 5));
        expect(sentMemberships, hasLength(2));
        expect(sentMemberships.last, isEmpty);

        backend.hold!.complete();
        await rejoin;
        expect(sentMemberships, hasLength(2));
      });

      test(
        "another device's membership does not stop a rejoin retry",
        () async {
          const callId = 'test_force_rejoin_other_device';
          setMemberships(matrix.userID!, [
            membership(matrix.userID!, matrix.deviceID!, callId),
          ]);
          final groupCall = GroupCallSession.withAutoGenId(
            room,
            voip,
            MeshBackend(),
            'm.call',
            'm.room',
            callId,
          );
          await groupCall.enter();

          var rejoinAttempts = 0;
          FakeMatrixApi.currentApi!.api['PUT']![ownMemberStatePath()] = (_) {
            rejoinAttempts++;
            if (rejoinAttempts > 1) return {'event_id': r'$rejoined'};
            return {
              'errcode': 'M_LIMIT_EXCEEDED',
              'error': 'Too Many Requests',
              'retry_after_ms': 100,
            };
          };

          // only our other device is still in the call
          setMemberships(matrix.userID!, [
            membership(matrix.userID!, DeviceId('OTHERDEVICE'), callId),
          ]);
          await groupCall.onMemberStateChanged();
          expect(rejoinAttempts, 1);

          await Future.delayed(Duration(milliseconds: 200));
          expect(rejoinAttempts, 2);

          await groupCall.leave();
        },
      );

      test('leaving cancels a pending force rejoin', () async {
        const callId = 'test_force_rejoin_cancel';
        setMemberships(matrix.userID!, [
          membership(matrix.userID!, matrix.deviceID!, callId),
        ]);

        final groupCall = GroupCallSession.withAutoGenId(
          room,
          voip,
          MeshBackend(),
          'm.call',
          'm.room',
          callId,
        );
        await groupCall.enter();

        var rejoinAttempts = 0;
        FakeMatrixApi.currentApi!.api['PUT']![ownMemberStatePath()] = (_) {
          rejoinAttempts++;
          return {
            'errcode': 'M_LIMIT_EXCEEDED',
            'error': 'Too Many Requests',
            'retry_after_ms': 100,
          };
        };

        setMemberships(matrix.userID!, []);
        await groupCall.onMemberStateChanged();
        expect(rejoinAttempts, 1);

        await expectLater(groupCall.leave(), throwsA(isA<MatrixException>()));
        await Future.delayed(Duration(milliseconds: 200));
        expect(rejoinAttempts, 2, reason: 'only the leave itself, no retry');
      });
    });

    test('call persists after sending invite', () async {
      CallSession? incomingCall;

      // incoming call should not be created yet
      incomingCall = voip.calls[voip.currentCID];
      expect(incomingCall, isNull);
      expect(incomingCall?.pc, isNull);

      // send invite for the call
      final outgoingCall = await voip.inviteToCall(
        room,
        CallType.kVoice,
        userId: UserId('@alice:testing.com'),
      );

      // acknowledge the invite
      await matrix.handleSync(
        SyncUpdate(
          nextBatch: 'something',
          rooms: RoomsUpdate(
            join: {
              room.id: JoinedRoomUpdate(
                timeline: TimelineUpdate(
                  events: [
                    MatrixEvent(
                      type: 'm.call.invite',
                      content: {
                        'lifetime': 60000,
                        'call_id': outgoingCall.callId,
                        'party_id': outgoingCall.localPartyId,
                        'version': '1',
                        'offer': {'type': 'offer', 'sdp': 'sdp'},
                      },
                      senderId: UserId('@alice:testing.com'),
                      eventId: EventId('outgoingCallInviteEvent'),
                      originServerTs: DateTime.now(),
                    ),
                  ],
                ),
              ),
            },
          ),
        ),
      );

      // incoming call pc should be created
      // if this fails, the call was not properly created
      incomingCall = voip.calls[voip.currentCID];
      expect(incomingCall, isNotNull);
      expect(incomingCall?.pc, isNotNull);
    });

    test(
      'updates all room group calls when member-state handling mutates the map',
      () async {
        final firstGroupCall = MockMutatingGroupCallSession(
          client: matrix,
          room: room,
          voip: voip,
          backend: MeshBackend(),
          groupCallId: 'group-call-a',
          application: 'm.call',
          scope: 'm.room',
          onMemberStateChangedHook: () {
            voip.setGroupCallById(
              GroupCallSession(
                client: matrix,
                room: room,
                voip: voip,
                backend: MeshBackend(),
                groupCallId: 'group-call-c',
                application: 'm.call',
                scope: 'm.room',
              ),
            );
          },
        );
        final secondGroupCall = MockMutatingGroupCallSession(
          client: matrix,
          room: room,
          voip: voip,
          backend: MeshBackend(),
          groupCallId: 'group-call-b',
          application: 'm.call',
          scope: 'm.room',
        );

        voip.setGroupCallById(firstGroupCall);
        voip.setGroupCallById(secondGroupCall);

        room.setState(
          Event(
            content: {'memberships': []},
            type: EventTypes.GroupCallMember,
            eventId: EventId('member-state-update'),
            senderId: UserId('@alice:example.com'),
            originServerTs: DateTime.now(),
            room: room,
            stateKey: '@alice:example.com',
          ),
        );

        await pumpEventQueue();

        expect(firstGroupCall.onMemberStateChangedCalls, 1);
        expect(secondGroupCall.onMemberStateChangedCalls, 1);
        expect(
          voip.groupCalls,
          contains(VoipId(roomId: room.id, callId: 'group-call-c')),
        );
      },
    );
  });
}
