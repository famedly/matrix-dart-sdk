// SPDX-FileCopyrightText: 2019-Present, 2020, 2021 Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:slugify/slugify.dart';

import '../../matrix_api_lite.dart';
import '../room.dart';

extension ImagePackRoomExtension on Room {
  /// Get all the active image packs for the specified [usage], mapped by their slug
  Map<String, ImagePackContent> getImagePacks([ImagePackUsage? usage]) {
    final allMxcs = <Uri>{}; // used for easy deduplication
    final packs = <String, ImagePackContent>{};

    void addImagePack(ImagePackContent? imagePack, {Room? room, String? slug}) {
      if (imagePack == null) return;
      final finalSlug = slugify(slug ?? 'pack');
      for (final entry in imagePack.images.entries) {
        final image = entry.value;
        if (allMxcs.contains(image.url)) {
          continue;
        }
        final imageUsage = image.usage ?? imagePack.pack.usage;
        if (usage != null &&
            imageUsage != null &&
            imageUsage.isNotEmpty &&
            !imageUsage.contains(usage)) {
          continue;
        }
        packs
                .putIfAbsent(
                  finalSlug,
                  () => ImagePackContent.fromJson({})
                    ..pack.displayName =
                        imagePack.pack.displayName ??
                        room?.getLocalizedDisplayname() ??
                        finalSlug
                    ..pack.avatarUrl = imagePack.pack.avatarUrl ?? room?.avatar
                    ..pack.attribution = imagePack.pack.attribution,
                )
                .images[entry.key] =
            image;
        allMxcs.add(image.url);
      }
    }

    // first we add the user image pack
    addImagePack(
      client.accountData['im.ponies.user_emotes']?.parsedImagePackContent,
      slug: 'user',
    );
    // next we add all the external image packs
    final packRooms =
        client.accountData[EventTypes.UserImagePackRooms] ??
        client.accountData['im.ponies.emote_rooms'];
    final rooms = packRooms?.content.tryGetMap<String, Object?>('rooms');
    if (packRooms != null && rooms != null) {
      for (final roomEntry in rooms.entries) {
        final roomId = roomEntry.key;
        final room = client.getRoomById(RoomId(roomId));
        final roomEntryValue = roomEntry.value;
        if (room != null && roomEntryValue is Map<String, Object?>) {
          for (final stateKeyEntry in roomEntryValue.entries) {
            final stateKey = stateKeyEntry.key;
            final fallbackSlug =
                '${room.getLocalizedDisplayname()}-${stateKey.isNotEmpty ? '$stateKey-' : ''}${room.id}';
            addImagePack(
              room.getImagePackByStateKey(stateKey),
              room: room,
              slug: fallbackSlug,
            );
          }
        }
      }
    }
    // finally we add all of this rooms state
    for (final stateKey in imagePackStateKeys) {
      addImagePack(
        getImagePackByStateKey(stateKey),
        room: this,
        slug: stateKey.isNotEmpty ? stateKey : 'room',
      );
    }
    return packs;
  }

  /// Get a flat view of all the image packs of a specified [usage], that is a map of all
  /// slugs to a map of the image code to their mxc url
  Map<String, Map<String, String>> getImagePacksFlat([ImagePackUsage? usage]) =>
      getImagePacks(usage).map(
        (k, v) =>
            MapEntry(k, v.images.map((k, v) => MapEntry(k, v.url.toString()))),
      );

  /// The sorted state keys of all image packs defined in this room.
  List<String> get imagePackStateKeys => {
    ...?states[EventTypes.RoomImagePack]?.keys,
    ...?states['im.ponies.room_emotes']?.keys,
  }.toList()..sort();

  /// A fresh copy of the image pack with the given [stateKey] in this room,
  /// preferring the stable event type over the unstable one.
  ImagePackContent? getImagePackByStateKey(String stateKey) =>
      (getState(EventTypes.RoomImagePack, stateKey) ??
              getState('im.ponies.room_emotes', stateKey))
          ?.parsedImagePackContent;

  /// Sends the image pack as `m.room.image_pack` state event.
  Future<void> setImagePack(ImagePackContent pack, {String stateKey = ''}) =>
      client.setRoomStateWithKey(
        id,
        EventTypes.RoomImagePack,
        stateKey,
        pack.toJson(),
      );
}
