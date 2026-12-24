// SPDX-FileCopyrightText: 2019-Present Famedly GmbH
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:mime/mime.dart';

import '../matrix.dart';
import 'utils/multipart_request_progress.dart';

/// Generated video thumbnails per client and event id; `null` means failed.
/// Encrypted videos' thumbnails live only here, never on disk.
final _generatedVideoThumbnails = Expando<Map<String, MatrixImageFile?>>();

/// Previews that went past their claimed size, per client and event id, so
/// they are not downloaded again.
final _oversizedPreviews = Expando<Map<String, FileTooBigMatrixException>>();
const _maxPreviewsInMemory = 100;

/// Puts [value] last in [memory], dropping the oldest entry once it is full.
void _rememberPreview<T>(Map<String, T> memory, String eventId, T value) {
  memory.remove(eventId);
  if (memory.length >= _maxPreviewsInMemory) memory.remove(memory.keys.first);
  memory[eventId] = value;
}

Uri? _tryParseUrl(String? url) =>
    url == null || url.isEmpty ? null : Uri.tryParse(url);

/// The `info` or `thumbnail_info` of a file event.
@immutable
class AttachmentInfo {
  final String? mimetype;

  /// Size in bytes as claimed by the sender.
  final int? size;
  final int? width;
  final int? height;

  /// Duration in milliseconds of audio and video.
  final int? duration;
  final String? blurhash;

  const AttachmentInfo({
    this.mimetype,
    this.size,
    this.width,
    this.height,
    this.duration,
    this.blurhash,
  });

  AttachmentInfo.fromJson(Map<String, Object?> json)
    : mimetype = json.tryGet<String>('mimetype')?.toLowerCase(),
      size = json.tryGet<int>('size'),
      width = json.tryGet<int>('w'),
      height = json.tryGet<int>('h'),
      duration = json.tryGet<int>('duration'),
      blurhash = json.tryGet<String>('xyz.amorgan.blurhash');

  Map<String, Object?> toJson() => {
    'mimetype': ?mimetype,
    'size': ?size,
    'w': ?width,
    'h': ?height,
    'duration': ?duration,
    'xyz.amorgan.blurhash': ?blurhash,
  };
}

/// The `EncryptedFile` of an encrypted file event, see
/// https://spec.matrix.org/latest/client-server-api/#extensions-to-mroommessage-msgtypes
@immutable
class EncryptedAttachmentFile {
  final Uri url;
  final String v;
  final String iv;
  final Map<String, String> hashes;

  // JWK fields of `key`
  final String k;
  final String kty;
  final String alg;
  final bool ext;
  final List<String> keyOps;

  const EncryptedAttachmentFile({
    required this.url,
    required this.v,
    required this.iv,
    required this.hashes,
    required this.k,
    required this.kty,
    required this.alg,
    required this.ext,
    required this.keyOps,
  });

  String? get sha256 => hashes['sha256'];

  /// Returns null if a required field is missing.
  static EncryptedAttachmentFile? tryFromJson(Map<String, Object?> json) {
    final url = _tryParseUrl(json.tryGet<String>('url'));
    final key = json.tryGetMap<String, Object?>('key');
    final k = key?.tryGet<String>('k');
    final iv = json.tryGet<String>('iv');
    final hashes = json.tryGetMap<String, String>('hashes');
    if (url == null ||
        key == null ||
        k == null ||
        iv == null ||
        hashes == null) {
      return null;
    }
    return EncryptedAttachmentFile(
      url: url,
      v: json.tryGet<String>('v') ?? 'v2',
      iv: iv,
      hashes: Map.unmodifiable(hashes),
      k: k,
      kty: key.tryGet<String>('kty') ?? 'oct',
      alg: key.tryGet<String>('alg') ?? 'A256CTR',
      ext: key.tryGet<bool>('ext') ?? true,
      keyOps: List.unmodifiable(key.tryGetList<String>('key_ops') ?? []),
    );
  }

  Map<String, Object?> toJson() => {
    'url': url.toString(),
    'v': v,
    'iv': iv,
    'hashes': hashes,
    'key': {'k': k, 'kty': kty, 'alg': alg, 'ext': ext, 'key_ops': keyOps},
  };
}

/// The file attached to an `m.room.message` (image, video, audio, file) or
/// `m.sticker` event. Get it via [Event.attachment].
@immutable
class EventAttachment {
  final Event event;

