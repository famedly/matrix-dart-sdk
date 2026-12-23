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

    test('Box.getAll prefers uncommitted values over the store', () async {
      final box = collection.openBox<String>('cats');
      await box.put('k', 'old');
      await box.put('deleted', 'v');
      await collection.transaction(() async {
        await box.put('k', 'new');
        await box.delete('deleted');
        expect(await box.getAll(['k', 'deleted', 'missing']), [
          'new',
          null,
          null,
        ]);
        expect(await box.get('k'), 'new');
      });
      await box.clear();
    });

    test('Box.getAll remembers missing keys', () async {
      final box = collection.openBox<String>('cats');
      expect(await box.getAll(['k']), [null]);
      // Another box instance has its own cache, so only the store changes.
      await collection.openBox<String>('cats').put('k', 'v');
      expect(await box.get('k'), null);
      await box.clear();
    });

    test('Transaction keeps the order of writes, deletes and clears', () async {
      final cats = collection.openBox<String>('cats');
      final dogs = collection.openBox<String>('dogs');
      await cats.put('stored', 'v');
      await collection.transaction(() async {
        await dogs.put('k', 'v');
        await cats.put('cleared', 'v');
        await cats.clear();
        await cats.put('a', '1');
        await cats.delete('a');
        await cats.put('a', '2');
        await cats.put('b', '1');
        await cats.put('c', '1');
        await cats.deleteAll(['b', 'c']);
        await cats.put('c', '2');
        await cats.put('d', '1');
        await cats.delete('d');
      });
      expect(await cats.getAllValues(), {'a': '2', 'c': '2'});
      expect(await dogs.getAllValues(), {'k': 'v'});
      await cats.clear();
      await dogs.clear();
    });

    test('Transaction encodes only the last value of a key', () async {
      final box = collection.openBox<Map>('cats');
      final value = _CountingValue();
      await collection.transaction(() async {
        await box.put('k', {'v': value});
        await box.put('k', {'v': value});
      });
      expect(value.encoded, 1);
      await box.clear();
    }, skip: isWeb ? 'IndexedDB does not encode to JSON' : false);

    test('Box.deleteAll', () async {
      final box = collection.openBox<Map>('cats');
      await box.put('fluffy', data);
      await box.put('loki', data2);
      await box.deleteAll(['fluffy', 'loki']);
      expect(await box.get('fluffy'), null);
      expect(await box.get('loki'), null);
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

class _CountingValue {
  int encoded = 0;

  int toJson() => ++encoded;
}
