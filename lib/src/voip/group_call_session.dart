// SPDX-FileCopyrightText: 2019-Present, 2021 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:core';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../../matrix.dart';
import '../utils/cached_stream_controller.dart';
import 'models/call_reaction_payload.dart';
import 'models/voip_id.dart';
import 'utils/stream_helper.dart';

/// Holds methods for managing a group call. This class is also responsible for
/// holding and managing the individual `CallSession`s in a group call.
class GroupCallSession {
  // Config
  final Client client;
  final VoIP voip;
  final Room room;

  /// is a list of backend to allow passing multiple backend in the future
  /// we use the first backend everywhere as of now
  final CallBackend backend;

  /// something like normal calls or thirdroom
  String? application;

  /// either room scoped or user scoped calls
  final String? scope;

  GroupCallState state = GroupCallState.localCallFeedUninitialized;

  CallParticipant? get localParticipant => voip.localParticipant;

  List<CallParticipant> get participants => List.unmodifiable(_participants);
  final Set<CallParticipant> _participants = {};

  /// Per participant, so a device that reloads and rejoins before its old
  /// membership expires is still seen as a new session.
  Map<CallParticipant, String> _membershipIds = {};

  String groupCallId;

  @Deprecated('Use matrixRTCEventStream instead')
  final CachedStreamController<GroupCallState> onGroupCallState =
      CachedStreamController();

  @Deprecated('Use matrixRTCEventStream instead')
  final CachedStreamController<GroupCallStateChange> onGroupCallEvent =
      CachedStreamController();

  final CachedStreamController<MatrixRTCCallEvent> matrixRTCEventStream =
      CachedStreamController();

  Timer? _resendMemberStateEventTimer;

  factory GroupCallSession.withAutoGenId(
    Room room,
    VoIP voip,
    CallBackend backend,
    String? application,
    String? scope,
    String? groupCallId,
  ) {
    return GroupCallSession(
      client: room.client,
      room: room,
      voip: voip,
      backend: backend,
      application: application ?? 'm.call',
      scope: scope ?? 'm.room',
      groupCallId: groupCallId ?? genCallID(),
    );
  }

  GroupCallSession({
    required this.client,
    required this.room,
    required this.voip,
    required this.backend,
    required this.groupCallId,
    required this.application,
    required this.scope,
  });

  String get avatarName =>
      _getUser().calcDisplayname(mxidLocalPartFallback: false);

  String? get displayName => _getUser().displayName;

  User _getUser() {
    return room.unsafeGetUserFromMemoryOrFallback(client.userID!);
  }

  void setState(GroupCallState newState) {
    state = newState;
    // ignore: deprecated_member_use_from_same_package
    onGroupCallState.add(newState);
    // ignore: deprecated_member_use_from_same_package
    onGroupCallEvent.add(GroupCallStateChange.groupCallStateChanged);
    matrixRTCEventStream.add(GroupCallStateChanged(newState));
  }

  bool hasLocalParticipant() {
    return _participants.contains(localParticipant);
  }

  Timer? _reactionsTimer;
  int _reactionsTicker = 0;

  /// enter the group call. Stops early if [leave] is called meanwhile.
  Future<void> enter({WrappedMediaStream? stream}) async {
    if (!(state == GroupCallState.localCallFeedUninitialized ||
        state == GroupCallState.localCallFeedInitialized)) {
      throw MatrixSDKVoipException('Cannot enter call in the $state state');
    }

    if (state == GroupCallState.localCallFeedUninitialized) {
      await (_localStreamInit = backend.initLocalStream(this, stream: stream));
    }
    if (_leaveStarted) return;

    var shouldSendNotification = false;
    if (!room.hasActiveGroupCall(voip)) {
      shouldSendNotification = true;
    }

    final memberEventId = await sendMemberStateEvent();
    if (_leaveStarted) return;

    setState(GroupCallState.entered);

    Logs().v('Entered group call $groupCallId');

    if (shouldSendNotification && !room.isDirectChat) {
      Logs().d(
        'Sending RTC notification for group call started with membership: $memberEventId',
      );
      await room.sendRtcNotification(
        type: RtcNotificationType.notification,
        mentionRoom: true,
        memberEventId: memberEventId,
      );
      if (_leaveStarted) return;
    }

    // Set up _participants for the members currently in the call.
    // Other members will be picked up by the RoomState.members event.
    await onMemberStateChanged();
    if (_leaveStarted) return;

    await backend.setupP2PCallsWithExistingMembers(this);
    if (_leaveStarted) return;

    voip.currentGroupCID = VoipId(roomId: room.id, callId: groupCallId);
    _reactionsTimer = Timer.periodic(Duration(seconds: 1), (_) {
      if (_reactionsTicker > 0) _reactionsTicker--;
    });

    await voip.delegate.handleNewGroupCall(this);
  }

