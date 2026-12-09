import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/backup_album_name.dart';

void main() {
  test('old device suffix resolves to the original album name', () {
    expect(backupAlbumName('pixez（小米 13）'), 'pixez');
    expect(backupAlbumName('Camera (Xiaomi 13)'), 'Camera');
    expect(backupAlbumName('相机（小米13）'), '相机');
  });

  test('regular album names and other parenthetical text are preserved', () {
    expect(backupAlbumName('pixez'), 'pixez');
    expect(backupAlbumName('东京（2026）'), '东京（2026）');
    expect(backupAlbumName('小米 13 试拍'), '小米 13 试拍');
    expect(backupAlbumName('（小米 13）'), '（小米 13）');
  });
}
