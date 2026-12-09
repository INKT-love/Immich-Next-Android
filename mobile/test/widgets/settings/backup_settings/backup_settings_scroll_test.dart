import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/config/app_config.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync.service.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/utils/upload_speed_calculator.dart';
import 'package:immich_mobile/widgets/backup/backup_sync_progress.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/backup_settings.dart';
import 'package:mocktail/mocktail.dart';

import '../../../infrastructure/repository.mock.dart';
import '../../../service.mocks.dart';
import '../../../unit/presentation/presentation_context.dart';

class _MockAlbumGallerySyncService extends Mock implements AlbumGallerySyncService {}

void main() {
  late PresentationContext context;
  setUp(() async => context = await PresentationContext.create());
  tearDown(() => context.dispose());

  for (final syncAlbums in [false, true]) {
    testWidgets('backup page scrolls from the album sync section (album organization: $syncAlbums)', (tester) async {
      await tester.binding.setSurfaceSize(const Size(520, 460));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(albumGalleryChannel, (_) async => true);
      addTearDown(() => messenger.setMockMethodCallHandler(albumGalleryChannel, null));
      final gallery = _MockAlbumGallerySyncService();
      when(() => gallery.state).thenReturn(albumGalleryIdle);
      when(() => gallery.updates).thenAnswer((_) => const Stream.empty());

      await tester.pumpTestWidget(
        context,
        const BackupSettings(),
        overrides: [
          appConfigProvider.overrideWithValue(AppConfig(backup: BackupConfig(syncAlbums: syncAlbums))),
          albumGallerySyncProvider.overrideWithValue(gallery),
          backupProvider.overrideWith((_) => _testBackup()),
        ],
      );

      final scrollable = find.byType(Scrollable).first;
      final position = tester.state<ScrollableState>(scrollable).position;
      final syncOption = find.text('Two-way sync');
      await tester.scrollUntilVisible(syncOption, 140, scrollable: scrollable);
      await tester.pumpAndSettle();

      Future<void> checkDrag(Finder tile) async {
        await Scrollable.ensureVisible(tester.element(tile), alignment: 0.4);
        await tester.pumpAndSettle();
        final before = position.pixels;
        await tester.timedDragFrom(tester.getCenter(tile), const Offset(0, -95), const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(position.pixels, greaterThan(before + 20));

        final after = position.pixels;
        await tester.timedDragFrom(tester.getCenter(tile), const Offset(0, 95), const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(position.pixels, lessThan(after - 20));
      }

      await checkDrag(syncOption);
      expect(find.text('Sync now'), findsOneWidget);
    });
  }
  testWidgets('download-only sync shows the local count and total and inline settings stay in one scroll area', (
    tester,
  ) async {
    final gallery = _MockAlbumGallerySyncService();
    final events = StreamController<AlbumGallerySyncResult>.broadcast();
    addTearDown(() => unawaited(events.close()));
    when(() => gallery.state).thenReturn(albumGalleryIdle);
    when(() => gallery.updates).thenAnswer((_) => events.stream);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(albumGalleryChannel, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(albumGalleryChannel, null));
    final settings = MockSettingsRepository();
    when(() => settings.write(SettingsKey.backupDownloadConcurrency, 23)).thenAnswer((_) async {});

    await tester.pumpTestWidget(
      context,
      ListView(
        children: const [
          BackupSyncProgressCard(),
          ExpansionTile(title: Text('Backup and sync'), children: [BackupSettings(embedded: true)]),
        ],
      ),
      overrides: [
        appConfigProvider.overrideWithValue(const AppConfig(backup: BackupConfig(downloadAlbums: true))),
        albumGallerySyncProvider.overrideWithValue(gallery),
        backupProvider.overrideWith((_) => _testBackup()),
      ],
    );
    expect(find.text('Automatic upload'), findsNothing);
    await tester.tap(find.text('Backup and sync'));
    await tester.pumpAndSettle();
    expect(find.text('Automatic upload'), findsOneWidget);
    expect(find.byType(Scrollable), findsOneWidget);

    events.add((status: .running, downloaded: 3, changed: 0, failed: 0, localCount: 7, total: 10));
    await tester.pump();
    await tester.pump();
    expect(find.text('Syncing to phone…'), findsOneWidget);
    expect(find.text('7 / 10 on this phone'), findsOneWidget);
    expect(find.text('Syncing to phone… · 7 / 10 on this phone'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.7);

    events.add((status: .complete, downloaded: 6, changed: 0, failed: 0, localCount: 10, total: 10));
    await tester.pump();
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Photos and videos saved to phone'), findsOneWidget);
    expect(find.text('10 / 10 on this phone'), findsOneWidget);
  });
  testWidgets('the download slider writes its own setting without changing uploads', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final settings = MockSettingsRepository();
    when(() => settings.write(SettingsKey.backupDownloadConcurrency, 23)).thenAnswer((_) async {});
    messenger.setMockMethodCallHandler(albumGalleryChannel, (_) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(albumGalleryChannel, null));
    await tester.pumpTestWidget(
      context,
      const BackupSettings(),
      overrides: [
        backupProvider.overrideWith((_) => _testBackup()),
        settingsProvider.overrideWithValue(settings),
        appConfigProvider.overrideWithValue(const AppConfig()),
      ],
    );

    final uploadText = find.text('Parallel uploads · 16');
    final downloadText = find.text('Parallel downloads · 16');
    await tester.scrollUntilVisible(downloadText, 250);
    await tester.ensureVisible(downloadText);
    await tester.pumpAndSettle();
    expect(downloadText, findsOneWidget);

    final slider = find.descendant(
      of: find.ancestor(of: downloadText, matching: find.byType(Column)).first,
      matching: find.byType(Slider),
    );
    final control = tester.widget<Slider>(slider);
    expect(control.min, 1);
    expect(control.max, 32);
    expect(control.value, 16);
    control.onChanged!(23);
    await tester.pump();
    expect(find.text('Parallel downloads · 23'), findsOneWidget);
    control.onChangeEnd!(23);
    await tester.pumpAndSettle();
    expect(uploadText, findsOneWidget);
    verify(() => settings.write(SettingsKey.backupDownloadConcurrency, 23)).called(1);
  });
}

BackupNotifier _testBackup() =>
    BackupNotifier(MockForegroundUploadService(), MockBackgroundUploadService(), UploadSpeedManager());
