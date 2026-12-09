import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/album_original_download.dart';
import 'package:immich_mobile/domain/services/gallery_sync_state.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/gallery_sync_setup.dart';
import 'package:mocktail/mocktail.dart';

import '../infrastructure/repository.mock.dart';
import 'repository_context.dart';

class _TestSyncState extends GallerySyncState {
  _TestSyncState(this.profile) : super(Uri.parse('http://127.0.0.1/api'), 'test-user');
  final BackupConfig? profile;
  BackupConfig? deviceChoice;
  BackupConfig? accountChoice;

  @override
  Future<BackupConfig?> loadProfile() async => profile;

  @override
  Future<void> saveProfile(BackupConfig profile) async => accountChoice = profile;

  @override
  Future<void> markConfigured(BackupConfig profile) async => deviceChoice = profile;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late MediumRepositoryContext db;

  setUpAll(() async {
    final store = MockStoreRepository();
    final user = UserDto(
      id: 'test-user',
      email: 'sync@example.test',
      name: 'Sync test',
      memoryEnabled: false,
      inTimeline: false,
      isPartnerSharedBy: false,
      profileChangedAt: DateTime(2026),
      hasProfileImage: false,
    );
    when(store.getAll).thenAnswer(
      (_) async => [
        StoreDto(StoreKey.currentUser, user),
        const StoreDto(StoreKey.serverEndpoint, 'http://127.0.0.1/api'),
      ],
    );
    await StoreService.init(storeRepository: store, listenUpdates: false);
  });

  tearDownAll(() => StoreService.I.dispose());

  setUp(() async {
    db = MediumRepositoryContext();
    await SettingsRepository.ensureInitialized(db.db);
    messenger.setMockMethodCallHandler(albumGalleryChannel, (_) async => true);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(albumGalleryChannel, null);
    await SettingsRepository.reset();
    await db.dispose();
  });

  Future<void> open(WidgetTester tester, _TestSyncState state) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showGallerySyncSetup(context, state: state),
                child: const Text('Open setup'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open setup'));
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, String title) =>
      tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title)).value;

  testWidgets('new device shows all three choices without starting sync', (tester) async {
    final state = _TestSyncState(null);
    await open(tester, state);
    expect(enabled(tester, 'Automatic upload'), isFalse);
    expect(enabled(tester, 'Automatic download'), isFalse);
    expect(enabled(tester, 'Two-way sync'), isFalse);
    expect(state.deviceChoice, isNull);
  });

  testWidgets('saved device defaults are editable and selecting mirror enables both directions', (tester) async {
    final state = _TestSyncState(const BackupConfig(downloadAlbums: true));
    await open(tester, state);
    expect(find.text('Your last saved choices are selected.'), findsOneWidget);
    expect(enabled(tester, 'Automatic upload'), isFalse);
    expect(enabled(tester, 'Automatic download'), isTrue);
    await tester.tap(find.text('Two-way sync'));
    await tester.pumpAndSettle();
    expect(enabled(tester, 'Automatic upload'), isTrue);
    expect(enabled(tester, 'Automatic download'), isTrue);
    expect(enabled(tester, 'Two-way sync'), isTrue);
    await tester.tap(find.text('Automatic download'));
    await tester.pumpAndSettle();
    expect(enabled(tester, 'Two-way sync'), isTrue);
    expect(find.text('Paused · Automatic download is off'), findsOneWidget);
  });

  testWidgets('saved two-way sync shows why it is paused when upload is turned off', (tester) async {
    final state = _TestSyncState(
      const BackupConfig(enabled: true, syncAlbums: true, downloadAlbums: true, mirrorAlbums: true),
    );
    await open(tester, state);
    await tester.tap(find.text('Automatic upload'));
    await tester.pumpAndSettle();
    expect(find.text('Paused · Automatic upload is off'), findsOneWidget);
    expect(enabled(tester, 'Two-way sync'), isTrue);
    await tester.tap(find.text('Two-way sync'));
    await tester.pumpAndSettle();
    expect(find.text('Paused · Automatic upload is off'), findsNothing);
    expect(enabled(tester, 'Two-way sync'), isFalse);
    expect(enabled(tester, 'Automatic download'), isTrue);
  });
}
