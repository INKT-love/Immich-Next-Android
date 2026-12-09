import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/services/gallery_sync_state.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/widgets/settings/backup_settings/gallery_sync_options.dart';
import 'package:logging/logging.dart';

/// Show setup once for a device/account and restore that device's saved choices on re-login.
Future<bool> configureGalleryOnLogin(BuildContext context) async {
  if (!CurrentPlatform.isAndroid) {
    return false;
  }
  final state = GallerySyncState.current();
  if (state == null) {
    return false;
  }
  final previous = await state.deviceProfile();
  if (previous != null) {
    await SettingsRepository.instance.writeBackupSync(previous);
    return true;
  }
  return context.mounted && await showGallerySyncSetup(context, state: state);
}

Future<bool> showGallerySyncSetup(BuildContext context, {required GallerySyncState state}) async {
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _GallerySyncSetup(state: state),
      ) ??
      false;
}

class _GallerySyncSetup extends ConsumerStatefulWidget {
  const _GallerySyncSetup({required this.state});

  final GallerySyncState state;

  @override
  ConsumerState<_GallerySyncSetup> createState() => _GallerySyncSetupState();
}

class _GallerySyncSetupState extends ConsumerState<_GallerySyncSetup> {
  final _log = Logger('GallerySyncSetup');
  BackupConfig? _draft;
  GallerySyncCapabilities _capabilities = (download: false, mirror: false);
  bool _saving = false;
  bool _savedDefaults = false;
  String? _error;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final capabilities = await loadGallerySyncCapabilities();
    BackupConfig? previous;
    try {
      previous = await widget.state.loadProfile();
    } on Exception catch (error, stack) {
      _log.fine('Could not load saved sync choices', error, stack);
    }
    if (!mounted) {
      return;
    }
    final choices = previous ?? const BackupConfig(syncAlbums: true);
    setState(() {
      _savedDefaults = previous != null;
      _capabilities = capabilities;
      _draft = choices.copyWith(
        downloadAlbums: capabilities.download && choices.downloadAlbums,
        mirrorAlbums: capabilities.mirror && choices.isTwoWaySyncActive,
      );
    });
  }

  Future<void> _save({required bool skip}) async {
    if (_saving || _draft == null) {
      return;
    }
    final next = skip ? const BackupConfig() : _draft!;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final error = await gallerySyncPermissionError(ref, const BackupConfig(), next, zh: _zh);
      if (!mounted) {
        return;
      }
      if (error != null) {
        setState(() => _error = error);
        return;
      }
      await saveGallerySyncChoices(next, state: widget.state);
      if (!skip && !next.isTwoWaySyncActive && _capabilities.download) {
        unawaited(saveGalleryAccountDefaults(next, widget.state));
      }
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error, stack) {
      _log.warning('Could not save sync choices', error, stack);
      if (mounted) {
        setState(() => _error = _zh ? '没能保存同步设置，请重试。' : 'Could not save sync settings. Try again.');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(_zh ? '设置这台设备的照片同步' : 'Set up photo sync on this device'),
        scrollable: true,
        content: _draft == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_savedDefaults) Text(_zh ? '已带入上次保存的选项。' : 'Your last saved choices are selected.'),
                  GallerySyncOptions(
                    backup: _draft!,
                    capabilities: _capabilities,
                    onboarding: true,
                    onChanged: _saving ? null : (next) => setState(() => _draft = next),
                  ),
                  if (_error case final message?)
                    Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ),
        actions: [
          TextButton(
            onPressed: _saving || _draft == null ? null : () => _save(skip: true),
            child: Text(_zh ? '暂不开启' : 'Not now'),
          ),
          FilledButton(
            onPressed: _saving || _draft == null ? null : () => _save(skip: false),
            child: Text(_zh ? '保存设置' : 'Save settings'),
          ),
        ],
      ),
    );
  }
}