  /// The local stream init and the latest membership write, which [leave] has
  /// to undo, so it lets them land first. Nothing else is awaited: delegates
  /// may call [leave].
  Future<WrappedMediaStream?>? _localStreamInit;
  Future<EventId?>? _membershipWrite;

  bool _leaveStarted = false;
  final Completer<void> _left = Completer<void>();

  /// Whether [leave] started; the session is gone or about to be.
  bool get isLeaving => _leaveStarted;

  /// Completes once [leave] has torn this session down, whether or not the
  /// homeserver heard about it, and before the delegate is told. Never
  /// completes with an error.
  Future<void> get left => _left.future;

  /// Always finishes the local teardown, so a failed homeserver request cannot
  /// strand this session as leaving in [VoIP.groupCalls]. Rethrows it after.
  Future<void> leave() async {
    if (_leaveStarted) return;
    _leaveStarted = true;
    _cancelForceRejoin();
    _clearAwaitingOwnMembership();
    // A refresh started while we wait below could land after the removal.
    _resendMemberStateEventTimer?.cancel();
    // Before setting leaving, which initLocalStream would overwrite.
    await _localStreamInit?.catchError((_) => null);
    setState(GroupCallState.leaving);
    // A write landing after the removal would put the membership back.
    await _membershipWrite?.catchError((_) => null);

    Object? error;
    StackTrace? stackTrace;
    Future<void> attempt(String step, Future<void> Function() run) async {
      try {
        await run();
      } catch (e, s) {
        Logs().w('[VOIP] leave: could not $step for $groupCallId', e, s);
        error ??= e;
        stackTrace ??= s;
      }
    }

    await attempt('remove the member state event', removeMemberStateEvent);
    await attempt('dispose the backend', () => backend.dispose(this));
    setState(GroupCallState.localCallFeedUninitialized);
    _participants.clear();
    _membershipIds = {};
    final id = VoipId(roomId: room.id, callId: groupCallId);
    if (voip.currentGroupCID == id) voip.currentGroupCID = null;
    _resendMemberStateEventTimer?.cancel();
    _reactionsTimer?.cancel();
    if (identical(voip.groupCalls[id], this)) voip.groupCalls.remove(id);
    // Before the delegate, which may start the next call for this id.
    _left.complete();
    await attempt(
      'notify the delegate',
      () => voip.delegate.handleGroupCallEnded(this),
    );
    setState(GroupCallState.ended);

    final failure = error;
    if (failure != null) Error.throwWithStackTrace(failure, stackTrace!);
  }

  /// [leave] waits for the latest write, so its removal lands after it.
  Future<EventId?> sendMemberStateEvent() =>
      _membershipWrite = _sendMemberStateEvent();

