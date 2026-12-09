import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync.service.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/domain/services/gallery_sync_state.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/infrastructure/readonly_mode.provider.dart';
import 'package:immich_mobile/widgets/common/phone_trash_review_prompt.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
import '../repository.mocks.dart';
import 'repository_context.dart';

const _endpoint = 'http://127.0.0.1/api';
const _owner = 'gallery-test-user';
const _hash = 'AAAAAAAAAAAAAAAAAAAAAAAAAAA=';
const _cloud = 'test-cloud-photo';
const _phone = '42';

class _TestSyncState extends GallerySyncState {
  _TestSyncState(super.endpoint, super.userId);

  bool trashEnabled = true;

  @override
  Future<Map<String, Set<String>>> deletedPhotos() async => {};

  @override
  Future<bool> serverTrashEnabled() async => trashEnabled;
}

class _WritableMode extends ReadOnlyModeNotifier {
  @override
  bool build() => false;
}

Map<String, String> _photo(String state, {String id = _phone}) => {
  'id': id,
  'hash': _hash,
  'path': 'Pictures/Immich/',
  'state': state,
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late MediumRepositoryContext db;
  late Directory directory;
  late File snapshot;
  late File trash;
  late List<Map<String, String>> phone;
  late MockAssetApiRepository api;
  late MockRemoteAlbumRepository albums;
  late bool cloudPrepared;
  late int? loseWifiAfter;
  var downloadRequests = 0;
  late List<String> savedTypes;
  Future<void> Function(String, Completer<void>)? fetch;
  final album = RemoteAlbum(
    id: 'album-for-test',
    name: 'Camera',
    ownerId: _owner,
    ownerName: 'Gallery test',
    description: '',
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
    order: AlbumAssetOrder.asc,
    isActivityEnabled: false,
    isShared: false,
    assetCount: 0,
  );
  late MockRemoteAssetRepository assets;
  late AlbumGallerySyncService gallery;
  late _TestSyncState syncState;
  late Set<String> appDownloads;
  late List<Map<Object?, Object?>> restoredDates;

  setUpAll(() async {
    final store = MockStoreRepository();
    final user = UserDto(
      id: _owner,
      email: 'gallery-test@example.test',
      name: 'Gallery test',
      memoryEnabled: false,
      inTimeline: true,
      isPartnerSharedBy: false,
      profileChangedAt: DateTime(2026),
      hasProfileImage: false,
    );
    when(store.getAll).thenAnswer(
      (_) async => [
        StoreDto(StoreKey.currentUser, user),
        const StoreDto(StoreKey.serverEndpoint, _endpoint),
      ],
    );
    await StoreService.init(storeRepository: store, listenUpdates: false);
  });

  tearDownAll(() => StoreService.I.dispose());

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    db = MediumRepositoryContext();
    final settings = await SettingsRepository.ensureInitialized(db.db);
    await settings.write(.backupEnabled, true);
    await settings.write(.backupDownloadAlbums, true);
    await settings.write(.backupSyncAlbums, true);
    await settings.write(.backupMirrorAlbums, true);

    directory = await Directory.systemTemp.createTemp('immich-phone-trash-');
    final key = sha256.convert(utf8.encode(jsonEncode([_endpoint, _owner])));
    snapshot = File('${directory.path}/album-gallery-$key.json');
    trash = File('${snapshot.path}.trash');
    await snapshot.writeAsString(
      jsonEncode({
        'immich-unfiled': {
          'path': 'Pictures/Immich/',
          'name': 'Immich',
          'photos': {_hash: _phone},
        },
      }),
    );
    await trash.writeAsString('{"remote":{},"ignored":{}}');
    phone = [_photo('trash')];
    downloadRequests = 0;
    savedTypes = [];
    appDownloads = {};
    restoredDates = [];
    fetch = null;
    cloudPrepared = false;
    loseWifiAfter = null;
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    messenger.setMockMethodCallHandler(albumGalleryChannel, (call) async {
      return switch (call.method) {
        'syncAcquire' => 'test-lease',
        'syncRelease' => null,
        'syncRenew' => true,
        'syncScan' => phone,
        'syncRestoreDates' => (() {
          restoredDates.addAll(
            (call.arguments as List).cast<Map<Object?, Object?>>(),
          );
          return 0;
        })(),
        'syncDownloadedIds' =>
          (call.arguments as Map).keys.where(appDownloads.contains).toList(),
        'syncPruneCopies' => [
          for (final change in (call.arguments as List).cast<Map>())
            if (!phone.any((photo) {
              if (photo['id'] != change['id']) {
                return false;
              }
              photo['state'] = 'cleanup';
              return true;
            }))
              change['id'],
        ],
        'syncMove' => [
          for (final change in (call.arguments as List).cast<Map>())
            if (!phone.any((photo) {
              if (photo['id'] != change['id']) {
                return false;
              }
              photo['path'] = change['target'] as String;
              return true;
            }))
              change['id'],
        ],
        'syncSave' => await (() async {
          final args = call.arguments as Map;
          savedTypes.add(args['type'] as String);
          final checksum = args['checksum'] as String;
          final matches = phone
              .cast<Map>()
              .where((photo) => photo['hash'] == checksum)
              .toList();
          if (matches.isNotEmpty) {
            final existing = matches.first;
            return {
              'id': existing['id'] as String,
              'path': existing['path'] as String,
            };
          }
          final id = 'phone-${phone.length + 1}';
          appDownloads.add(id);
          phone.add({
            'id': id,
            'hash': checksum,
            'path': args['destination'] as String,
            'state': 'present',
          });
          return {'id': id, 'path': args['destination'] as String};
        })(),
        _ => throw StateError('Unexpected gallery method: ${call.method}'),
      };
    });

    final photo = RemoteAsset(
      id: _cloud,
      name: 'test-photo.jpg',
      ownerId: _owner,
      checksum: _hash,
      type: AssetType.image,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      isEdited: false,
    );
    albums = MockRemoteAlbumRepository();
    when(albums.getAll).thenAnswer((_) async => []);
    api = MockAssetApiRepository();
    when(() => api.delete(any(), any())).thenAnswer((_) async {});
    assets = MockRemoteAssetRepository();
    when(() => assets.trash(any())).thenAnswer((_) async {});
    when(() => assets.getOwnedTimelineAssets(_owner))
        .thenAnswer((_) async => [photo]);
    when(() => assets.getOwnedAssetsByChecksums(_owner, any()))
        .thenAnswer((_) async => [photo]);
    syncState = _TestSyncState(Uri.parse(_endpoint), _owner);
    gallery = AlbumGallerySyncService(
      albums,
      MockAlbumApiRepository(),
      assets,
      api,
      () async => loseWifiAfter == null || downloadRequests < loseWifiAfter!,
      syncState: (_, _) => syncState,
      prepareCloudAlbums: (_, _) async => cloudPrepared = true,
      downloadOriginal:
          ({
            required endpoint,
            required id,
            required checksum,
            required target,
            required stop,
          }) async {
            downloadRequests++;
            await fetch?.call(id, stop);
          },
    );
  });

  tearDown(() async {
    gallery.dispose();
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(albumGalleryChannel, null);
    debugDefaultTargetPlatformOverride = null;
    await SettingsRepository.reset();
    await db.dispose();
    for (final file in [snapshot, trash]) {
      if (file.existsSync()) {
        await file.delete();
      }
    }
    await directory.delete();
  });

  List<RemoteAsset> library(int count) => List.generate(
    count,
    (index) => RemoteAsset(
      id: 'asset-test-$index',
      name: 'photo-$index.jpg',
      ownerId: _owner,
      checksum: base64Encode([index, ...List.filled(19, 0)]),
      type: AssetType.image,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      isEdited: false,
    ),
  );

  void useLibrary(int count) {
    phone = [];
    when(albums.getAll).thenAnswer((_) async {
      expect(cloudPrepared, isTrue);
      return [album];
    });
    final photos = library(count);
    when(() => albums.getAssets(album.id)).thenAnswer((_) async => photos);
    when(() => assets.getOwnedTimelineAssets(_owner))
        .thenAnswer((_) async => photos);
  }

  test('foreground completes more than 100 photos, with the correct destination for each', () async {
    useLibrary(103);
    final result = await gallery.run();
    expect(result.status, AlbumGallerySyncStatus.complete);
    expect(result.downloaded, 103);
    expect(phone.map((photo) => photo['path']).toSet(), {'DCIM/Camera/'});
    expect(downloadRequests, 103);
    expect((await gallery.run()).downloaded, 0);
  });

  test('redownloads album photos missing from the phone despite an older snapshot link', () async {
    useLibrary(3);
    final photos = library(3);
    await snapshot.writeAsString(
      jsonEncode({
        album.id: {
          'path': 'DCIM/Camera/',
          'name': album.name,
          'photos': {
            for (final photo in photos)
              photo.checksum!: 'previously-saved-${photo.id}',
          },
        },
      }),
    );

    final result = await gallery.run();

    expect(result.status, AlbumGallerySyncStatus.complete);
    expect(result.downloaded, photos.length);
    expect(downloadRequests, photos.length);
    expect(phone.map((photo) => photo['hash']).toSet(), {
      for (final photo in photos) photo.checksum,
    });
    expect((await gallery.run()).downloaded, 0);
    expect(phone, hasLength(photos.length));
  });

  test(
    'restores the capture date in place for an older album download',
    () async {
      useLibrary(3);
      final photos = library(3);
      final captureDate = photos.first.createdAt.millisecondsSinceEpoch;
      for (var index = 0; index < photos.length; index++) {
        phone.add({
          'id': 'phone-$index',
          'hash': photos[index].checksum!,
          'path': 'DCIM/Camera/',
          'state': 'present',
          if (index == 0) 'downloadDate': '${captureDate ~/ 1000 + 86400}',
          if (index == 1) 'downloadDate': '${captureDate ~/ 1000}',
        });
      }

      final result = await gallery.run();
      expect(result.status, AlbumGallerySyncStatus.complete);
      expect(downloadRequests, 0);
      expect(restoredDates, [
        {'id': 'phone-0', 'hash': photos.first.checksum, 'date': captureDate},
      ]);
    },
  );

  test('background continues past the old 100-photo limit', () async {
    useLibrary(103);
    final stop = Completer<void>();
    final result = await gallery.run(cancellation: stop.future);
    expect(result.status, AlbumGallerySyncStatus.complete);
    expect((result.localCount, result.total), (103, 103));
    expect(downloadRequests, 103);
  });

  test('downloads the original videos alongside images and reuses them on the next run', () async {
    useLibrary(3);
    final media = library(3);
    media[1] = media[1].copyWith(type: AssetType.video, name: 'clip.mp4');
    when(() => albums.getAssets(album.id)).thenAnswer((_) async => media);
    when(() => assets.getOwnedTimelineAssets(_owner))
        .thenAnswer((_) async => media);

    final result = await gallery.run();

    expect(result.status, AlbumGallerySyncStatus.complete);
    expect((result.localCount, result.total), (3, 3));
    expect(savedTypes.where((type) => type == 'VIDEO'), hasLength(1));
    expect(savedTypes.where((type) => type == 'IMAGE'), hasLength(2));
    expect((await gallery.run()).downloaded, 0);
    expect(phone, hasLength(3));
  });

  test('unfiled original videos are included in the fallback album', () async {
    useLibrary(1);
    final video = library(1).single
        .copyWith(type: AssetType.video, name: 'clip.mp4');
    when(albums.getAll).thenAnswer((_) async => []);
    when(() => assets.getOwnedTimelineAssets(_owner))
        .thenAnswer((_) async => [video]);

    final result = await gallery.run();

    expect(result.status, AlbumGallerySyncStatus.complete);
    expect((result.localCount, result.total), (1, 1));
    expect(savedTypes, ['VIDEO']);
    expect(phone.single['path'], 'DCIM/Immich/');
  });

  test('Wi-Fi loss pauses with saved progress and the next run resumes without duplicates', () async {
    useLibrary(5);
    await SettingsRepository.instance.write(.backupDownloadConcurrency, 4);
    loseWifiAfter = 2;
    final first = await gallery.run();
    expect(first.status, AlbumGallerySyncStatus.waitingForWifi);
    expect(first.downloaded, inInclusiveRange(1, 4));
    expect(first.failed, 0);
    loseWifiAfter = null;
    expect((await gallery.run()).downloaded, 5 - first.downloaded);
    expect(phone.map((photo) => photo['hash']).toSet(), hasLength(5));
  });

  test('uses the selected four-way limit and queues each photo only once across albums', () async {
    useLibrary(7);
    await SettingsRepository.instance.write(.backupDownloadConcurrency, 4);
    final duplicateAlbum = album.copyWith(
      id: 'second-album',
      name: 'Duplicates',
    );
    when(albums.getAll).thenAnswer((_) async => [album, duplicateAlbum]);
    when(() => albums.getAssets(duplicateAlbum.id))
        .thenAnswer((_) async => library(2));

    final firstFourStarted = Completer<void>();
    final release = Completer<void>();
    final requested = <String>[];
    fetch = (id, _) async {
      requested.add(id);
      if (requested.length == 4) {
        firstFourStarted.complete();
      }
      await release.future;
    };

    final finished = gallery.run();
    try {
      await firstFourStarted.future.timeout(const Duration(seconds: 5));
      expect(requested, hasLength(4));
      expect(phone, isEmpty);
    } finally {
      release.complete();
    }
    final result = await finished;
    expect(result.status, AlbumGallerySyncStatus.complete);
    expect(result.downloaded, 7);
    expect(requested, hasLength(7));
    expect(requested.toSet(), hasLength(7));
    expect(phone.map((photo) => photo['path']).toSet(), {'DCIM/Camera/'});
  });

  test('a temporary failed request leaves the other workers free to finish and retries only the missing photo', () async {
    useLibrary(8);
    fetch = (id, _) async {
      if (id == 'asset-test-2') {
        throw const OriginalDownloadHttpException(503);
      }
    };

    final first = await gallery.run();
    expect(first.status, AlbumGallerySyncStatus.pending);
    expect(first.downloaded, 7);
    expect(first.failed, 1);

    fetch = null;
    final retry = await gallery.run();
    expect(retry.status, AlbumGallerySyncStatus.complete);
    expect(retry.downloaded, 1);
    expect(downloadRequests, 9);
    expect(phone.map((photo) => photo['hash']).toSet(), hasLength(8));
  });

  test('progress starts with matching phone photos and counts duplicate cloud memberships once', () async {
    useLibrary(5);
    final photos = library(5);
    final duplicateAlbum = album.copyWith(
      id: 'second-album',
      name: 'Duplicates',
    );
    when(albums.getAll).thenAnswer((_) async => [album, duplicateAlbum]);
    when(() => albums.getAssets(duplicateAlbum.id))
        .thenAnswer((_) async => photos.take(2).toList());
    phone = [
      {
        'id': 'local-1',
        'hash': photos[0].checksum!,
        'path': 'DCIM/Camera/',
        'state': 'present',
      },
      {
        'id': 'local-2',
        'hash': photos[1].checksum!,
        'path': 'Pictures/Saved/',
        'state': 'present',
      },
      {
        'id': 'local-duplicate',
        'hash': photos[1].checksum!,
        'path': 'Pictures/Duplicates/',
        'state': 'present',
      },
      {
        'id': 'local-trash',
        'hash': photos[2].checksum!,
        'path': 'Pictures/Camera/',
        'state': 'trash',
      },
    ];
    final events = <AlbumGallerySyncResult>[];
    final listener = gallery.updates.listen(events.add);
    addTearDown(listener.cancel);

    final result = await gallery.run();
    expect(
      events
          .where((event) => event.total != null)
          .map((event) => (event.localCount, event.total)),
      [(2, 4), (3, 4), (4, 4), (4, 4)],
    );
    expect((result.downloaded, result.localCount, result.total), (2, 4, 4));
  });

  test('moves an earlier auto-download out of Immich fallback without making a duplicate', () async {
    useLibrary(1);
    final photo = library(1).single;
    appDownloads = {'prior-download'};
    phone = [
      {
        'id': 'prior-download',
        'hash': photo.checksum!,
        'path': 'Pictures/Immich/',
        'state': 'present',
      },
    ];
    final result = await gallery.run();
    expect(result.status, AlbumGallerySyncStatus.complete);
    expect(result.changed, 1);
    expect(downloadRequests, 0);
    expect(phone.single['path'], 'DCIM/Camera/');
  });

  test('refiles an earlier app download in another DCIM folder to its sole cloud album', () async {
    useLibrary(1);
    final photo = library(1).single;
    appDownloads = {'prior-download'};
    phone = [
      {
        'id': 'prior-download',
        'hash': photo.checksum!,
        'path': 'DCIM/Old import/',
        'state': 'present',
      },
    ];

    final result = await gallery.run();

    expect(result.status, AlbumGallerySyncStatus.complete);
    expect((result.changed, result.downloaded, downloadRequests), (1, 0, 0));
    expect(phone.single['id'], 'prior-download');
    expect(phone.single['path'], 'DCIM/Camera/');
    expect((await gallery.run()).changed, 0);
  });

  test('reuses an identical photo saved by another sync before the final MediaStore write', () async {
    useLibrary(1);
    final photo = library(1).single;
    fetch = (_, _) async {
      // Simulate a concurrent download publishing the same checksum after this sync's scan.
      phone.add({
        'id': 'concurrent-save',
        'hash': photo.checksum!,
        'path': 'DCIM/Camera/',
        'state': 'present',
      });
      appDownloads.add('concurrent-save');
    };

    final result = await gallery.run();
    expect(result.status, AlbumGallerySyncStatus.complete);
    expect(result.downloaded, 1);
    expect(result.failed, 0);
    expect(downloadRequests, 1);
    expect(phone.where((item) => item['hash'] == photo.checksum), hasLength(1));
    expect(phone.single['id'], 'concurrent-save');
  });

  test('uses the existing DCIM album even when the same album under Pictures has more photos', () async {
    useLibrary(4);
    final photos = library(4);
    phone = [
      {
        'id': 'one',
        'hash': photos[0].checksum!,
        'path': 'DCIM/Old Albums/Camera/',
        'state': 'present',
      },
      {
        'id': 'two',
        'hash': photos[1].checksum!,
        'path': 'Pictures/Camera/',
        'state': 'present',
      },
      {
        'id': 'three',
        'hash': photos[2].checksum!,
        'path': 'Pictures/Camera/',
        'state': 'present',
      },
    ];

    final result = await gallery.run();
    expect(
      (result.changed, result.downloaded, result.localCount, result.total),
      (0, 1, 4, 4),
    );
    expect(phone.last['path'], 'DCIM/Old Albums/Camera/');
    expect(phone[1]['path'], 'Pictures/Camera/');
  });

  test('moves prior downloads from a linked Pictures album and preserves other files', () async {
    useLibrary(4);
    final photos = library(4);
    appDownloads = {'old-download', 'duplicate-download'};
    phone = [
      {
        'id': 'old-download',
        'hash': photos[0].checksum!,
        'path': 'Pictures/Camera/',
        'state': 'present',
      },
      {
        'id': 'other-file',
        'hash': photos[1].checksum!,
        'path': 'Pictures/Camera/',
        'state': 'present',
      },
      {
        'id': 'duplicate-download',
        'hash': photos[2].checksum!,
        'path': 'Pictures/Camera/',
        'state': 'present',
      },
      {
        'id': 'camera-original',
        'hash': photos[2].checksum!,
        'path': 'DCIM/Camera/',
        'state': 'present',
      },
    ];
    await snapshot.writeAsString(
      jsonEncode({
        album.id: {
          'path': 'Pictures/Camera/',
          'name': 'Camera',
          'photos': {photos[0].checksum!: 'old-download'},
        },
      }),
    );

    final result = await gallery.run();
    expect(
      (result.changed, result.downloaded, result.localCount, result.total),
      (2, 1, 4, 4),
    );
    expect(phone.map((photo) => photo['path']), [
      'DCIM/Camera/',
      'Pictures/Camera/',
      'Pictures/Camera/',
      'DCIM/Camera/',
      'DCIM/Camera/',
    ]);
    expect(
      phone.singleWhere(
        (photo) => photo['id'] == 'duplicate-download',
      )['state'],
      'cleanup',
    );
    expect(
      phone.singleWhere((photo) => photo['id'] == 'other-file')['state'],
      'present',
    );
    expect((await gallery.run()).downloaded, 0);
    expect(downloadRequests, 1);
  });

  test('unfiled cloud photos download to DCIM/Immich, and only earlier app downloads are refiled', () async {
    useLibrary(3);
    final photos = library(3);
    when(albums.getAll).thenAnswer((_) async => []);
    appDownloads = {'old-unfiled'};
    phone = [
      {
        'id': 'old-unfiled',
        'hash': photos[0].checksum!,
        'path': 'Pictures/Immich/',
        'state': 'present',
      },
      {
        'id': 'other-file',
        'hash': photos[1].checksum!,
        'path': 'Pictures/Immich/',
        'state': 'present',
      },
    ];
    final result = await gallery.run();
    expect(
      (result.changed, result.downloaded, result.localCount, result.total),
      (1, 1, 3, 3),
    );
    expect(phone.map((photo) => photo['path']), [
      'DCIM/Immich/',
      'Pictures/Immich/',
      'DCIM/Immich/',
    ]);
  });

  test(
    'scheduled sync finds a phone deletion without touching Immich trash',
    () async {
      final result = await gallery.run();
      expect(result.status, AlbumGallerySyncStatus.complete);
      expect(result.downloaded, 0);
      final review = await gallery.findPhoneTrashForReview();
      expect(review?.photos.single.cloudId, _cloud);
      verifyNever(() => api.delete(any(), any()));
      verifyNever(() => assets.trash(any()));
    },
  );

  test(
    'keeps cloud copy and suppresses repeat prompts after regular sync',
    () async {
      final review = (await gallery.findPhoneTrashForReview())!;
      expect(await gallery.resolvePhoneTrash(review, .keepCloud), 1);
      expect((await gallery.run()).status, AlbumGallerySyncStatus.complete);
      expect(await gallery.findPhoneTrashForReview(), isNull);
      verifyNever(() => api.delete(any(), any()));
    },
  );

  test('confirmation sends only the displayed photo to cloud trash', () async {
    final review = (await gallery.findPhoneTrashForReview())!;
    expect(await gallery.resolvePhoneTrash(review, .moveToTrash), 1);
    verify(() => api.delete([_cloud], false)).called(1);
    verify(() => assets.trash([_cloud])).called(1);
    expect(await gallery.findPhoneTrashForReview(), isNull);
  });

  test(
    'rechecks phone trash after review and skips a photo restored on the phone',
    () async {
      final review = (await gallery.findPhoneTrashForReview())!;
      phone = [_photo('present')];
      expect(await gallery.resolvePhoneTrash(review, .moveToTrash), 0);
      verifyNever(() => api.delete(any(), any()));
    },
  );

  test('never touches the cloud copy for phone-only cleanup, unlinked trash or a remaining copy', () async {
    for (final rows in [
      [_photo('cleanup')],
      [_photo('trash', id: 'unknown-photo')],
      [_photo('trash'), _photo('present', id: 'another-copy')],
    ]) {
      phone = rows;
      expect(await gallery.findPhoneTrashForReview(), isNull);
    }
    verifyNever(() => api.delete(any(), any()));
  });

  test(
    'server without a recycle bin cannot process confirmed deletions',
    () async {
      final review = (await gallery.findPhoneTrashForReview())!;
      syncState.trashEnabled = false;
      await expectLater(
        gallery.resolvePhoneTrash(review, .moveToTrash),
        throwsA(isA<PhoneTrashUnavailable>()),
      );
      verifyNever(() => api.delete(any(), any()));
    },
  );

  testWidgets('launch and reopen ask for consent before resolving a deletion', (
    tester,
  ) async {
    final review = (await tester.runAsync(gallery.findPhoneTrashForReview))!;
    final promptService = _MockGallery();
    when(promptService.findPhoneTrashForReview).thenAnswer((_) async => review);
    when(() => promptService.resolvePhoneTrash(review, .moveToTrash))
        .thenAnswer((_) async => 0);
    debugDefaultTargetPlatformOverride = null;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          albumGallerySyncProvider.overrideWithValue(promptService),
          readonlyModeProvider.overrideWith(_WritableMode.new),
        ],
        child: const MaterialApp(
          home: Scaffold(body: PhoneTrashReviewPrompt(child: SizedBox())),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('test-photo.jpg'), findsOneWidget);
    await tester.tap(find.text('Decide later'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    verifyNever(() => promptService.resolvePhoneTrash(review, .moveToTrash));

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to Immich trash'));
    await tester.pumpAndSettle();
    verify(() => promptService.resolvePhoneTrash(review, .moveToTrash))
        .called(1);
  });
}

class _MockGallery extends Mock implements AlbumGallerySyncService {}
