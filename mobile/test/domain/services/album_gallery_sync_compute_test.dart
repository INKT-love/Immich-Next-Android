import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync_compute.dart';
import 'package:immich_mobile/wm_executor.dart';

void main() {
  setUpAll(() => workerManagerPatch.init(isolatesCount: 1, dynamicSpawning: false));
  tearDownAll(() => workerManagerPatch.dispose());

  test('groups only present phone photos on a worker isolate', () async {
    final result = await prepareAlbumGallerySync(
      photos: [
        (id: 'camera-1', hash: 'same-hash', path: 'DCIM/Camera/', state: 'present', downloadDate: null),
        (id: 'camera-2', hash: '', path: 'DCIM/Camera/', state: 'present', downloadDate: null),
        (id: 'deleted-1', hash: 'deleted-hash', path: 'DCIM/Camera/', state: 'trash', downloadDate: null),
      ],
      albums: const [],
      previous: const {},
      unfiledAlbumId: 'unfiled',
      unfiledPath: 'DCIM/Immich/',
      galleryRoot: 'DCIM/',
    );

    expect(result.folders, {
      'DCIM/Camera/': {
        'same-hash': (id: 'camera-1', hash: 'same-hash', path: 'DCIM/Camera/', state: 'present', downloadDate: null),
        'id:camera-2': (id: 'camera-2', hash: '', path: 'DCIM/Camera/', state: 'present', downloadDate: null),
      },
    });
  });

  test('matches a renamed folder by media identity and reserves the Immich path', () async {
    final result = await prepareAlbumGallerySync(
      photos: [
        (id: 'photo-1', hash: 'hash-1', path: 'DCIM/Trip/', state: 'present', downloadDate: null),
        (id: 'photo-2', hash: 'hash-2', path: 'Pictures/Trip/', state: 'present', downloadDate: null),
      ],
      albums: const [(id: 'album-1', name: 'Trip'), (id: 'unfiled', name: 'Immich')],
      previous: {
        'album-1': (path: 'DCIM/Old trip/', photos: {'hash-1': 'photo-1'}),
      },
      unfiledAlbumId: 'unfiled',
      unfiledPath: 'DCIM/Immich/',
      galleryRoot: 'DCIM/',
    );

    expect(result.albumPaths, {'album-1': 'DCIM/Trip/', 'unfiled': 'DCIM/Immich/'});
  });
}