  final AttachmentInfo info;

  /// Blank if the event has no `info.thumbnail_info`.
  final AttachmentInfo thumbnailInfo;

  /// Set if the attachment is encrypted.
  final EncryptedAttachmentFile? file;

  /// Set if the thumbnail is encrypted.
  final EncryptedAttachmentFile? thumbnailFile;

  /// The mxc url of the attachment. Null for local events whose file is not
  /// uploaded yet.
  final Uri? mxcUrl;

  /// The mxc url of the thumbnail, or null if not present.
  final Uri? thumbnailMxcUrl;

  /// The mimetype of the attachment, or a blank string if not present.
  final String mimetype;

  /// The mimetype of the thumbnail, or a blank string if not present.
  final String thumbnailMimetype;

  /// The `filename` of the event, falling back to its body.
  final String filename;

  const EventAttachment._(
    this.event, {
    required this.info,
    required this.thumbnailInfo,
    required this.file,
    required this.thumbnailFile,
    required this.mxcUrl,
    required this.thumbnailMxcUrl,
    required this.mimetype,
    required this.thumbnailMimetype,
    required this.filename,
  });

  static const _attachmentMessageTypes = {
    MessageTypes.Image,
    MessageTypes.Video,
    MessageTypes.Audio,
    MessageTypes.File,
    MessageTypes.Sticker,
  };

  /// Returns null if [event] is not a file event or its content has no valid
  /// file.
  static EventAttachment? fromEvent(Event event) {
    if (![EventTypes.Message, EventTypes.Sticker].contains(event.type) ||
        !_attachmentMessageTypes.contains(event.messageType)) {
      return null;
    }
    final content = event.content;
    final fileJson = content.tryGetMap<String, Object?>('file');
    final file = fileJson == null
        ? null
        : EncryptedAttachmentFile.tryFromJson(fileJson);
    if (fileJson != null && file == null) return null;
    final url = file?.url ?? _tryParseUrl(content.tryGet<String>('url'));
    // Local echoes of file events get their url only after the upload.
    final isLocalUpload = event.transactionId != null && !event.status.isSent;
    if (url == null && !isLocalUpload) return null;

    final infoJson =
        content.tryGetMap<String, Object?>('info') ?? <String, Object?>{};
    final info = AttachmentInfo.fromJson(infoJson);
    final thumbnailInfo = AttachmentInfo.fromJson(
      infoJson.tryGetMap<String, Object?>('thumbnail_info') ?? {},
    );
    final thumbnailFileJson = infoJson.tryGetMap<String, Object?>(
      'thumbnail_file',
    );
    final thumbnailFile = thumbnailFileJson == null
        ? null
        : EncryptedAttachmentFile.tryFromJson(thumbnailFileJson);

    return EventAttachment._(
      event,
      info: info,
      thumbnailInfo: thumbnailInfo,
      file: file,
      thumbnailFile: thumbnailFile,
      mxcUrl: url,
      thumbnailMxcUrl:
          thumbnailFile?.url ??
          _tryParseUrl(infoJson.tryGet<String>('thumbnail_url')),
      // Some clients put the mimetype into the EncryptedFile
      mimetype:
          info.mimetype ??
          fileJson?.tryGet<String>('mimetype')?.toLowerCase() ??
          '',
      thumbnailMimetype:
          thumbnailInfo.mimetype ??
          thumbnailFileJson?.tryGet<String>('mimetype')?.toLowerCase() ??
          '',
      filename: content.tryGet<String>('filename') ?? event.body,
    );
  }

  Client get _client => event.room.client;

  /// Whether the event has a thumbnail.
  bool get hasThumbnail => thumbnailMxcUrl != null;

  /// Whether the attachment is encrypted.
  bool get isEncrypted => file != null;

  /// Whether the thumbnail is encrypted.
  bool get isThumbnailEncrypted => thumbnailFile != null;

  /// Whether `downloadAndDecrypt(getThumbnail: true)` returns an image, either
  /// the event's thumbnail or a generated one.
  bool get canProvideThumbnail => hasThumbnail || _canGenerateVideoThumbnail;

