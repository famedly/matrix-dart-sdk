// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/src/database/sqflite_box.dart'
    if (dart.library.js_interop) 'package:matrix/src/database/indexeddb_box.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

void main() {
  group('Box tests', () {
    late BoxCollection collection;
    const boxNames = <String>{'cats', 'dogs'};
    const data = {'name': 'Fluffy', 'age': 2};
    const data2 = {'name': 'Loki', 'age': 4};
    Database? db;
    const isWeb = bool.fromEnvironment('dart.library.js_interop');
    setUp(() async {
      if (!isWeb) {
        db = await databaseFactoryFfi.openDatabase(':memory:');
      }
      collection = await BoxCollection.open(
        'testbox',
        boxNames,
        sqfliteDatabase: db,
        sqfliteFactory: isWeb ? null : databaseFactoryFfi,
      );
    });

    test('Box.put and Box.get', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      expect(await box.get('fluffy'), data);
      await box.clear();
    });

    test('Box.getAll', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      expect(await box.getAll(['fluffy', 'loki']), [data, data2]);
      await box.clear();
    });

    test('Box.getAllKeys', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      expect(await box.getAllKeys(), ['fluffy', 'loki']);
      await box.clear();
    });

    test('Box.getAllValues', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      expect(await box.getAllValues(), {'fluffy': data, 'loki': data2});
      await box.clear();
    });

    test(
      'Box.getAllValues with a key added after the keys were cached',
      () async {
        final box = collection.openBox<Map>('cats');
        await box.put('fluffy', data);

        // Populate the key cache, like any earlier read from the box does.
        expect(await box.getAllKeys(), ['fluffy']);

        // 'alpha' sorts before 'fluffy', so the order the keys were written in
        // differs from the order the box stores them in.
        await box.put('alpha', data2);

        expect(await box.getAllValues(), {'fluffy': data, 'alpha': data2});
        await box.clear();
      },
    );

    test('Box.delete', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      await box.delete('fluffy');
      expect(await box.get('fluffy'), null);
      await box.clear();
    });

    test('Box.delete in transaction', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      await collection.transaction(() async {
        await box.delete('fluffy');
        expect(await box.get('fluffy'), null);
      });
      expect(await box.get('fluffy'), null);
      await box.clear();
    });

    test('Box.put after a failed transaction reaches the store', () async {
      final box = collection.openBox<String>('cats');
      await expectLater(
        collection.transaction(() async => throw Exception('failed')),
        throwsException,
      );
      await box.put('k', 'v');
      box.clearQuickAccessCache();
      expect(await box.get('k'), 'v');
      await box.clear();
    });

    test('Nested transaction joins the outer one', () async {
      final box = collection.openBox<String>('cats');
      await collection.transaction(() async {
        await box.put('k', 'old');
        await collection.transaction(() => box.put('nested', 'v'));
        await box.put('k', 'new');

        // Nothing is committed before the outer transaction ends.
        box.clearQuickAccessCache();
        expect(await box.getAllKeys(), isEmpty);
      });
      box.clearQuickAccessCache();
      expect(await box.getAllValues(), {'k': 'new', 'nested': 'v'});
      await box.clear();
    });

    test('Collection.clear keeps its order in a transaction', () async {
      final box = collection.openBox<String>('cats');
      await collection.transaction(() async {
        await box.put('before', 'v');
        await collection.transaction(() => box.put('nested', 'v'));
        await collection.clear();
        await box.put('after', 'v');
      });
      box.clearQuickAccessCache();
      expect(await box.getAllValues(), {'after': 'v'});
      await box.clear();
    });

    test('Collection.clear waits for a running transaction', () async {
      final box = collection.openBox<String>('cats');
      final transaction = collection.transaction(() async {
        await box.put('k', 'v');
        await Future.delayed(const Duration(milliseconds: 50));
      });
      await collection.clear();
      await transaction;
      box.clearQuickAccessCache();
      expect(await box.getAllValues(), isEmpty);
    });

    test('Reads in a transaction do not cache outdated data', () async {
      final box = collection.openBox<String>('cats');
      await box.put('a', 'old');
      await box.put('b', 'old');
      await box.put('c', 'old');
      box.clearQuickAccessCache();
      await collection.transaction(() async {
        final pendingGet = box.get('c');
        await collection.transaction(() async {
          await box.put('a', 'new');
          await box.put('c', 'new');
          await box.put('d', 'new');
        });
        await pendingGet;
        await box.getAll(['a', 'b']);
        await box.getAllKeys();
      });
      expect(await box.get('a'), 'new');
      expect(await box.get('c'), 'new');
      expect(await box.getAllKeys(), unorderedEquals(['a', 'b', 'c', 'd']));
      await box.clear();
    });

    test('Box.deleteAll', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      await box.deleteAll(['fluffy', 'loki']);
      expect(await box.get('fluffy'), null);
      expect(await box.get('loki'), null);
      await box.clear();
    });

    test('Box.deleteAll keeps its order in a transaction', () async {
      final box = collection.openBox<String>('cats');
      await box.put('a', 'old');
      await box.put('b', 'old');
      await collection.transaction(() async {
        await collection.transaction(() => box.deleteAll(['a', 'b']));
        await box.put('b', 'new');
      });
      box.clearQuickAccessCache();
      expect(await box.getAllValues(), {'b': 'new'});
      await box.clear();
    });

    test('Box.clear', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      await box.clear();
      expect(await box.get('fluffy'), null);
      expect(await box.get('loki'), null);
    });

    test('Box<Map> preserves int and double types after cache clear', () async {
      final box = collection.openBox<Map>('cats');
      const payload = {
        'notification_count': 0,
        'highlight_count': 3,
        'origin_server_ts': 1735380000000,
        'negative': -42,
        'ratio': 0.75,
        'nested': {
          'width': 1920,
          'height': 1080,
          'scale': -1.5,
          'items': [
            1,
            2.5,
            {'count': 7},
          ],
        },
      };
      await box.put('room', payload);
      box.clearQuickAccessCache();

      void assertTypes(Map? loaded) {
        expect(loaded, isNotNull);
        expect(loaded!['notification_count'], allOf(isA<int>(), 0));
        expect(loaded['highlight_count'], allOf(isA<int>(), 3));
        expect(loaded['origin_server_ts'], allOf(isA<int>(), 1735380000000));
        expect(loaded['negative'], allOf(isA<int>(), -42));
        expect(loaded['ratio'], allOf(isA<double>(), 0.75));
        final nested = loaded['nested'] as Map;
        expect(nested['width'], allOf(isA<int>(), 1920));
        expect(nested['height'], allOf(isA<int>(), 1080));
        expect(nested['scale'], allOf(isA<double>(), -1.5));
        final items = nested['items'] as List;
        expect(items[0], allOf(isA<int>(), 1));
        expect(items[1], allOf(isA<double>(), 2.5));
        expect((items[2] as Map)['count'], allOf(isA<int>(), 7));
      }

      assertTypes(await box.get('room'));

      box.clearQuickAccessCache();
      assertTypes((await box.getAll(['room'])).single);

      box.clearQuickAccessCache();
      assertTypes((await box.getAllValues())['room']);

      await box.clear();
    });

    test(
      'Box<List> preserves int and double types after cache clear',
      () async {
        final box = collection.openBox<List>('dogs');
        const payload = [
          1,
          2.5,
          {'ts': 1735380000000},
        ];
        await box.put('list', payload);
        box.clearQuickAccessCache();

        final loaded = await box.get('list');
        expect(loaded, isNotNull);
        expect(loaded![0], allOf(isA<int>(), 1));
        expect(loaded[1], allOf(isA<double>(), 2.5));
        expect((loaded[2] as Map)['ts'], allOf(isA<int>(), 1735380000000));

        await box.clear();
      },
    );

    test('Box.close', () async {
      await collection.close();
    });

    test('Collection.deleteDatabase', () async {
      await collection.deleteDatabase(
        db?.path ?? '',
        isWeb ? null : databaseFactoryFfi,
      );
    });
  });
}