  Future<EventId?> _sendMemberStateEvent() async {
    // Get current member event ID to preserve permanent reactions
    final currentMemberships = room.getCallMembershipsForUser(
      client.userID!,
      client.deviceID!,
      voip,
    );

    final currentMembership = currentMemberships.firstWhereOrNull(
      (m) =>
          m.callId == groupCallId &&
          m.deviceId == client.deviceID! &&
          m.scope == scope &&
          m.roomId == room.id,
    );

    // Store permanent reactions from the current member event if it exists
    var permanentReactions = <MatrixEvent>[];
    final membershipExpired = currentMembership?.isExpired ?? false;

    if (currentMembership?.eventId != null && !membershipExpired) {
      permanentReactions = await _getPermanentReactionsForEvent(
        currentMembership!.eventId!,
      );
    }

    final newEventId = await room.updateFamedlyCallMemberStateEvent(
      CallMembership(
        userId: client.userID!,
        roomId: room.id,
        callId: groupCallId,
        application: application,
        scope: scope,
        backend: backend,
        deviceId: client.deviceID!,
        expiresTs: DateTime.now()
            .add(voip.timeouts!.expireTsBumpDuration)
            .millisecondsSinceEpoch,
        membershipId: voip.currentSessionId,
        feeds: backend.getCurrentFeeds(),
        voip: voip,
      ),
    );

    // Copy permanent reactions to the new member event
    if (permanentReactions.isNotEmpty && newEventId != null) {
      await _copyPermanentReactionsToNewEvent(permanentReactions, newEventId);
    }

    if (_resendMemberStateEventTimer != null) {
      _resendMemberStateEventTimer!.cancel();
    }
    _resendMemberStateEventTimer = Timer.periodic(
      voip.timeouts!.updateExpireTsTimerDuration,
      ((timer) async {
        Logs().d('sendMemberStateEvent updating member event with timer');
        if (state != GroupCallState.ended ||
            state != GroupCallState.localCallFeedUninitialized) {
          await sendMemberStateEvent();
        } else {
          Logs().d(
            '[VOIP] deteceted groupCall in state $state, removing state event',
          );
          await removeMemberStateEvent();
        }
      }),
    );
    return newEventId;
  }

  Future<void> removeMemberStateEvent() {
    if (_resendMemberStateEventTimer != null) {
      Logs().d('resend member event timer cancelled');
      _resendMemberStateEventTimer!.cancel();
      _resendMemberStateEventTimer = null;
    }
    return room.removeFamedlyCallMemberEvent(
      groupCallId,
      voip,
      application: application,
      scope: scope,
    );
  }

  /// compltetely rebuilds the local _participants list
  Future<void> onMemberStateChanged() async {
    // The member events may be received for another room, which we will ignore.
    final mems = room
        .getCallMembershipsFromRoom(voip)
        .values
        .expand((element) => element);
    final memsForCurrentGroupCall = mems.where((element) {
      return element.callId == groupCallId &&
          !element.isExpired &&
          element.scope == scope &&
          element.roomId == room.id; // sanity checks
    }).toList();

    final newP = <CallParticipant>{};
    final newMembershipIds = <CallParticipant, String>{};
    EventId? ownEventId;

    for (final mem in memsForCurrentGroupCall) {
      final rp = CallParticipant(
        voip,
        userId: mem.userId,
        deviceId: mem.deviceId,
      );

      newP.add(rp);
      newMembershipIds[rp] = mem.membershipId;

      if (rp.isLocal) {
        ownEventId = mem.eventId;
        continue;
      }

      if (state != GroupCallState.entered) continue;

      await backend.setupP2PCallWithNewMember(this, rp, mem);
    }
    final newPcopy = Set<CallParticipant>.from(newP);
    final oldPcopy = Set<CallParticipant>.from(_participants);
    final anyJoined = newPcopy.difference(oldPcopy);
    final anyLeft = oldPcopy.difference(newPcopy);

    // Same device under a new membershipId: it reloaded and lost our keys
    // without ever leaving. Our own is skipped, the reload leaves a stale
    // membership of ours in the room state until our new one syncs.
    final rejoined = newPcopy.intersection(oldPcopy).where((p) {
      final previous = _membershipIds[p];
      return p != localParticipant &&
          previous != null &&
          previous != newMembershipIds[p];
    }).toList();
    _membershipIds = newMembershipIds;
    // Only the membership our rejoin wrote counts: the old one can still be
    // in the room state until sync delivers its removal.
    if (_awaitingOwnMembership &&
        newPcopy.contains(localParticipant) &&
        (_awaitedEventId == null || ownEventId == _awaitedEventId)) {
      _clearAwaitingOwnMembership();
    }

    if (anyJoined.isNotEmpty || anyLeft.isNotEmpty) {
      if (anyJoined.isNotEmpty) {
        _participants.addAll(anyJoined);
        final nonLocalAnyJoined = Set<CallParticipant>.from(anyJoined)
          ..remove(localParticipant);
        if (nonLocalAnyJoined.isNotEmpty && state == GroupCallState.entered) {
          Logs().v(
            'nonLocalAnyJoined: ${nonLocalAnyJoined.map((e) => e.id)} roomId: ${room.id} groupCallId: $groupCallId',
          );
          await backend.onNewParticipant(this, nonLocalAnyJoined.toList());
        }
        matrixRTCEventStream.add(
          ParticipantsJoinEvent(participants: anyJoined.toList()),
        );
      }
      if (anyLeft.isNotEmpty) {
        if (anyLeft.contains(localParticipant) &&
            state == GroupCallState.entered) {
          // hm we did not leave but got a leave event? probably delayed
          // event did not restart, let's just send our member event again.
          // if we clicked the leave button our state would have been `leaving`
          anyLeft.remove(localParticipant);
          if (!_awaitingOwnMembership) await _forceRejoin();
        }

        final nonLocalAnyLeft = Set<CallParticipant>.from(anyLeft)
          ..remove(localParticipant);
        if (nonLocalAnyLeft.isNotEmpty && state == GroupCallState.entered) {
          Logs().v(
            'nonLocalAnyLeft: ${nonLocalAnyLeft.map((e) => e.id)} roomId: ${room.id} groupCallId: $groupCallId',
          );
          await backend.onLeftParticipant(this, nonLocalAnyLeft.toList());
        }
        _participants.removeAll(anyLeft);
        matrixRTCEventStream.add(
          ParticipantsLeftEvent(participants: anyLeft.toList()),
        );
      }

      // ignore: deprecated_member_use_from_same_package
      onGroupCallEvent.add(GroupCallStateChange.participantsChanged);
    }

    // Last, so joins and leaves, a leave's key rotation included, never wait
    // on this send.
    if (rejoined.isNotEmpty && state == GroupCallState.entered) {
      Logs().v(
        'rejoined: ${rejoined.map((e) => e.id)} roomId: ${room.id} groupCallId: $groupCallId',
      );
      await backend.onRejoinedParticipant(this, rejoined);
    }
  }