  /// Gets the mxc url of the attachment or thumbnail, taking sizes into
  /// account, or null if not present.
  Uri? getMxcUrl({bool getThumbnail = false}) {
    // Only images can fall back to their original bytes as a preview, so the
    // size-based discard must not apply to other types like m.video.
    if (getThumbnail &&
        event.messageType == MessageTypes.Image &&
        info.size != null &&
        thumbnailInfo.size != null &&
        info.size! <= thumbnailInfo.size!) {
      getThumbnail = false;
    }
    if (getThumbnail && !hasThumbnail) {
      getThumbnail = false;
    }
    return getThumbnail ? thumbnailMxcUrl : mxcUrl;
  }

  // size determined from an approximate 800x800 jpeg thumbnail with method=scale
  static const minNoThumbSize = 80 * 1024;

  /// Gets the attachment https URL to display in the timeline, taking into account if the original image is tiny.
  /// Returns null for encrypted rooms or if the image can't be fetched via http url.
  /// Set [getThumbnail] to true to fetch the thumbnail, set [width], [height] and [method]
  /// for the respective thumbnailing properties.
  /// [minNoThumbSize] is the minimum size that an original image may be to not fetch its thumbnail, defaults to 80k
  /// [useThumbnailMxcUrl] says weather to use the mxc url of the thumbnail, rather than the original attachment.
  ///  [animated] says weather the thumbnail is animated
  ///
  /// Throws an exception if the scheme is not `mxc` or the homeserver is not
  /// set.
  ///
  /// Scanner and authenticated media URLs may need an authorization header:
  /// `headers: {"authorization": "Bearer ${client.accessToken}"}`
  Future<Uri?> getUri({
    bool getThumbnail = false,
    bool useThumbnailMxcUrl = false,
    double width = 800.0,
    double height = 800.0,
    ThumbnailMethod method = ThumbnailMethod.scale,
    int minNoThumbSize = minNoThumbSize,
    bool animated = false,
    bool skipScanner = false,
  }) async {
    if (isEncrypted) return null; // can't url-thumbnail in encrypted rooms
    final mxcUrl = useThumbnailMxcUrl
        ? (isThumbnailEncrypted ? null : thumbnailMxcUrl)
        : this.mxcUrl;
    if (mxcUrl == null) return null;

    // if we have as method scale, we can return safely the original image, should it be small enough
    final size = (useThumbnailMxcUrl ? thumbnailInfo : info).size;
    if (getThumbnail &&
        method == ThumbnailMethod.scale &&
        size != null &&
        size < minNoThumbSize) {
      getThumbnail = false;
    }
    if (getThumbnail) {
      return await mxcUrl.getThumbnailUri(
        _client,
        width: width,
        height: height,
        method: method,
        animated: animated,
        skipScanner: skipScanner,
      );
    }
    return await mxcUrl.getDownloadUri(_client, skipScanner: skipScanner);
  }

  /// Returns if the attachment is in the local store
  Future<bool> isInLocalStore({bool getThumbnail = false}) async {
    final mxcUrl = getMxcUrl(getThumbnail: getThumbnail);
    if (mxcUrl == null) {
      throw "This event hasn't any attachment or thumbnail.";
    }
    getThumbnail = mxcUrl != this.mxcUrl;
    // Is this file storeable?
    final size = (getThumbnail ? thumbnailInfo : info).size;
    final database = _client.database;
    if (size == null || size > database.maxFileSize) return false;
    return await database.getFile(mxcUrl) != null;
  }

  /// The name a thumbnail of the file [filename] is stored under. Only gets a
  /// file extension if the mimetype of the thumbnail is actually known,
  /// instead of guessing one.
  String _thumbnailFileName(String filename) {
    final extension = extensionFromMime(thumbnailMimetype);
    return '$filename.thumbnail${extension == null ? '' : '.$extension'}';
  }

