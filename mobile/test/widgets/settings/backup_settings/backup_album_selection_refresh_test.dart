import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/local_album.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/pages/backup/backup_album_selection.page.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/utils/upload_speed_calculator.dart';
import 'package:mocktail/mocktail.dart';

import '../../../infrastructure/repository.mock.dart';
import '../../../service.mocks.dart';
import '../../../unit/presentation/presentation_context.dart';

class _TestAlbums extends BackupAlbumNotifier {
  _TestAlbums(List<LocalAlbum> initial) : super(LocalAlbumService(MockLocalAlbumRepository())) {
    state = initial;
  }

  @override
  Future<void> getAll() async {}

  void setAlbums(List<LocalAlbum> albums) => state = albums;
}

class _TestBackup extends BackupNotifier {
  _TestBackup() : super(MockForegroundUploadService(), MockBackgroundUploadService(), UploadSpeedManager());

  int stopped = 0;
  int started = 0;

  @override
  Future<void> getBackupStatus(String userId) async {}

  @override
  void stopForegroundBackup({required String reason}) => stopped++;

  @override
  Future<void> startForegroundBackup(String userId) async => started++;
}

void main() {
  late PresentationContext presentation;
  late _TestAlbums albums;
  late _TestBackup backup;
  late MockBackgroundSyncManager sync;
  late MockNativeSyncApi native;
  final first = LocalAlbum(id: 'first', name: 'First album', assetCount: 3, updatedAt: DateTime(2026));
  final second = LocalAlbum(id: 'second', name: 'Second album', assetCount: 3, updatedAt: DateTime(2026));

  setUp(() async {
    presentation = await PresentationContext.create();
    await StoreService.I.put(StoreKey.currentUser, presentation.currentUser);
    await SettingsRepository.instance.write(.backupEnabled, true);
    albums = _TestAlbums([first.copyWith(backupSelection: .selected), second]);
    backup = _TestBackup();
    sync = MockBackgroundSyncManager();
    native = MockNativeSyncApi();
    when(native.cancelHashing).thenAnswer((_) async {});
    when(sync.hashAssets).thenAnswer((_) async {});
    when(() => sync.syncRemote()).thenAnswer((_) async => true);
  });

  tearDown(() async {
    await StoreService.I.delete(StoreKey.currentUser);
    await presentation.dispose();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpTestWidget(
      presentation,
      Builder(
        builder: (context) => TextButton(
          onPressed: () =>
              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const BackupAlbumSelectionPage())),
          child: const Text('Choose backup albums'),
        ),
      ),
      overrides: [
        backupAlbumProvider.overrideWith((_) => albums),
        backupProvider.overrideWith((_) => backup),
        backgroundSyncProvider.overrideWithValue(sync),
        nativeSyncApiProvider.overrideWithValue(native),
      ],
    );
    await tester.tap(find.text('Choose backup albums'));
    await tester.pumpAndSettle();
  }

  testWidgets('opening and closing selection without changes does not restart backup', (tester) async {
    await open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(BackupAlbumSelectionPage), findsNothing);
    expect(backup.stopped, 0);
    expect(backup.started, 0);
    verifyNever(sync.hashAssets);
  });

  testWidgets('changing albums with the same photo count refreshes backup once', (tester) async {
    await open(tester);
    albums.setAlbums([first, second.copyWith(backupSelection: .selected)]);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(BackupAlbumSelectionPage), findsNothing);
    expect(backup.stopped, 1);
    expect(backup.started, 1);
    verify(sync.hashAssets).called(1);
    verify(() => sync.syncRemote()).called(1);
  });
}