  Timer? _awaitingOwnMembershipTimer;
  EventId? _awaitedEventId;

  /// Set once our membership was re-sent, until sync shows it or the grace
  /// period ends, so the same loss is not rejoined again by every update.
  bool get _awaitingOwnMembership =>
      _awaitingOwnMembershipTimer?.isActive ?? false;

  void _clearAwaitingOwnMembership() {
    _awaitingOwnMembershipTimer?.cancel();
    _awaitingOwnMembershipTimer = null;
    _awaitedEventId = null;
    _restoreNeeded = false;
  }

  /// Re-sends our membership and delayed leave after the homeserver dropped it,
  /// without waiting for sync. No-op once [leave] started or while rejoining.
  @internal
  Future<void> restoreMembership() async {
    if (_leaveStarted ||
        state != GroupCallState.entered ||
        _awaitingOwnMembership) {
      return;
    }
    _restoreNeeded = true;
    await _forceRejoin();
  }

  /// Room state still holds our old membership until sync delivers its
  /// removal, so a failed restore's retry must not trust [_hasOwnMembership].
  bool _restoreNeeded = false;

  Future<void>? _forceRejoinInFlight;
  Timer? _forceRejoinRetry;
  int _forceRejoinFailures = 0;

  /// Every member state update re-detects the missing membership until sync
  /// shows the new one, LiveKit's preShareKey included, so one attempt runs at
  /// a time, other callers skip rather than await it, and a failed one backs off.
  Future<void> _forceRejoin() async {
    if (_forceRejoinInFlight != null) return;
    if (_forceRejoinRetry?.isActive ?? false) return;
    final attempt = _forceRejoinInFlight = _attemptForceRejoin();
    try {
      await attempt;
    } finally {
      _forceRejoinInFlight = null;
    }
  }

