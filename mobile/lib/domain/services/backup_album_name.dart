// An older one-time import could append this device label when the cloud
// already had an album with the same name.
final _legacyDeviceSuffix = RegExp(r'\s*(?:（(?:小米|Xiaomi)\s*13）|\((?:小米|Xiaomi)\s*13\))\s*$', caseSensitive: false);

String backupAlbumName(String name) {
  final plain = name.replaceFirst(_legacyDeviceSuffix, '').trimRight();
  return plain.isEmpty ? name : plain;
}
