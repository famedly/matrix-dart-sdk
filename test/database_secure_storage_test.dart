// SPDX-FileCopyrightText: 2026 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:matrix/matrix.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

void main() {
  group('MatrixSdkDatabase secure storage', () {
    late Map<String, String> secureStore;
    late MatrixSdkDatabase database;
    final writtenKeys = <String>[];
    const name = 'secure_storage_test';

    setUp(() async {
      secureStore = {};
      writtenKeys.clear();
      database = await MatrixSdkDatabase.init(
        name,
        database: await databaseFactoryFfi.openDatabase(
          ':memory:',
          options: OpenDatabaseOptions(singleInstance: false),
        ),
        sqfliteFactory: databaseFactoryFfi,
        secureStorage: (
          read: (key) async => secureStore[key],
          write: (key, value) async {
            writtenKeys.add(key);
            secureStore[key] = value;
          },
          delete: (key) async => secureStore.remove(key),
        ),
      );
    });

    test('storeClient and updateClientKeys write to secure storage', () async {
      await database.storeClient(
        homeserverUrl: 'https://example.org',
        token: 'token',
        refreshToken: 'refresh',
        userId: UserId('@alice:example.org'),
        deviceId: DeviceId('DEVICE'),
        olmAccount: 'olm1',
      );
      final stored =
          jsonDecode(secureStore['client_data_$name']!) as Map<String, Object?>;
      expect(stored['token'], 'token');
      expect(stored['refresh_token'], 'refresh');
      expect(stored.containsKey('token_expires_at'), isFalse);
      expect(secureStore['olm_account_$name'], 'olm1');

      await database.updateClientKeys('olm2');
      expect(secureStore['olm_account_$name'], 'olm2');

      final client = await database.getClient(name);
      expect(client?['olm_account'], 'olm2');
      expect(client?['user_id'], '@alice:example.org');
      expect(client?['device_id'], 'DEVICE');
    });

    test('getClient prefers secure storage values', () async {
      await database.storeClient(
        homeserverUrl: 'https://example.org',
        token: 'token',
        userId: UserId('@alice:example.org'),
      );
      secureStore['client_data_$name'] = jsonEncode({'token': 'secure'});
      final client = await database.getClient(name);
      expect(client?['token'], 'secure');
      expect(client?['homeserver_url'], 'https://example.org');
    });

    test('SSSS cache is stored in secure storage', () async {
      const type = EventTypes.MegolmBackup;
      await database.storeSSSSCache(type, 'keyId', 'ciphertext', 'content');
      expect(secureStore['ssss_cache_${name}_$type'], isNotNull);

      final cache = await database.getSSSSCache(type);
      expect(cache?.content, 'content');

      await database.clearSSSSCache();
      expect(secureStore, isEmpty);
      expect(await database.getSSSSCache(type), isNull);
    });

    test('a key update writes nothing but the olm account', () async {
      await database.storeClient(
        homeserverUrl: 'https://example.org',
        token: 'token',
        userId: UserId('@alice:example.org'),
      );
      writtenKeys.clear();
      await database.updateClientKeys('olm');

      expect(writtenKeys, ['olm_account_$name']);
    });

    test('a token update keeps the rest of the client data', () async {
      await database.storeClient(
        homeserverUrl: 'https://example.org',
        token: 'token',
        tokenExpiresAt: DateTime.now(),
        refreshToken: 'refresh',
        userId: '@alice:example.org',
        deviceId: 'DEVICE',
        olmAccount: 'olm',
      );
      writtenKeys.clear();
      await database.updateClientTokens(
        token: 'token2',
        refreshToken: 'r2',
        oidcClientId: 'oidc',
      );

      expect(writtenKeys, ['client_data_$name']);
      final stored =
          jsonDecode(secureStore['client_data_$name']!) as Map<String, Object?>;
      expect(stored['token'], 'token2');
      expect(stored['refresh_token'], 'r2');
      expect(stored['oidc_client_id'], 'oidc');
      expect(stored.containsKey('token_expires_at'), isFalse);
      expect(stored['device_id'], 'DEVICE');
      expect((await database.getClient(name))?['olm_account'], 'olm');
    });

    test('a token update rebuilds missing client data', () async {
      await database.storeClient(
        homeserverUrl: 'https://example.org',
        token: 'token',
        userId: '@alice:example.org',
        deviceId: 'DEVICE',
        prevBatch: 'prev',
        olmAccount: 'olm',
      );
      secureStore.remove('client_data_$name');
      await database.updateClientTokens(token: 'token2', refreshToken: 'r2');

      expect(jsonDecode(secureStore['client_data_$name']!), {
        'homeserver_url': 'https://example.org',
        'token': 'token2',
        'user_id': '@alice:example.org',
        'refresh_token': 'r2',
        'device_id': 'DEVICE',
      });
    });

    test('an olm account in the client data is still read', () async {
      secureStore['client_data_$name'] = jsonEncode({
        'homeserver_url': 'https://example.org',
        'token': 'token',
        'user_id': '@alice:example.org',
        'olm_account': 'olm',
      });

      expect((await database.getClient(name))?['olm_account'], 'olm');
    });

    test('getSSSSCache copies a cache only the database has', () async {
      const type = EventTypes.MegolmBackup;
      await database.storeSSSSCache(type, 'keyId', 'ciphertext', 'content');
      secureStore.clear();

      expect((await database.getSSSSCache(type))?.content, 'content');
      expect(secureStore['ssss_cache_${name}_$type'], isNotNull);
    });

    test('clear wipes secure storage', () async {
      await database.storeClient(
        homeserverUrl: 'https://example.org',
        token: 'token',
        userId: UserId('@alice:example.org'),
        olmAccount: 'olm',
      );
      await database.storeSSSSCache(
        EventTypes.CrossSigningSelfSigning,
        'keyId',
        'ciphertext',
        'content',
      );
      await database.clear();
      expect(secureStore, isEmpty);
      expect(await database.getClient(name), isNull);
    });
  });
}