  Future<void> _attemptForceRejoin() async {
    Logs().w(
      '[onMemberStateChanged] server says that we left the call but looks like we are still in it, will force join again',
    );

    // because the server said you left, you don't actually have to cancel
    // the delayed event, the server already thinks it's cancelled
    final canceller = voip.delayedEventCancellers.remove(
      '${room.id}|$groupCallId|$scope',
    );
    canceller?.restartTimer.cancel();

    try {
      // rejoin the call and share the key with the existing participants
      final writtenEventId = await sendMemberStateEvent();
      _restoreNeeded = false;
      if (!_leaveStarted) {
        _awaitingOwnMembershipTimer?.cancel();
        _awaitedEventId = writtenEventId;
        _awaitingOwnMembershipTimer = Timer(
          const Duration(seconds: 10),
          () => _awaitingOwnMembershipTimer = null,
        );
        await backend.preShareKey(this);
      }
      _forceRejoinFailures = 0;
    } catch (e, s) {
      _forceRejoinFailures++;
      final delay = _forceRejoinBackoff(e);
      Logs().w(
        '[onMemberStateChanged] force join failed ($_forceRejoinFailures), retrying in $delay',
        e,
        s,
      );
      _forceRejoinRetry = Timer(delay, () {
        if (state != GroupCallState.entered ||
            (!_restoreNeeded && _hasOwnMembership())) {
          return;
        }
        unawaited(_forceRejoin());
      });
    }
  }

  Duration _forceRejoinBackoff(Object error) {
    final retryAfterMs = error is MatrixException ? error.retryAfterMs : null;
    if (retryAfterMs != null && retryAfterMs > 0) {
      return Duration(milliseconds: retryAfterMs);
    }
    final exponent = min(_forceRejoinFailures - 1, 5);
    return Duration(seconds: 1 << exponent);
  }

  bool _hasOwnMembership() => room
      .getCallMembershipsForUser(client.userID!, client.deviceID!, voip)
      .any(
        (m) =>
            m.callId == groupCallId &&
            m.deviceId == client.deviceID &&
            m.scope == scope &&
            m.roomId == room.id &&
            !m.isExpired,
      );

  void _cancelForceRejoin() {
    _forceRejoinRetry?.cancel();
    _forceRejoinRetry = null;
  }

  /// Send a reaction event to the group call
  ///
  /// [emoji] - The reaction emoji (e.g., '🖐️' for hand raise)
  /// [name] - The reaction name (e.g., 'hand raise')
  /// [isEphemeral] - Whether the reaction is ephemeral (default: true)
  ///
  /// Returns the event ID of the sent reaction event
  Future<EventId> sendReactionEvent({
    required String emoji,
    bool isEphemeral = true,
  }) async {
    if (isEphemeral && _reactionsTicker > 10) {
      throw Exception(
        '[sendReactionEvent] manual throttling, too many ephemral reactions sent',
      );
    }

    Logs().d('Group call reaction selected: $emoji');

    final memberships = room.getCallMembershipsForUser(
      client.userID!,
      client.deviceID!,
      voip,
    );
    final membership = memberships.firstWhereOrNull(
      (m) =>
          m.callId == groupCallId &&
          m.deviceId == client.deviceID! &&
          m.roomId == room.id &&
          m.scope == scope,
    );

    if (membership == null) {
      throw Exception(
        '[sendReactionEvent] No matching membership found to send group call emoji reaction from ${client.userID!}',
      );
    }

    final payload = ReactionPayload(
      key: emoji,
      isEphemeral: isEphemeral,
      callId: groupCallId,
      deviceId: client.deviceID!,
      relType: RelationshipTypes.reference,
      eventId: membership.eventId!,
    );

    // Send reaction as unencrypted event to avoid decryption issues
    final txid = client.generateUniqueTransactionId();
    _reactionsTicker++;
    return await client.sendMessage(
      room.id,
      EventTypes.GroupCallMemberReaction,
      txid,
      payload.toJson(),
    );
  }

  /// Remove a reaction event from the group call
  ///
  /// [eventId] - The event ID of the reaction to remove
  ///
  /// Returns the event ID of the removed reaction event
  Future<EventId?> removeReactionEvent({required EventId eventId}) async {
    return await client.redactEventWithMetadata(
          room.id,
          eventId,
          client.generateUniqueTransactionId(),
          metadata: {
            'device_id': client.deviceID,
            'call_id': groupCallId,
            'scope': scope,
            'redacts_type': EventTypes.GroupCallMemberReaction,
          },
        )
        as EventId?;
  }

