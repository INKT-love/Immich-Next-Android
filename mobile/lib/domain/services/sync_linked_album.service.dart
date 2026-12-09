import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync.service.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/domain/services/backup_album_name.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/local_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_album.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/store.provider.dart';
import 'package:immich_mobile/repositories/album_api_repository.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:logging/logging.dart';

final syncLinkedAlbumServiceProvider = Provider((ref) {
  final db = ref.watch(driftProvider);
  return SyncLinkedAlbumService(
    db.localAlbumRepository,
    db.remoteAlbumRepository,
    ref.watch(albumApiRepositoryProvider),
    ref.watch(storeServiceProvider),
  );
});

class SyncLinkedAlbumService {
  final LocalAlbumRepository _localAlbumRepository;
  final RemoteAlbumRepository _remoteAlbumRepository;
  final AlbumApiRepository _albumApiRepository;
  final StoreService _storeService;

  SyncLinkedAlbumService(
    this._localAlbumRepository,
    this._remoteAlbumRepository,
    this._albumApiRepository,
    this._storeService,
  );

  final _log = Logger("SyncLinkedAlbumService");

  Future<void> prepareBackupAlbums(String ownerId, {bool manual = false, Completer<void>? cancellation}) async {
    final backup = SettingsRepository.instance.appConfig.backup;
    if ((backup.enabled || manual) && backup.syncAlbums) {
      await manageLinkedAlbums(await _localAlbumRepository.getBackupAlbums(), ownerId, cancellation: cancellation);
    }
  }

  Future<void> syncLinkedAlbums(String userId, {Completer<void>? cancellation}) async {
    final selectedAlbums = await _localAlbumRepository.getBackupAlbums();
    final snapshots = await pairedPhotoChecksums();

    for (final localAlbum in selectedAlbums) {
      if (cancellation?.isCompleted ?? false) {
        return;
      }
      try {
        final linkedRemoteAlbumId = localAlbum.linkedRemoteAlbumId;
        if (linkedRemoteAlbumId == null) {
          _log.warning("No linked remote album ID found for local album: ${localAlbum.name}");
          continue;
        }

        final remoteAlbum = await _remoteAlbumRepository.get(linkedRemoteAlbumId);
        if (remoteAlbum == null) {
          _log.warning("Linked remote album not found for ID: $linkedRemoteAlbumId");
          continue;
        }

        // get assets that are uploaded but not in the remote album
        final excluded = {...?snapshots[linkedRemoteAlbumId]};
        if (CurrentPlatform.isAndroid && SettingsRepository.instance.appConfig.backup.downloadAlbums) {
          final photos = await _localAlbumRepository.getAssets(localAlbum.id);
          for (var offset = 0; offset < photos.length; offset += 250) {
            final hashes = {for (final photo in photos.skip(offset).take(250)) photo.id: ?photo.checksum};
            final imported = await albumGalleryChannel.invokeListMethod<String>('syncDownloadedIds', hashes) ?? [];
            excluded.addAll(imported.map((id) => hashes[id]).nonNulls);
          }
        }
        final assetIds = await _remoteAlbumRepository.getLinkedAssetIds(
          userId,
          localAlbum.id,
          linkedRemoteAlbumId,
          excludeChecksums: excluded,
        );
        _log.fine("Syncing ${assetIds.length} assets to remote album: ${remoteAlbum.name}");
        for (var start = 0; start < assetIds.length && !(cancellation?.isCompleted ?? false); start += 250) {
          final album = await _albumApiRepository.addAssets(
            remoteAlbum.id,
            assetIds.skip(start).take(250),
            abortTrigger: cancellation?.future,
          );
          await _remoteAlbumRepository.addAssets(remoteAlbum.id, album.added);
          if (album.failed.isNotEmpty) {
            _log.warning('Could not add ${album.failed.length} photos to the album: ${localAlbum.name}');
          }
        }
      } catch (error, stackTrace) {
        if (!(cancellation?.isCompleted ?? false)) {
          _log.warning('Could not organize the backup album: ${localAlbum.name}', error, stackTrace);
        }
      }
    }
  }

  Future<void> manageLinkedAlbums(List<LocalAlbum> localAlbums, String ownerId, {Completer<void>? cancellation}) async {
    for (final album in localAlbums) {
      if (cancellation?.isCompleted ?? false) {
        return;
      }
      try {
        final name = backupAlbumName(album.name);
        final remoteId = album.linkedRemoteAlbumId;
        final linked = remoteId == null ? null : await _remoteAlbumRepository.get(remoteId);
        if (linked != null) {
          if (name != album.name && linked.ownerId == ownerId && linked.name == album.name) {
            final existing = await _findOwnedAlbum(name, ownerId);
            if (existing != null) {
              await _localAlbumRepository.linkRemoteAlbum(album.id, existing.id);
            } else if (!linked.isShared) {
              final updated = await _albumApiRepository.updateAlbum(
                linked.id,
                _storeService.get(StoreKey.currentUser),
                name: name,
              );
              await _remoteAlbumRepository.updateAlbum(updated);
            }
          }
          continue;
        }
        if (remoteId != null) {
          await _localAlbumRepository.unlinkRemoteAlbum(album.id);
        }
        final existing = await _findOwnedAlbum(name, ownerId);
        if (existing != null) {
          await _localAlbumRepository.linkRemoteAlbum(album.id, existing.id);
        } else {
          await _createAndLinkNewRemoteAlbum(album, name);
        }
      } catch (error, stackTrace) {
        _log.warning('Could not link the backup album: ${album.name}', error, stackTrace);
      }
    }
  }

  Future<RemoteAlbum?> _findOwnedAlbum(String name, String ownerId) async {
    return await _remoteAlbumRepository.getByName(name, ownerId) ??
        (await _remoteAlbumRepository.getAll())
            .where((album) => album.ownerId == ownerId && album.name.trim().toLowerCase() == name.trim().toLowerCase())
            .firstOrNull;
  }

  /// Creates a new remote album and links it to the local album
  Future<void> _createAndLinkNewRemoteAlbum(LocalAlbum localAlbum, String name) async {
    dPrint(() => "Creating new remote album for local album: ${localAlbum.name}");
    final newRemoteAlbum = await _albumApiRepository.createDriftAlbum(
      name,
      _storeService.get(StoreKey.currentUser),
      assetIds: [],
    );
    await _remoteAlbumRepository.create(newRemoteAlbum, []);
    return _localAlbumRepository.linkRemoteAlbum(localAlbum.id, newRemoteAlbum.id);
  }
}
