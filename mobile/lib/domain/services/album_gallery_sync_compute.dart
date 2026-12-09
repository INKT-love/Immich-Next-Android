import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/wm_executor.dart';

typedef AlbumGallerySyncPhoto = ({String id, String hash, String path, String state, int? downloadDate});

typedef AlbumGallerySyncAlbum = ({String id, String name});

typedef AlbumGallerySyncPrevious = ({String path, Map<String, String> photos});

typedef AlbumGallerySyncPreparation = ({
  Map<String, Map<String, AlbumGallerySyncPhoto>> folders,
  Map<String, String> albumPaths,
});

Future<AlbumGallerySyncPreparation> prepareAlbumGallerySync({
  required List<AlbumGallerySyncPhoto> photos,
  required List<AlbumGallerySyncAlbum> albums,
  required Map<String, AlbumGallerySyncPrevious> previous,
  required String unfiledAlbumId,
  required String unfiledPath,
  required String galleryRoot,
}) => workerManagerPatch.executeGentle(
  (_) async => _prepareAlbumGallerySync(photos, albums, previous, unfiledAlbumId, unfiledPath, galleryRoot),
);

Future<Map<String, Map<String, AlbumGallerySyncPhoto>>> indexAlbumGalleryPhotos(List<AlbumGallerySyncPhoto> photos) =>
    workerManagerPatch.executeGentle((_) async => _indexAlbumGalleryPhotos(photos));

AlbumGallerySyncPreparation _prepareAlbumGallerySync(
  List<AlbumGallerySyncPhoto> photos,
  List<AlbumGallerySyncAlbum> albums,
  Map<String, AlbumGallerySyncPrevious> previous,
  String unfiledAlbumId,
  String unfiledPath,
  String galleryRoot,
) {
  final folders = _indexAlbumGalleryPhotos(photos);
  final previouslyPaired = previous.values.map((link) => link.path).toSet();
  final albumPaths = <String, String>{};
  for (final album in albums) {
    if (album.id == unfiledAlbumId) {
      albumPaths[album.id] = unfiledPath;
      continue;
    }

    final old = previous[album.id];
    var path = selectGalleryFolderPath(album.name, folders, galleryRoot: galleryRoot, includeLegacy: true);
    if (old != null) {
      path = old.path;
      if (!folders.containsKey(path) && old.photos.isNotEmpty) {
        final renamed = folders.entries.where((folder) => !previouslyPaired.contains(folder.key)).where((folder) {
          return old.photos.entries.every((entry) => folder.value[entry.key]?.id == entry.value);
        }).toList();
        if (renamed.length == 1) {
          path = renamed.single.key;
        }
      }
    }

    albumPaths[album.id] = path;
  }

  return (folders: folders, albumPaths: albumPaths);
}

Map<String, Map<String, AlbumGallerySyncPhoto>> _indexAlbumGalleryPhotos(List<AlbumGallerySyncPhoto> photos) {
  final folders = <String, Map<String, AlbumGallerySyncPhoto>>{};
  for (final photo in photos) {
    if (photo.state != 'present') {
      continue;
    }

    final key = photo.hash.isEmpty ? 'id:${photo.id}' : photo.hash;
    (folders[photo.path] ??= {})[key] = photo;
  }
  return folders;
}

String selectGalleryFolderPath(
  String name,
  Map<String, Map<String, AlbumGallerySyncPhoto>> local, {
  required String galleryRoot,
  String? preferredParent,
  bool includeLegacy = false,
}) {
  final matching =
      local.keys
          .where((path) => (includeLegacy || path.startsWith(galleryRoot)) && _key(_nameOf(path)) == _key(name))
          .toList()
        ..sort((a, b) {
          if (a.startsWith(galleryRoot) != b.startsWith(galleryRoot)) {
            return a.startsWith(galleryRoot) ? -1 : 1;
          }
          final count = local[b]!.length.compareTo(local[a]!.length);
          return count == 0 ? a.compareTo(b) : count;
        });
  if (matching.isNotEmpty) {
    return matching.first;
  }

  var leaf = safeAlbumFileName(name).replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (leaf.isEmpty) {
    leaf = 'Immich';
  }
  return '${preferredParent ?? galleryRoot}${String.fromCharCodes(leaf.runes.take(64))}/';
}

String _nameOf(String path) => path.substring(0, path.length - 1).split('/').last;

String _key(String name) => name.trim().toLowerCase();