  /// Returns the file of a local event which is not uploaded yet.
  @internal
  Future<MatrixFile?> getCachedFile({bool getThumbnail = false}) async {
    final transactionId = event.transactionId;
    if (transactionId == null) return null;

    if (getThumbnail) {
      final thumbnailBytes = await _client.database.getFile(
        Uri(scheme: 'cache', host: 'thumbnail', path: transactionId),
      );
      if (thumbnailBytes != null) {
        return MatrixImageFile(
          bytes: thumbnailBytes,
          name: _thumbnailFileName(filename),
          mimeType: thumbnailMimetype,
          width: thumbnailInfo.width,
          height: thumbnailInfo.height,
          blurhash: thumbnailInfo.blurhash,
        );
      }

      // If a thumbnail does not exist, we should return null.
      // Otherwise it sends the original file as a thumbnail back.
      return null;
    }

    final fileBytes = await _client.database.getFile(
      Uri(scheme: 'cache', host: 'file', path: transactionId),
    );
    if (fileBytes == null) {
      await event.cancelSend();
      throw Exception('Can not try to send again. File is no longer cached.');
    }
    return switch (event.messageType) {
      MessageTypes.Video => MatrixVideoFile(
        bytes: fileBytes,
        name: filename,
        mimeType: mimetype,
        duration: info.duration,
        width: info.width,
        height: info.height,
      ),
      MessageTypes.Audio => MatrixAudioFile(
        bytes: fileBytes,
        name: filename,
        mimeType: mimetype,
        duration: info.duration,
      ),
      MessageTypes.Image => MatrixImageFile(
        bytes: fileBytes,
        name: filename,
        mimeType: mimetype,
        width: info.width,
        height: info.height,
        blurhash: info.blurhash,
      ),
      MessageTypes.File ||
      _ => MatrixFile(bytes: fileBytes, name: filename, mimeType: mimetype),
    };
  }

  /// Downloads (and decrypts if necessary) the attachment and returns it as a
  /// [MatrixFile]. Set [getThumbnail] to true to download the thumbnail
  /// instead. Set [fromLocalStoreOnly] to true if you want to retrieve the
  /// attachment from the local store only without making http request.
  ///
  /// For videos without a thumbnail, `getThumbnail: true` generates one via
  /// [Client.customVideoThumbnailGenerator], or throws if it can't.
  ///
  /// With `getThumbnail: true`, at most the claimed size of the thumbnail, or
  /// of the original when that is used instead, is downloaded; a bigger file
  /// throws a [FileTooBigMatrixException], which is remembered so the preview
  /// isn't downloaded again. Without a claimed size there is no limit.
  ///
  /// With `Client.contentScannerConfig`, network downloads use the scanner.
  /// Scanner errors throw [ContentScannerException]. For encrypted scanner
  /// downloads, [downloadCallback] is ignored.
  Future<MatrixFile> downloadAndDecrypt({
    bool getThumbnail = false,
    Future<Uint8List> Function(Uri)? downloadCallback,
    bool fromLocalStoreOnly = false,
    bool skipScanner = false,

    /// Callback which gets triggered on progress containing the amount of
    /// downloaded bytes.
    void Function(int)? onDownloadProgress,
  }) async {
    if (!event.status.isSent) {
      final localFile = await getCachedFile(getThumbnail: getThumbnail);
      if (localFile != null) return localFile;
    }
    final generateVideoThumbnail = getThumbnail && _usesVideoThumbnailGenerator;
    if (generateVideoThumbnail) {
      final cachedThumbnail = await _cachedGeneratedVideoThumbnail();
      if (cachedThumbnail != null) return cachedThumbnail;
      if (!_canGenerateVideoThumbnail) throw _videoThumbnailGenerationError;
    }
    final database = _client.database;
    final mxcUrl = getMxcUrl(getThumbnail: getThumbnail);
    if (mxcUrl == null) {
      throw "This event hasn't any attachment or thumbnail.";
    }
    final isPreview = getThumbnail;
    getThumbnail = mxcUrl != this.mxcUrl;
    final isEncrypted = getThumbnail ? isThumbnailEncrypted : this.isEncrypted;
    if (isEncrypted && !_client.encryptionEnabled) {
      throw ('Encryption is not enabled in your Client.');
    }

    // Is this file storeable?
    final size = (getThumbnail ? thumbnailInfo : info).size;
    var storeable = size != null && size <= database.maxFileSize;
    Uint8List? uint8list;
    if (storeable) {
      uint8list = await database.getFile(mxcUrl);
    }
    // Previews are picked by the size the sender claims (image fallback, video
    // limits, or the app), so never download more than that.
    final maxBytes = isPreview ? size : null;
    final fileMap = getThumbnail ? thumbnailFile : file;

    // Download the file
    final scanner = skipScanner ? null : _client.contentScannerConfig;
    final useScannerForEncrypted = scanner != null && isEncrypted;
    final canDownloadFileFromServer = uint8list == null && !fromLocalStoreOnly;
    if (canDownloadFileFromServer) {
      final oversized = maxBytes == null
          ? null
          : _oversizedPreviewMemory[event.eventId];
      if (oversized != null) throw oversized;
      if (useScannerForEncrypted) {
        if (fileMap == null) throw ('No encrypted file info found');

        uint8list = await _downloadEncryptedAttachmentViaScanner(
          scanner: scanner,
          fileMap: fileMap,
          maxBytes: maxBytes,
        );
      } else {
        final downloadUri = await mxcUrl.getDownloadUri(
          _client,
          skipScanner: skipScanner,
        );
        if (downloadCallback != null) {
          uint8list = await downloadCallback(downloadUri);
        } else {
          uint8list = await _downloadAttachmentBytes(
            downloadUri,
            scanner: scanner,
            onDownloadProgress: onDownloadProgress,
            maxBytes: maxBytes,
          );
        }
      }
      // Downloads stop just past [maxBytes]; [downloadCallback] can only be
      // checked here.
      if (maxBytes != null && uint8list.lengthInBytes > maxBytes) {
        final e = FileTooBigMatrixException(uint8list.lengthInBytes, maxBytes);
        _rememberPreview(_oversizedPreviewMemory, event.eventId, e);
        throw e;
      }
      storeable = storeable && uint8list.lengthInBytes <= database.maxFileSize;
      if (storeable) {
        await database.storeFile(
          mxcUrl,
          uint8list,
          DateTime.now().millisecondsSinceEpoch,
        );
      }
    } else if (uint8list == null) {
      throw ('Unable to download file from local store.');
    }

    // Scanner downloads still return encrypted media bytes.
    if (isEncrypted) {
      if (fileMap == null) throw ('No encrypted file info found');
      if (!fileMap.keyOps.contains('decrypt')) {
        throw ("Missing 'decrypt' in 'key_ops'.");
      }
      final sha256 = fileMap.sha256;
      if (sha256 == null) throw ('No sha256 hash found');
      final encryptedFile = EncryptedFile(
        data: uint8list,
        iv: fileMap.iv,
        k: fileMap.k,
        sha256: sha256,
      );
      uint8list = await _client.nativeImplementations.decryptFile(
        encryptedFile,
      );
      if (uint8list == null) {
        throw ('Unable to decrypt file');
      }
    }

    if (generateVideoThumbnail) {
      return await _generateVideoThumbnailFromBytes(uint8list) ??
          (throw _videoThumbnailGenerationError);
    }

    final useThumbnail = getThumbnail && hasThumbnail;

    return MatrixFile(
      bytes: uint8list,
      name: useThumbnail ? _thumbnailFileName(filename) : filename,
      mimeType: useThumbnail ? thumbnailMimetype : mimetype,
    );
  }

