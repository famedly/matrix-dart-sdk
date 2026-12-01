// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/matrix.dart';
import 'package:matrix/msc_extensions/msc_3814_dehydrated_devices/api.dart';
import 'package:test/test.dart';

import '../fake_client.dart';

void main() {
  /// All Tests related to device keys
  group('Dehydrated Devices', () {
    test('API calls', () async {
      final client = await getClient();

      final ret = await client.uploadDehydratedDevice(
        deviceId: 'DEHYDDEV',
        initialDeviceDisplayName: 'DehydratedDevice',
        deviceData: {'algorithm': 'some.famedly.proprietary.algorith'},
      );
      expect(
        FakeMatrixApi.calledEndpoints.containsKey(
          '/client/unstable/org.matrix.msc3814.v1/dehydrated_device',
        ),
        true,
      );
      expect(ret.isNotEmpty, true);
      final device = await client.getDehydratedDevice();
      expect(device.deviceId, 'DEHYDDEV');
      expect(
        device.deviceData?['algorithm'],
        'some.famedly.proprietary.algorithm',
      );

      final events = await client.getDehydratedDeviceEvents(device.deviceId);
      expect(events.events?.length, 1);
      expect(events.nextBatch, 'd1');
    });

    test(
      'reads the events of a device signed before this login self-signed',
      tags: 'olm',
      () async {
        final client = await getClient()
          ..enableDehydratedDevices = true;
        final api = FakeMatrixApi.currentApi!.api;
        api['GET']!['/client/unstable/org.matrix.msc3814.v1/dehydrated_device'] =
            (_) => {
              'device_id': client.deviceID,
              'device_data': {
                'algorithm': 'com.famedly.dehydrated_device.raw_olm_account.v2',
                'device': pickledOlmAccount,
              },
            };
        final eventsPath =
            '/client/unstable/org.matrix.msc3814.v1/dehydrated_device/${client.deviceID}/events?limit=100';
        api['POST']![eventsPath] = (_) => {'events': []};
        client.userDeviceKeys[client.userID]!.masterKey!.setDirectVerified(
          false,
        );
        final ssss = client.encryption!.ssss.open(
          EventTypes.CrossSigningMasterKey,
        );
        await ssss.unlock(recoveryKey: ssssKey, postUnlock: false);
        await ssss.store('org.matrix.msc3814', client.userID!);
        FakeMatrixApi.calledEndpoints.clear();

        await client.dehydratedDeviceSetup(ssss);

        expect(FakeMatrixApi.calledEndpoints.containsKey(eventsPath), true);
        await client.dispose(closeDatabase: true);
      },
    );
  });
}