  /// Get all reactions of a specific type for all participants in the call
  ///
  /// [emoji] - The reaction emoji to filter by (e.g., '🖐️')
  ///
  /// Returns a list of [MatrixEvent] objects representing the reactions
  Future<List<MatrixEvent>> getAllReactions({required String emoji}) async {
    final reactions = <MatrixEvent>[];

    final memberships = room
        .getCallMembershipsFromRoom(voip)
        .values
        .expand((e) => e);

    final membershipsForCurrentGroupCall = memberships
        .where(
          (m) =>
              m.callId == groupCallId &&
              m.scope == scope &&
              m.roomId == room.id,
        )
        .toList();

    for (final membership in membershipsForCurrentGroupCall) {
      if (membership.eventId == null) continue;

      // this could cause a problem in large calls because it would make
      // n number of /relations requests where n is the number of participants
      // but turns our synapse does not rate limit these so should be fine?
      final eventsToProcess =
          (await client.getRelatingEventsWithRelTypeAndEventType(
            room.id,
            membership.eventId!,
            RelationshipTypes.reference,
            EventTypes.GroupCallMemberReaction,
            recurse: false,
            limit: 100,
          )).chunk;

      reactions.addAll(
        eventsToProcess.where((event) => event.content['key'] == emoji),
      );
    }

    return reactions;
  }

  /// Get all permanent reactions for a specific member event ID
  ///
  /// [eventId] - The member event ID to get reactions for
  ///
  /// Returns a list of [MatrixEvent] objects representing permanent reactions
  Future<List<MatrixEvent>> _getPermanentReactionsForEvent(
    EventId eventId,
  ) async {
    final permanentReactions = <MatrixEvent>[];

    try {
      final events = await client.getRelatingEventsWithRelTypeAndEventType(
        room.id,
        eventId,
        RelationshipTypes.reference,
        EventTypes.GroupCallMemberReaction,
        recurse: false,
        // makes sure that if you make too many reactions, permanent reactions don't miss out
        // hopefully 100 is a good value
        limit: 100,
      );

      for (final event in events.chunk) {
        final content = event.content;
        final isEphemeral = content['is_ephemeral'] as bool? ?? false;
        final isRedacted = event.redacts != null;

        if (!isEphemeral && !isRedacted) {
          permanentReactions.add(event);
          Logs().d(
            '[VOIP] Found permanent reaction to preserve: ${content['key']} from ${event.senderId}',
          );
        }
      }
    } catch (e, s) {
      Logs().e(
        '[VOIP] Failed to get permanent reactions for event $eventId',
        e,
        s,
      );
    }

    return permanentReactions;
  }

  /// Copy permanent reactions to the new member event
  ///
  /// [permanentReactions] - List of permanent reaction events to copy
  /// [newEventId] - The event ID of the new membership event
  Future<void> _copyPermanentReactionsToNewEvent(
    List<MatrixEvent> permanentReactions,
    EventId newEventId,
  ) async {
    // Re-send each permanent reaction with the new event ID
    for (final reactionEvent in permanentReactions) {
      try {
        final content = reactionEvent.content;
        final reactionKey = content['key'] as String?;

        if (reactionKey == null) {
          Logs().w(
            '[VOIP] Skipping permanent reaction copy: missing reaction key',
          );
          continue;
        }

        // Build new reaction event with updated event ID
        final payload = ReactionPayload(
          key: reactionKey,
          isEphemeral: false,
          callId: groupCallId,
          deviceId: client.deviceID!,
          relType: RelationshipTypes.reference,
          eventId: newEventId,
        );

        // Send the permanent reaction with new event ID
        final txid = client.generateUniqueTransactionId();
        await client.sendMessage(
          room.id,
          EventTypes.GroupCallMemberReaction,
          txid,
          payload.toJson(),
        );

        Logs().d(
          '[VOIP] Copied permanent reaction $reactionKey to new member event $newEventId',
        );
      } catch (e, s) {
        Logs().e('[VOIP] Failed to copy permanent reaction', e, s);
      }
    }
  }
}