  Uri get _generatedVideoThumbnailCacheUri => Uri(
    scheme: 'cache',
    host: 'generated-video-thumbnail',
    // Legacy event IDs contain ':', which is illegal in Windows file names.
    path: event.eventId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_'),
  );

  MatrixImageFile _videoThumbnailImageFile(
    Uint8List bytes, {
    String? mimeType,
    int? width,
    int? height,
    String? blurhash,
  }) {
    // No extension for unknown mimetypes, like [_thumbnailFileName].
    final knownMime = mimeType ?? lookupMimeType('', headerBytes: bytes);
    final extension = knownMime == null ? null : extensionFromMime(knownMime);
    return MatrixImageFile(
      bytes: bytes,
      name: '$filename.thumbnail${extension == null ? '' : '.$extension'}',
      mimeType: knownMime ?? 'image/jpeg',
      width: width,
      height: height,
      blurhash: blurhash,
    );
  }

  static const _videoThumbnailGenerationError =
      'Unable to generate a thumbnail for this video.';

  Map<String, MatrixImageFile?> get _generatedVideoThumbnailMemory =>
      _generatedVideoThumbnails[_client] ??= {};

  Map<String, FileTooBigMatrixException> get _oversizedPreviewMemory =>
      _oversizedPreviews[_client] ??= {};

  /// Video without a thumbnail, and the client can generate one.
  bool get _usesVideoThumbnailGenerator =>
      !hasThumbnail &&
      event.messageType == MessageTypes.Video &&
      _client.customVideoThumbnailGenerator != null;

