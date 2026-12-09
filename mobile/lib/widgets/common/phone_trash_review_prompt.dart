import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/album_gallery_sync.service.dart';
import 'package:immich_mobile/domain/services/gallery_sync_state.dart';
import 'package:immich_mobile/providers/infrastructure/readonly_mode.provider.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:logging/logging.dart';

/// Offers the choice only from the signed-in app, on launch or return to the foreground.
class PhoneTrashReviewPrompt extends ConsumerStatefulWidget {
  const PhoneTrashReviewPrompt({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<PhoneTrashReviewPrompt> createState() => _PhoneTrashReviewPromptState();
}

class _PhoneTrashReviewPromptState extends ConsumerState<PhoneTrashReviewPrompt> with WidgetsBindingObserver {
  final _log = Logger('PhoneTrashReview');
  bool _reviewing = false;

  bool get _isForeground => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_review()));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_review());
    }
  }

  Future<void> _review() async {
    if (!mounted || !_isForeground || _reviewing || !galleryMirrorEnabled || ref.read(readonlyModeProvider)) {
      return;
    }
    _reviewing = true;
    try {
      final service = ref.read(albumGallerySyncProvider);
      final review = await service.findPhoneTrashForReview();
      if (review == null || !mounted || !_isForeground || ref.read(readonlyModeProvider)) {
        return;
      }
      final moved = await showDialog<int>(
        context: context,
        builder: (_) => _PhoneTrashDialog(
          review: review,
          resolve: (decision) async {
            if (!mounted || !_isForeground || ref.read(readonlyModeProvider)) {
              return 0;
            }
            return service.resolvePhoneTrash(review, decision);
          },
        ),
      );
      if (mounted && moved != null && moved > 0) {
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        ImmichToast.show(context: context, msg: zh ? '已将 $moved 张照片移入云端回收站' : 'Moved $moved photos to Immich trash');
      }
    } on Exception catch (error, stack) {
      _log.warning('Could not check phone trash for review', error, stack);
    } finally {
      _reviewing = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _PhoneTrashDialog extends StatefulWidget {
  const _PhoneTrashDialog({required this.review, required this.resolve});

  final PhoneTrashReview review;
  final Future<int> Function(PhoneTrashDecision) resolve;

  @override
  State<_PhoneTrashDialog> createState() => _PhoneTrashDialogState();
}

class _PhoneTrashDialogState extends State<_PhoneTrashDialog> {
  final _log = Logger('PhoneTrashReview');
  bool _saving = false;
  String? _error;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';

  Future<void> _resolve(PhoneTrashDecision decision) async {
    if (_saving) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final count = await widget.resolve(decision);
      if (mounted) {
        Navigator.of(context).pop(decision == .moveToTrash ? count : 0);
      }
    } on PhoneTrashReviewBusy {
      if (mounted) {
        setState(() => _error = _zh ? '相册正在同步，请稍后重试。' : 'Albums are syncing. Try again shortly.');
      }
    } on PhoneTrashUnavailable {
      if (mounted) {
        setState(() => _error = _zh ? '云端回收站不可用。' : 'Immich trash is unavailable.');
      }
    } on Exception catch (error, stack) {
      _log.warning('Could not save phone trash decision', error, stack);
      if (mounted) {
        setState(() => _error = _zh ? '没能完成操作，请重试。' : 'Could not complete the action. Try again.');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.review.photos.length;
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(_zh ? '也删除云端照片？' : 'Delete these photos from Immich too?'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _zh
                    ? '手机回收站里的 $count 张照片在 Immich 上还有副本。移入云端回收站后，仍可恢复。'
                    : '$count photos in your phone’s trash still have copies in Immich. You can restore them from Immich trash.',
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: count,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(widget.review.photos[index].name),
                  ),
                ),
              ),
              if (_error case final message?) ...[
                const SizedBox(height: 8),
                Text(message, style: TextStyle(color: theme.colorScheme.error)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: Text(_zh ? '稍后决定' : 'Decide later'),
          ),
          TextButton(
            onPressed: _saving ? null : () => _resolve(.keepCloud),
            child: Text(_zh ? '保留云端副本' : 'Keep in Immich'),
          ),
          TextButton(
            onPressed: _saving ? null : () => _resolve(.moveToTrash),
            style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
            child: Text(_zh ? '移入云端回收站' : 'Move to Immich trash'),
          ),
        ],
      ),
    );
  }
}
