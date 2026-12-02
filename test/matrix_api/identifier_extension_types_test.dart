// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:matrix/matrix_api_lite.dart';
import 'package:test/test.dart';

void main() {
  group('UserId extension type', () {
    test('valid user ID accessors', () {
      final user = UserId('@alice:example.com');
      expect(user.isValid, isTrue);
      expect(user.localpart, 'alice');
      expect(user.domain, 'example.com');
      expect(user.sigil, '@');
      expect(user.value, '@alice:example.com');
      expect(user.toString(), '@alice:example.com');
    });

    test('malformed user ID does not throw', () {
      final malformed = UserId('not_a_valid_id');
      expect(malformed.isValid, isFalse);
      expect(malformed.value, 'not_a_valid_id');
      expect(malformed.localpart, 'not_a_valid_id');
      expect(malformed.domain, isNull);
    });

    test('fromParts constructor', () {
      final user = UserId.fromParts('bob', 'matrix.org');
      expect(user.value, '@bob:matrix.org');
      expect(user.isValid, isTrue);
    });

    test('tryParse returns null on invalid', () {
      expect(UserId.tryParse(null), isNull);
      expect(UserId.tryParse('invalid'), isNull);
      expect(UserId.tryParse('@valid:domain.com'), isNotNull);
    });

    test('jsonEncode works transparently', () {
      const user = UserId('@alice:example.com');
      expect(jsonEncode({'user': user}), '{"user":"@alice:example.com"}');
    });

    test('usable where a String is expected', () {
      const String asString = UserId('@alice:example.com');
      expect(asString.length, 18);
      expect(asString.startsWith('@'), isTrue);
    });

    test('usable as Map keys', () {
      final map = <UserId, String>{const UserId('@alice:example.com'): 'Alice'};
      expect(map[UserId('@alice:example.com')], 'Alice');
    });

    test('domain', () {
      final user = UserId('@alice:example.com');
      expect(user.domain, 'example.com');
      expect(user.toJson(), '@alice:example.com');

      final malformed = UserId('malformed');
      expect(malformed.domain, isNull);
    });

    test('accepts historical localparts', () {
      for (final localpart in [
        '',
        'Alice',
        'with spaces',
        '\u0001',
        '日本語',
        '📱',
      ]) {
        final value = '@$localpart:example.com';
        final user = UserId(value);
        expect(user.isValid, isTrue, reason: 'localpart: $localpart');
        expect(user.value, value);
        expect(user.localpart, localpart);
        expect(UserId.fromParts(localpart, 'example.com').value, value);
        expect(UserId.tryParse(value)?.value, value);
      }
    });

    test('historical localparts still reject NUL and unpaired surrogates', () {
      for (final localpart in ['foo\u0000bar', '\uD800']) {
        final value = '@$localpart:example.com';
        final user = UserId(value);
        expect(user.isValid, isFalse);
        expect(user.value, value);
        expect(UserId.tryParse(value), isNull);
      }
    });

    test('historical Unicode IDs obey the UTF-8 byte limit', () {
      final value = '@${List.filled(121, 'é').join()}:example.com';
      expect(utf8.encode(value), hasLength(255));
      expect(UserId.tryParse(value)?.value, value);

      final tooLong = '@${List.filled(122, 'é').join()}:example.com';
      expect(UserId.tryParse(tooLong), isNull);
    });
  });

  group('RoomId extension type', () {
    test('valid room ID with domain', () {
      final room = RoomId('!room:example.com');
      expect(room.isValid, isTrue);
      expect(room.localpart, 'room');
      expect(room.domain, 'example.com');
      expect(room.sigil, '!');
    });

    test('domainless room ID (room v12)', () {
      final room = RoomId('!opaque_room_version_12');
      expect(room.isValid, isTrue);
      expect(room.localpart, 'opaque_room_version_12');
      expect(room.domain, isNull);
    });

    test('malformed room ID does not throw', () {
      final malformed = RoomId('bad_room');
      expect(malformed.isValid, isFalse);
      expect(malformed.value, 'bad_room');
    });

    test('jsonEncode works transparently', () {
      const room = RoomId('!room:example.com');
      expect(jsonEncode({'room': room}), '{"room":"!room:example.com"}');
    });

    test('tryParse, fromParts and domain', () {
      final room = RoomId('!room:example.com');
      expect(room.domain, 'example.com');
      expect(room.toJson(), '!room:example.com');

      final fromPartsWithDomain = RoomId.fromParts('room', 'example.com');
      expect(fromPartsWithDomain.value, '!room:example.com');

      final fromPartsNoDomain = RoomId.fromParts('opaque_v12');
      expect(fromPartsNoDomain.value, '!opaque_v12');
      expect(fromPartsNoDomain.domain, isNull);

      expect(RoomId.tryParse('!room:example.com'), isNotNull);
      expect(RoomId.tryParse('invalid'), isNull);
      expect(RoomId.tryParse(null), isNull);
    });

    test('retains permissive parsing for an empty localpart', () {
      final room = RoomId('!:example.com');
      expect(room.isValid, isTrue);
      expect(RoomId.tryParse(room.value)?.value, room.value);
    });

    test('fromParts preserves an explicitly empty domain', () {
      final room = RoomId.fromParts('room', '');
      expect(room.value, '!room:');
      expect(room.isValid, isFalse);
    });

    test('trailing colon has no domain', () {
      final room = RoomId('!room:');
      expect(room.value, '!room:');
      expect(room.isValid, isFalse);
      expect(room.domain, isNull);
    });
  });

  group('RoomAlias extension type', () {
    test('valid room alias', () {
      final alias = RoomAlias('#public:example.org');
      expect(alias.isValid, isTrue);
      expect(alias.localpart, 'public');
      expect(alias.domain, 'example.org');
      expect(alias.sigil, '#');
    });

    test('fromParts, tryParse and domain', () {
      final alias = RoomAlias.fromParts('public', 'example.org');
      expect(alias.value, '#public:example.org');
      expect(alias.domain, 'example.org');
      expect(alias.toJson(), '#public:example.org');

      expect(RoomAlias.tryParse('#public:example.org'), isNotNull);
      expect(RoomAlias.tryParse('invalid'), isNull);
      expect(RoomAlias.tryParse(null), isNull);
    });

    test('retains permissive parsing for an empty localpart', () {
      final alias = RoomAlias('#:example.com');
      expect(alias.isValid, isTrue);
      expect(RoomAlias.tryParse(alias.value)?.value, alias.value);
    });

    test('trailing colon has no domain', () {
      final alias = RoomAlias('#alias:');
      expect(alias.value, '#alias:');
      expect(alias.isValid, isFalse);
      expect(alias.domain, isNull);
    });

    test('malformed alias does not throw', () {
      final malformed = RoomAlias('invalid_alias');
      expect(malformed.isValid, isFalse);
    });

    test('supports non-BMP Unicode characters and emojis', () {
      final emojiAlias = RoomAlias('#🎉:example.org');
      expect(emojiAlias.isValid, isTrue);
      expect(emojiAlias.localpart, '🎉');

      final cjkAlias = RoomAlias('#日本語:example.org');
      expect(cjkAlias.isValid, isTrue);
      expect(cjkAlias.localpart, '日本語');
    });

    test('rejects NUL and unpaired surrogates without throwing', () {
      final nulAlias = RoomAlias('#foo\u0000bar:example.org');
      expect(nulAlias.isValid, isFalse);

      final surrogateAlias = RoomAlias('#\uD800:example.org');
      expect(surrogateAlias.isValid, isFalse);
    });
  });

  group('EventId extension type', () {
    test('modern room v3+ opaque event ID', () {
      final event = EventId(r'$0123456789abcdef');
      expect(event.isValid, isTrue);
      expect(event.localpart, '0123456789abcdef');
      expect(event.domain, isNull);
      expect(event.sigil, r'$');
    });

    test('historical event ID with domain', () {
      final event = EventId(r'$legacy:example.com');
      expect(event.isValid, isTrue);
      expect(event.localpart, 'legacy');
      expect(event.domain, 'example.com');
    });

    test('fromParts, tryParse, and toJson', () {
      final legacy = EventId.fromParts('legacy', 'example.com');
      expect(legacy.value, r'$legacy:example.com');
      expect(legacy.toJson(), r'$legacy:example.com');

      final opaque = EventId.fromParts('opaque_event');
      expect(opaque.value, r'$opaque_event');

      expect(EventId.tryParse(r'$0123456789abcdef'), isNotNull);
      expect(EventId.tryParse('invalid'), isNull);
      expect(EventId.tryParse(null), isNull);
    });

    test('retains permissive parsing for a legacy empty localpart', () {
      final event = EventId(r'$:example.com');
      expect(event.isValid, isTrue);
      expect(EventId.tryParse(event.value)?.value, event.value);
    });

    test('fromParts preserves an explicitly empty domain', () {
      final event = EventId.fromParts('event', '');
      expect(event.value, r'$event:');
      expect(event.isValid, isFalse);
    });

    test('trailing colon has no domain', () {
      final event = EventId(r'$event:');
      expect(event.value, r'$event:');
      expect(event.isValid, isFalse);
      expect(event.domain, isNull);
    });

    test('malformed event ID does not throw', () {
      final malformed = EventId('not_an_event_id');
      expect(malformed.isValid, isFalse);
    });
  });

  group('DeviceId extension type', () {
    test('valid device ID', () {
      final device = DeviceId('DEVICE123');
      expect(device.isValid, isTrue);
      expect(device.value, 'DEVICE123');
      expect(device.toJson(), 'DEVICE123');

      expect(DeviceId.tryParse('DEVICE123'), isNotNull);
      expect(DeviceId.tryParse(''), isNull);
      expect(DeviceId.tryParse(null), isNull);
    });

    test('device ID with Unicode characters', () {
      final device = DeviceId('device_📱');
      expect(device.isValid, isTrue);
    });

    test('empty device ID does not throw', () {
      final empty = DeviceId('');
      expect(empty.isValid, isFalse);
    });

    test('rejects NUL byte and unpaired surrogates', () {
      final nulDevice = DeviceId('dev\u0000ice');
      expect(nulDevice.isValid, isFalse);

      final surrogateDevice = DeviceId('\uD800');
      expect(surrogateDevice.isValid, isFalse);
    });
  });

  group('server name validation', () {
    bool isValidServerName(String serverName) =>
        UserId('@alice:$serverName').isValid;

    test('validates IPv4, IPv6, domain names, and ports', () {
      expect(isValidServerName('matrix.org'), isTrue);
      expect(isValidServerName('matrix.org:8448'), isTrue);
      expect(isValidServerName('192.168.1.1'), isTrue);
      expect(isValidServerName('192.168.1.1:8008'), isTrue);
      expect(isValidServerName('[::1]'), isTrue);
      expect(isValidServerName('[::1]:8448'), isTrue);
      expect(isValidServerName('localhost'), isTrue);
      expect(isValidServerName('matrix.org.'), isTrue);

      expect(isValidServerName(''), isFalse);
      expect(isValidServerName('[invalid-ipv6]'), isFalse);
      expect(isValidServerName('[1:2:3:4:5:6:7::8]'), isFalse);
      expect(isValidServerName('999.999.999.999'), isFalse);
      expect(isValidServerName('matrix.org:notaport'), isFalse);
    });

    test(
      'uses Matrix server-name grammar without extra DNS or port policy',
      () {
        expect(isValidServerName('123'), isTrue);
        expect(isValidServerName('192.168.1'), isTrue);
        expect(isValidServerName('matrix.org:0'), isTrue);
        expect(isValidServerName('matrix.org:70000'), isTrue);
        expect(isValidServerName('[::1]:70000'), isTrue);
        expect(isValidServerName('matrix.org:123456'), isFalse);
      },
    );
  });
}