  /// Not failed before, and small enough to download and keep in the file
  /// store, so a restart never downloads it again.
  bool get _canGenerateVideoThumbnail {
    final size = info.size;
    return _usesVideoThumbnailGenerator &&
        size != null &&
        size <= _client.maxVideoSizeForThumbnailGeneration &&
        size <= _client.database.maxFileSize &&
        !_videoThumbnailGenerationFailed;
  }

  bool get _videoThumbnailGenerationFailed =>
      _generatedVideoThumbnailMemory.containsKey(event.eventId) &&
      _generatedVideoThumbnailMemory[event.eventId] == null;

  void _rememberGeneratedVideoThumbnail(MatrixImageFile? thumbnail) =>
      _rememberPreview(
        _generatedVideoThumbnailMemory,
        event.eventId,
        thumbnail,
      );

  Future<MatrixImageFile?> _cachedGeneratedVideoThumbnail() async {
    final inMemory = _generatedVideoThumbnailMemory[event.eventId];
    if (inMemory != null) return inMemory;
    if (isEncrypted) return null;
    final bytes = await _client.database.getFile(
      _generatedVideoThumbnailCacheUri,
    );
    if (bytes == null) return null;
    return _videoThumbnailImageFile(bytes);
  }

  Future<MatrixImageFile?> _generateVideoThumbnailFromBytes(
    Uint8List videoBytes,
  ) async {
    final generator = _client.customVideoThumbnailGenerator;
    if (generator == null) return null;
    MatrixVideoThumbnailResponse? result;
    try {
      result = await generator(
        MatrixVideoThumbnailArguments(
          bytes: videoBytes,
          fileName: filename,
          mimeType: mimetype,
        ),
      );
    } catch (e, s) {
      Logs().e(
        'Unable to generate video thumbnail from already-sent attachment',
        e,
        s,
      );
    }
    if (result == null || result.bytes.isEmpty) {
      _rememberGeneratedVideoThumbnail(null);
      return null;
    }
    final thumbnail = _videoThumbnailImageFile(
      result.bytes,
      mimeType: result.mimeType,
      width: result.width,
      height: result.height,
      blurhash: result.blurhash,
    );
    _rememberGeneratedVideoThumbnail(thumbnail);
    if (!isEncrypted &&
        result.bytes.lengthInBytes <= _client.database.maxFileSize) {
      try {
        await _client.database.storeFile(
          _generatedVideoThumbnailCacheUri,
          result.bytes,
          DateTime.now().millisecondsSinceEpoch,
        );
      } catch (e, s) {
        Logs().w('Unable to cache generated video thumbnail', e, s);
      }
    }
    return thumbnail;
  }

  Future<Uint8List> _downloadEncryptedAttachmentViaScanner({
    required MatrixContentScannerConfig scanner,
    required EncryptedAttachmentFile fileMap,
    int? maxBytes,
  }) async {
    final request = http.Request('POST', scanner.downloadEncryptedUri);
    request.headers['content-type'] = 'application/json';
    if (scanner.withAuthHeader) {
      request.headers['authorization'] = 'Bearer ${_client.accessToken}';
    }
    request.body = jsonEncode({'file': fileMap.toJson()});

    final response = await _client.httpClient.send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw parseContentScannerError(await http.Response.fromStream(response));
    }

    return response.stream.toBytesWithProgress(null, maxBytes: maxBytes);
  }

  Future<Uint8List> _downloadAttachmentBytes(
    Uri url, {
    required MatrixContentScannerConfig? scanner,
    void Function(int)? onDownloadProgress,
    int? maxBytes,
  }) async {
    final request = http.Request('GET', url);
    if (scanner == null || scanner.withAuthHeader) {
      request.headers['authorization'] = 'Bearer ${_client.accessToken}';
    }

    final response = await _client.httpClient.send(request);
    if (scanner != null &&
        (response.statusCode < 200 || response.statusCode >= 300)) {
      throw parseContentScannerError(await http.Response.fromStream(response));
    }
    if (scanner == null && response.statusCode >= 400) {
      _client.unexpectedResponse(response, await response.stream.toBytes());
    }

    return response.stream.toBytesWithProgress(
      onDownloadProgress,
      maxBytes: maxBytes,
    );
  }
}
