import 'dart:async';
import 'dart:convert';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/services/server_admin.service.dart';
import 'package:openapi/api.dart';

String _text(BuildContext context, String chinese, String english) =>
    Localizations.localeOf(context).languageCode == 'zh' ? chinese : english;

@immutable
class AdminConfigGroup {
  final String key;
  final String zh;
  final String en;
  final Map<String, String> fields;
  const AdminConfigGroup(this.key, this.zh, this.en, [this.fields = const {}]);
}

const _configGroups = [
  AdminConfigGroup('backup', '数据库备份', 'Database backups', {'beta': '备份功能测试版'}),
  AdminConfigGroup('ffmpeg', '视频转码', 'Video transcoding'),
  AdminConfigGroup('image', '图片处理', 'Image processing', {'extractEmbedded': '提取内嵌图片'}),
  AdminConfigGroup('integrityChecks', '文件完整性', 'File integrity'),
  AdminConfigGroup('job', '任务并发', 'Job concurrency'),
  AdminConfigGroup('library', '媒体库', 'Libraries'),
  AdminConfigGroup('logging', '日志', 'Logging'),
  AdminConfigGroup('machineLearning', '机器学习', 'Machine learning'),
  AdminConfigGroup('map', '地图', 'Map'),
  AdminConfigGroup('metadata', '元数据与人脸', 'Metadata and faces'),
  AdminConfigGroup('newVersionCheck', '版本更新', 'Version checks'),
  AdminConfigGroup('nightlyTasks', '定时任务', 'Nightly tasks'),
  AdminConfigGroup('notifications', '通知', 'Notifications'),
  AdminConfigGroup('oauth', 'OAuth 登录', 'OAuth login'),
  AdminConfigGroup('passkey', '通行密钥', 'Passkeys'),
  AdminConfigGroup('passwordLogin', '密码登录', 'Password login'),
  AdminConfigGroup('reverseGeocoding', '反向地理编码', 'Reverse geocoding'),
  AdminConfigGroup('server', '服务器', 'Server'),
  AdminConfigGroup('storageTemplate', '存储路径模板', 'Storage template'),
  AdminConfigGroup('templates', '消息模板', 'Message templates'),
  AdminConfigGroup('theme', '主题', 'Theme'),
  AdminConfigGroup('trash', '回收站', 'Trash'),
  AdminConfigGroup('user', '用户', 'Users'),
];

final _queueNames = {
  QueueName.thumbnailGeneration: ('缩略图', 'Thumbnails'),
  QueueName.metadataExtraction: ('元数据提取', 'Metadata extraction'),
  QueueName.videoConversion: ('视频转码', 'Video transcoding'),
  QueueName.faceDetection: ('人脸检测', 'Face detection'),
  QueueName.facialRecognition: ('人脸识别', 'Facial recognition'),
  QueueName.smartSearch: ('智能搜索', 'Smart search'),
  QueueName.duplicateDetection: ('重复资源检测', 'Duplicate detection'),
  QueueName.backgroundTask: ('后台任务', 'Background tasks'),
  QueueName.storageTemplateMigration: ('存储路径迁移', 'Storage migration'),
  QueueName.migration: ('文件迁移', 'File migration'),
  QueueName.search: ('搜索', 'Search'),
  QueueName.sidecar: ('Sidecar 文件', 'Sidecars'),
  QueueName.library_: ('媒体库扫描', 'Library scan'),
  QueueName.notifications: ('通知', 'Notifications'),
  QueueName.backupDatabase: ('数据库备份', 'Database backups'),
  QueueName.ocr: ('文字识别', 'Text recognition'),
  QueueName.workflow: ('工作流', 'Workflows'),
  QueueName.integrityCheck: ('完整性检查', 'Integrity check'),
  QueueName.editor: ('编辑器', 'Editor'),
};

@immutable
class _ServerAdminState {
  final Map<String, dynamic> before;
  final Map<String, dynamic> defaults;
  final Map<String, dynamic> edited;
  final List<QueueResponseDto> queues;
  final List<Map<String, dynamic>> libraries;
  final List<Map<String, dynamic>> users;
  final Map<String, dynamic> backups;
  final bool machineLearningOnline;
  final bool machineLearningGpuOnline;
  final bool manualProcessingEnabled;
  final String? localMachineLearningUrl;
  final bool loading;
  final bool saving;
  final String? error;
  const _ServerAdminState({
    this.before = const {},
    this.defaults = const {},
    this.edited = const {},
    this.queues = const [],
    this.libraries = const [],
    this.users = const [],
    this.backups = const {},
    this.machineLearningOnline = false,
    this.machineLearningGpuOnline = false,
    this.manualProcessingEnabled = false,
    this.localMachineLearningUrl,
    this.loading = true,
    this.saving = false,
    this.error,
  });

  _ServerAdminState copyWith({
    Map<String, dynamic>? before,
    Map<String, dynamic>? defaults,
    Map<String, dynamic>? edited,
    List<QueueResponseDto>? queues,
    List<Map<String, dynamic>>? libraries,
    List<Map<String, dynamic>>? users,
    Map<String, dynamic>? backups,
    bool? machineLearningOnline,
    bool? machineLearningGpuOnline,
    bool? manualProcessingEnabled,
    String? localMachineLearningUrl,
    bool clearLocalMachineLearningUrl = false,
    bool? loading,
    bool? saving,
    String? error,
    bool clearError = false,
  }) => _ServerAdminState(
    before: before ?? this.before,
    defaults: defaults ?? this.defaults,
    edited: edited ?? this.edited,
    queues: queues ?? this.queues,
    libraries: libraries ?? this.libraries,
    users: users ?? this.users,
    backups: backups ?? this.backups,
    machineLearningOnline: machineLearningOnline ?? this.machineLearningOnline,
    machineLearningGpuOnline: machineLearningGpuOnline ?? this.machineLearningGpuOnline,
    manualProcessingEnabled: manualProcessingEnabled ?? this.manualProcessingEnabled,
    localMachineLearningUrl:
        clearLocalMachineLearningUrl ? null : (localMachineLearningUrl ?? this.localMachineLearningUrl),
    loading: loading ?? this.loading,
    saving: saving ?? this.saving,
    error: clearError ? null : (error ?? this.error),
  );
}

class _ServerAdminController extends StateNotifier<_ServerAdminState> {
  _ServerAdminController(this._service) : super(const _ServerAdminState()) {
    unawaited(refresh(includeAdminData: true));
  }

  final ServerAdminService _service;
  Timer? _timer;
  bool _refreshing = false;

  Future<void> refresh({
    bool showLoading = false,
    bool includeAdminData = false,
    bool resetEdited = false,
  }) async {
    if (_refreshing || (state.saving && !resetEdited)) {
      return;
    }
    _refreshing = true;
    if (showLoading) {
      state = state.copyWith(loading: true, clearError: true);
    }
    try {
      final config = await _service.config('/admin/config');
      final defaults = await _service.config('/admin/config/defaults');
      final queueJson = await _service.request('GET', '/queues') as List<dynamic>;
      List<Map<String, dynamic>> libraries = state.libraries;
      List<Map<String, dynamic>> users = state.users;
      Map<String, dynamic> backups = state.backups;
      if (includeAdminData || state.loading) {
        try {
          libraries = _asMapList(await _service.request('GET', '/libraries'));
          users = _asMapList(await _service.request('GET', '/admin/users'));
          backups = Map<String, dynamic>.from(await _service.request('GET', '/admin/database-backups'));
        } catch (_) {
          // Queue and configuration controls still work if an optional admin endpoint is unavailable.
        }
      }
      final machineLearning = config['machineLearning'] as Map<String, dynamic>;
      final mlUrls = machineLearning['urls'] as List<dynamic>;
      final mlUrl = mlUrls.firstOrNull?.toString();
      final retainPendingChanges = !resetEdited &&
          state.before.isNotEmpty &&
          jsonEncode(state.before) != jsonEncode(state.edited);
      final localControl = localMlControlService(mlUrl);
      final accessToken = Store.tryGet(StoreKey.accessToken);
      Map<String, dynamic> remote;
      try {
        remote = accessToken == null
            ? {'online': false, 'gpu_online': false, 'manual_enabled': false}
            : await localControl.request('GET', '/control', accessToken).timeout(const Duration(seconds: 5));
      } catch (_) {
        remote = {'online': false, 'gpu_online': false, 'manual_enabled': false};
      }
      if (!mounted || (state.saving && !resetEdited)) {
        return;
      }
      state = state.copyWith(
        before: retainPendingChanges ? state.before : config,
        defaults: defaults,
        edited: retainPendingChanges ? state.edited : copyConfig(config),
        queues: [for (final row in queueJson)
          if (QueueName.fromJson(row['name']) != null) QueueResponseDto.fromJson(row)!],
        libraries: libraries,
        users: users,
        backups: backups,
        machineLearningOnline: remote['online'] == true,
        machineLearningGpuOnline: remote['gpu_online'] == true,
        manualProcessingEnabled: remote['manual_enabled'] == true,
        localMachineLearningUrl: mlUrl,
        loading: false,
        clearError: true,
      );
      _timer ??= Timer.periodic(const Duration(seconds: 8), (_) => unawaited(refresh()));
    } catch (error) {
      state = state.copyWith(loading: false, error: _message(error));
    } finally {
      _refreshing = false;
    }
  }

  void updateConfig(Map<String, dynamic> config) => state = state.copyWith(edited: config, clearError: true);

  void resetConfig() => state = state.copyWith(edited: copyConfig(state.defaults), clearError: true);

  Future<void> saveConfig() async {
    if (state.saving) {
      return;
    }
    state = state.copyWith(saving: true, clearError: true);
    try {
      await _service.saveConfig('/admin/config', state.before, state.edited);
      await refresh(resetEdited: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    } finally {
      state = state.copyWith(saving: false);
    }
  }

  Future<void> setQueue(QueueName name, bool paused) async {
    try {
      await _service.request('PUT', '/queues/$name', {'isPaused': paused});
      await refresh();
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> runQueue(QueueName name, {required bool force}) async {
    try {
      await _service.request('PUT', '/jobs/$name', {'command': 'start', 'force': force});
      await refresh();
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> runMaintenance(String jobName) async {
    try {
      await _service.request('POST', '/jobs', {'name': jobName});
      await refresh();
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> scanLibrary(String id) async {
    try {
      await _service.request('POST', '/libraries/$id/scan', const {});
      await refresh();
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> createLibrary(String name, String ownerId, List<String> importPaths) async {
    try {
      await _service.request('POST', '/libraries', {
        'name': name,
        'ownerId': ownerId,
        'importPaths': importPaths,
        'exclusionPatterns': <String>[],
      });
      await refresh(includeAdminData: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> updateLibrary(String id, Map<String, dynamic> update) async {
    try {
      await _service.request('PUT', '/libraries/$id', update);
      await refresh(includeAdminData: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> deleteLibrary(String id) async {
    try {
      await _service.request('DELETE', '/libraries/$id');
      await refresh(includeAdminData: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> createUser(Map<String, dynamic> user) async {
    try {
      await _service.request('POST', '/admin/users', user);
      await refresh(includeAdminData: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> updateUser(String id, Map<String, dynamic> update) async {
    try {
      await _service.request('PUT', '/admin/users/$id', update);
      await refresh(includeAdminData: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> deleteUser(String id, bool force) async {
    try {
      await _service.request('DELETE', '/admin/users/$id', {'force': force});
      await refresh(includeAdminData: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> deleteBackups(List<String> filenames) async {
    try {
      await _service.request('DELETE', '/admin/database-backups', {'backups': filenames});
      await refresh(includeAdminData: true);
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> clearFailedJobs(QueueName name) async {
    try {
      await _service.request('DELETE', '/queues/$name/jobs', {'failed': true});
      await refresh();
    } catch (error) {
      state = state.copyWith(error: _message(error));
    }
  }

  Future<void> setMachineLearning(bool enabled) async {
    if (state.saving) {
      return;
    }
    state = state.copyWith(saving: true, clearError: true);
    try {
      final accessToken = Store.tryGet(StoreKey.accessToken);
      if (accessToken == null) {
        throw const AdminRequestException('登录已过期，请重新登录');
      }
      final machineLearning = state.edited['machineLearning'] as Map<String, dynamic>;
      final mlUrls = machineLearning['urls'] as List<dynamic>;
      final mlUrl = mlUrls.firstOrNull?.toString();
      final localControl = localMlControlService(mlUrl);
      final result = await localControl.request(
        'POST', '/control', accessToken, {'action': enabled ? 'start' : 'stop'},
      );
      state = state.copyWith(
        machineLearningOnline: result['online'] == true,
        machineLearningGpuOnline: result['gpu_online'] == true,
        manualProcessingEnabled: result['manual_enabled'] == true,
        localMachineLearningUrl: result['local_ml_url'] as String?,
        queues: [for (final queue in state.queues)
          if (queue.name != QueueName.faceDetection && queue.name != QueueName.facialRecognition &&
              queue.name != QueueName.smartSearch && queue.name != QueueName.ocr &&
              queue.name != QueueName.duplicateDetection) queue
          else QueueResponseDto(
            isPaused: result['manual_enabled'] != true, name: queue.name, statistics: queue.statistics,
          )],
        clearError: true,
      );
    } catch (error) {
      state = state.copyWith(error: _message(error));
    } finally {
      state = state.copyWith(saving: false);
    }
    await refresh();
  }

  String _message(Object error) => error is AdminRequestException ? error.message : _textFromError(error);

  String _textFromError(Object error) {
    final message = error.toString();
    return message.contains('Socket') || message.contains('Timeout')
        ? '无法连接服务器，请检查网络后刷新'
        : '操作失败，请刷新后重试';
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

List<Map<String, dynamic>> _asMapList(dynamic value) => [
  for (final item in (value as List<dynamic>)) if (item is Map) Map<String, dynamic>.from(item),
];

final _serverAdminProvider = StateNotifierProvider.autoDispose<_ServerAdminController, _ServerAdminState>(
  (ref) => _ServerAdminController(ref.watch(serverAdminServiceProvider)),
);

@RoutePage()
class ServerAdminPage extends ConsumerWidget {
  const ServerAdminPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(_serverAdminProvider);
    final controller = ref.read(_serverAdminProvider.notifier);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return DefaultTabController(length: 4, child: Scaffold(
      appBar: AppBar(
        title: Text(_text(context, '服务器管理', 'Server administration')),
        actions: [IconButton(onPressed: state.loading ? null : () => controller.refresh(showLoading: true),
          icon: const Icon(Icons.refresh), tooltip: _text(context, '刷新', 'Refresh'))],
        bottom: TabBar(isScrollable: true, tabs: [
          Tab(text: zh ? '任务队列' : 'Queues'),
          Tab(text: zh ? '维护任务' : 'Maintenance'),
          Tab(text: zh ? '媒体库与用户' : 'Libraries and users'),
          Tab(text: zh ? '服务器设置' : 'Server settings'),
        ]),
      ),
      body: state.loading && state.queues.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(children: [
              RefreshIndicator(onRefresh: () => controller.refresh(showLoading: true, includeAdminData: true), child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                children: [
                  if (state.error != null) _ErrorPanel(message: state.error!),
                  _MachineLearningCard(state: state, onToggle: controller.setMachineLearning),
                  _QueueList(state: state, onPause: controller.setQueue, onRun: controller.runQueue,
                    onClearFailed: controller.clearFailedJobs),
                ],
              )),
              RefreshIndicator(onRefresh: () => controller.refresh(showLoading: true, includeAdminData: true), child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                children: [
                  if (state.error != null) _ErrorPanel(message: state.error!),
                  _MaintenanceTasks(
                    onRun: controller.runMaintenance,
                    onDeleteBackups: controller.deleteBackups,
                    backups: state.backups,
                  ),
                ],
              )),
              RefreshIndicator(onRefresh: () => controller.refresh(showLoading: true, includeAdminData: true), child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                children: [
                  if (state.error != null) _ErrorPanel(message: state.error!),
                  _LibrariesAndUsers(
                    state: state,
                    onScan: controller.scanLibrary,
                    onCreateLibrary: controller.createLibrary,
                    onUpdateLibrary: controller.updateLibrary,
                    onDeleteLibrary: controller.deleteLibrary,
                    onCreateUser: controller.createUser,
                    onUpdateUser: controller.updateUser,
                    onDeleteUser: controller.deleteUser,
                  ),
                ],
              )),
              RefreshIndicator(onRefresh: () => controller.refresh(showLoading: true, includeAdminData: true), child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                children: [
                  if (state.error != null) _ErrorPanel(message: state.error!),
                  _ConfigurationEditor(before: state.before, defaults: state.defaults, edited: state.edited,
                    saving: state.saving, onChanged: controller.updateConfig, onReset: controller.resetConfig,
                    onSave: controller.saveConfig),
                ],
              )),
            ]),
    ));
  }
}

class _MachineLearningCard extends StatelessWidget {
  final _ServerAdminState state;
  final ValueChanged<bool> onToggle;
  const _MachineLearningCard({required this.state, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final running = state.manualProcessingEnabled;
    final gpuOnline = state.machineLearningGpuOnline;
    final canStart = !state.manualProcessingEnabled && state.machineLearningOnline;
    final url = state.localMachineLearningUrl;
    final status = !state.machineLearningOnline
        ? (zh ? '本机离线' : 'Local PC offline')
        : running && gpuOnline
            ? (zh ? '运行中' : 'Running')
            : running
                ? (zh ? 'GPU 服务未运行' : 'GPU service stopped')
                : gpuOnline
                    ? (zh ? '已连接，等待启动' : 'Connected, idle')
                    : (zh ? '已连接，GPU 已关闭' : 'Connected, GPU stopped');
    return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.memory, color: running ? Colors.green : null),
          title: Text(zh ? '本机 GPU 机器学习' : 'Local GPU machine learning'),
          subtitle: Text(status),
          trailing: state.saving
              ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2))
              : Switch.adaptive(value: running, onChanged: canStart || running ? onToggle : null)),
        if (url != null) SelectableText(url, style: Theme.of(context).textTheme.bodySmall),
      ],
    )));
  }
}

class _QueueList extends StatelessWidget {
  final _ServerAdminState state;
  final Future<void> Function(QueueName, bool) onPause;
  final Future<void> Function(QueueName, {required bool force}) onRun;
  final Future<void> Function(QueueName) onClearFailed;
  const _QueueList({required this.state, required this.onPause, required this.onRun, required this.onClearFailed});

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final queues = [...state.queues]..sort((a, b) =>
      (_queueNames[a.name]?.$1 ?? a.name.toString()).compareTo(_queueNames[b.name]?.$1 ?? b.name.toString()));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.fromLTRB(8, 16, 8, 4), child: Text(zh ? '任务队列' : 'Job queues',
        style: Theme.of(context).textTheme.titleLarge)),
      for (final queue in queues) _QueueTile(queue: queue, zh: zh,
        onPause: (value) => onPause(queue.name, value), onRun: (force) => onRun(queue.name, force: force),
        onClearFailed: () => onClearFailed(queue.name)),
    ]);
  }
}

class _QueueTile extends StatelessWidget {
  final QueueResponseDto queue;
  final bool zh;
  final ValueChanged<bool> onPause;
  final Future<void> Function(bool) onRun;
  final Future<void> Function() onClearFailed;
  const _QueueTile({required this.queue, required this.zh, required this.onPause, required this.onRun,
    required this.onClearFailed});

  @override
  Widget build(BuildContext context) {
    final counts = queue.statistics;
    final label = _queueNames[queue.name];
    return Card(child: Column(children: [
      ListTile(title: Text(label == null ? queue.name.toString() : (zh ? label.$1 : label.$2)),
        subtitle: Text(zh
          ? '处理中 ${counts.active} · 等待 ${counts.waiting} · 完成 ${counts.completed} · 失败 ${counts.failed}'
          : 'Active ${counts.active} · Waiting ${counts.waiting} · Done ${counts.completed} · Failed ${counts.failed}'),
        trailing: Switch.adaptive(value: !queue.isPaused, onChanged: (value) => onPause(!value))),
      Align(alignment: Alignment.centerRight, child: Wrap(spacing: 4, children: [
        TextButton(onPressed: () => onRun(false), child: Text(zh ? '补齐未处理项' : 'Process missing')),
        TextButton(onPressed: () async {
          final approved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
            title: Text(zh ? '重新处理全部资源？' : 'Reprocess all assets?'),
            content: Text(zh
              ? '这会重新处理媒体库中的所有资源，并增加服务器任务量。'
              : 'This will queue all assets again and increase server workload.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(zh ? '取消' : 'Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(zh ? '全部重跑' : 'Process all')),
            ],
          ));
          if (approved == true) {
            await onRun(true);
          }
        }, child: Text(zh ? '全部重跑' : 'Process all')),
        if (counts.failed > 0) TextButton(onPressed: () async {
          final approved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
            title: Text(zh ? '清除失败任务' : 'Clear failed jobs'),
            content: Text(zh
              ? '将从“${label?.$1 ?? queue.name}”队列移除 ${counts.failed} 个失败任务。'
              : 'Remove ${counts.failed} failed jobs from ${label?.$2 ?? queue.name}?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(zh ? '取消' : 'Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(zh ? '清除失败项' : 'Clear failed')),
            ],
          ));
                      if (approved == true) {
            await onClearFailed();
                      }
        }, child: Text(zh ? '清除失败项' : 'Clear failed')),
      ])),
    ]));
  }
}

class _MaintenanceTasks extends StatelessWidget {
  final Future<void> Function(String) onRun;
  final Future<void> Function(List<String>) onDeleteBackups;
  final Map<String, dynamic> backups;
  const _MaintenanceTasks({required this.onRun, required this.backups, required this.onDeleteBackups});

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final labels = <String, (String, String)>{
      'person-cleanup': ('整理人物', 'Clean up people'),
      'tag-cleanup': ('整理标签', 'Clean up tags'),
      'memory-cleanup': ('整理回忆', 'Clean up memories'),
      'user-cleanup': ('整理用户数据', 'Clean up users'),
      'memory-create': ('创建回忆', 'Create memories'),
      'backup-database': ('创建数据库备份', 'Create database backup'),
      'integrity-missing-files': ('检查丢失文件', 'Find missing files'),
      'integrity-untracked-files': ('检查未登记文件', 'Find untracked files'),
      'integrity-checksum-mismatch': ('检查校验和异常', 'Find checksum mismatches'),
      'integrity-missing-files-refresh': ('刷新丢失文件报告', 'Refresh missing files report'),
      'integrity-untracked-files-refresh': ('刷新未登记文件报告', 'Refresh untracked files report'),
      'integrity-checksum-mismatch-refresh': ('刷新校验和异常报告', 'Refresh checksum report'),
    };
    final entries = backups.values.whereType<List>().expand((items) => items).whereType<Map>().toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.all(12), child: Text(zh ? '手动任务' : 'Manual jobs',
        style: Theme.of(context).textTheme.titleLarge)),
      for (final entry in labels.entries) Card(child: ListTile(
        title: Text(zh ? entry.value.$1 : entry.value.$2),
        trailing: IconButton(icon: const Icon(Icons.play_arrow), tooltip: zh ? '运行' : 'Run',
          onPressed: () async {
            if (entry.key == 'user-cleanup') {
              final approved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                title: Text(zh ? '整理用户数据？' : 'Clean up users?'),
                content: Text(zh
                    ? '将永久移除已超过删除期限的用户及其数据。'
                    : 'Users whose deletion period has expired and their data will be permanently removed.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: Text(zh ? '取消' : 'Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(context, true),
                    child: Text(zh ? '整理用户数据' : 'Clean up users')),
                ],
              ));
              if (approved != true) {
                return;
              }
            }
            await onRun(entry.key);
          }),
      )),
      Padding(padding: const EdgeInsets.fromLTRB(12, 20, 12, 8), child: Text(zh ? '数据库备份' : 'Database backups',
        style: Theme.of(context).textTheme.titleLarge)),
      if (entries.isEmpty) ListTile(title: Text(zh ? '暂无备份记录' : 'No backups found')),
      for (final entry in entries.take(10))
        ListTile(title: Text(entry['filename']?.toString() ?? entry['name']?.toString() ?? entry.toString()),
          subtitle: Text(entry['createdAt']?.toString() ?? entry['size']?.toString() ?? ''),
          leading: const Icon(Icons.archive_outlined),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: zh ? '删除备份' : 'Delete backup',
            onPressed: entry['filename'] == null ? null : () async {
              final approved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                title: Text(zh ? '删除数据库备份？' : 'Delete database backup?'),
                content: Text(zh ? '此备份文件将被永久删除。' : 'This backup file will be permanently deleted.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: Text(zh ? '取消' : 'Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(zh ? '删除备份' : 'Delete backup')),
                ],
              ));
              if (approved == true) {
                await onDeleteBackups([entry['filename'].toString()]);
              }
            },
          )),
    ]);
  }
}

class _LibrariesAndUsers extends StatelessWidget {
  final _ServerAdminState state;
  final Future<void> Function(String) onScan;
  final Future<void> Function(String, String, List<String>) onCreateLibrary;
  final Future<void> Function(String, Map<String, dynamic>) onUpdateLibrary;
  final Future<void> Function(String) onDeleteLibrary;
  final Future<void> Function(Map<String, dynamic>) onCreateUser;
  final Future<void> Function(String, Map<String, dynamic>) onUpdateUser;
  final Future<void> Function(String, bool) onDeleteUser;
  const _LibrariesAndUsers({
    required this.state,
    required this.onScan,
    required this.onCreateLibrary,
    required this.onUpdateLibrary,
    required this.onDeleteLibrary,
    required this.onCreateUser,
    required this.onUpdateUser,
    required this.onDeleteUser,
  });

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.all(12), child: Text(zh ? '外部媒体库' : 'External libraries',
        style: Theme.of(context).textTheme.titleLarge)),
      Align(alignment: Alignment.centerRight, child: TextButton.icon(
        icon: const Icon(Icons.add), label: Text(zh ? '创建媒体库' : 'Create library'),
        onPressed: () => unawaited(_showCreateLibrary(context, onCreateLibrary, state.users)),
      )),
      if (state.libraries.isEmpty) ListTile(title: Text(zh ? '没有媒体库' : 'No libraries')),
      for (final library in state.libraries)
        Card(child: ListTile(
          title: Text(library['name']?.toString() ?? library['id']?.toString() ?? ''),
          subtitle: Text(library['refreshedAt']?.toString() ?? ''),
          trailing: PopupMenuButton<String>(
            onSelected: (action) {
              final id = library['id']?.toString();
              if (id == null) {
                return;
              }
              switch (action) {
                case 'scan':
                  unawaited(onScan(id));
                case 'edit':
                  unawaited(_showEditLibrary(context, library, onUpdateLibrary));
                case 'delete':
                  unawaited(_confirmDelete(context, zh, '删除媒体库？', 'Delete library?', () => onDeleteLibrary(id)));
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(value: 'scan', child: Text(zh ? '扫描媒体库' : 'Scan')),
              PopupMenuItem(value: 'edit', child: Text(zh ? '编辑媒体库' : 'Edit')),
              PopupMenuItem(value: 'delete', child: Text(zh ? '删除媒体库' : 'Delete')),
            ],
          ),
        )),
      Padding(padding: const EdgeInsets.fromLTRB(12, 20, 12, 8), child: Text(zh ? '用户' : 'Users',
        style: Theme.of(context).textTheme.titleLarge)),
      if (state.users.isEmpty) ListTile(title: Text(zh ? '没有用户' : 'No users')),
      Align(alignment: Alignment.centerRight, child: TextButton.icon(
        icon: const Icon(Icons.person_add_alt), label: Text(zh ? '创建用户' : 'Create user'),
        onPressed: () => unawaited(_showCreateUser(context, onCreateUser)),
      )),
      for (final user in state.users)
        ListTile(
          leading: Icon(user['isAdmin'] == true ? Icons.admin_panel_settings_outlined : Icons.person_outline),
          title: Text(user['name']?.toString() ?? user['email']?.toString() ?? ''),
          subtitle: Text(user['email']?.toString() ?? ''),
          trailing: PopupMenuButton<String>(
            onSelected: (action) {
              final id = user['id']?.toString();
              if (id == null) {
                return;
              }
                switch (action) {
                  case 'admin':
                    unawaited(onUpdateUser(id, {'isAdmin': user['isAdmin'] != true}));
                  case 'edit':
                    unawaited(_showEditUser(context, user, onUpdateUser));
                  case 'delete':
                    unawaited(_confirmDeleteUser(context, zh, user['email']?.toString() ?? '', onDeleteUser, id));
                }
            },
            itemBuilder: (context) => [
              PopupMenuItem(value: 'edit', child: Text(zh ? '编辑用户' : 'Edit user')),
              PopupMenuItem(value: 'admin',
                child: Text(zh ? (user['isAdmin'] == true ? '撤销管理员' : '设为管理员') : (user['isAdmin'] == true ? 'Remove admin' : 'Make admin'))),
              PopupMenuItem(value: 'delete', child: Text(zh ? '删除用户' : 'Delete user')),
            ],
          ),
        ),
    ]);
  }

  Future<void> _showCreateLibrary(BuildContext context, Future<void> Function(String, String, List<String>) create,
      List<Map<String, dynamic>> users) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    if (users.isEmpty) {
      return;
    }
    final name = TextEditingController();
    final paths = TextEditingController();
    var owner = users.first['id'].toString();
    await showDialog<void>(context: context, builder: (context) => StatefulBuilder(builder: (context, setState) =>
      AlertDialog(
        title: Text(zh ? '创建媒体库' : 'Create library'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: zh ? '名称' : 'Name')),
          TextField(controller: paths, decoration: InputDecoration(labelText: zh ? '导入路径，每行一条' : 'Import paths, one per line')),
          DropdownButtonFormField<String>(
            initialValue: owner,
            decoration: InputDecoration(labelText: zh ? '所有者' : 'Owner'),
            items: [for (final user in users) DropdownMenuItem(
              value: user['id'].toString(), child: Text(user['email']?.toString() ?? user['name']?.toString() ?? '')),
            ],
            onChanged: (value) {
              if (value != null) {
                setState(() => owner = value);
              }
            },
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(zh ? '取消' : 'Cancel')),
        FilledButton(onPressed: () async {
          if (name.text.trim().isEmpty) {
            return;
          }
          await create(
            name.text.trim(),
            owner,
            paths.text.split('\n').map((path) => path.trim()).where((path) => path.isNotEmpty).toList(),
          );
          if (context.mounted) {
            Navigator.pop(context);
          }
          }, child: Text(zh ? '创建' : 'Create')),
        ],
      )));
    name.dispose();
    paths.dispose();
  }

  Future<void> _showEditLibrary(BuildContext context, Map<String, dynamic> library,
      Future<void> Function(String, Map<String, dynamic>) update) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final name = TextEditingController(text: library['name']?.toString() ?? '');
    final paths = TextEditingController(text: (library['importPaths'] as List? ?? []).join('\n'));
    final exclusions = TextEditingController(text: (library['exclusionPatterns'] as List? ?? []).join('\n'));
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text(zh ? '编辑媒体库' : 'Edit library'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: InputDecoration(labelText: zh ? '名称' : 'Name')),
        TextField(controller: paths, maxLines: 3, decoration: InputDecoration(labelText: zh ? '导入路径' : 'Import paths')),
        TextField(controller: exclusions, maxLines: 3, decoration: InputDecoration(labelText: zh ? '排除规则' : 'Exclusions')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(zh ? '取消' : 'Cancel')),
        FilledButton(onPressed: () async {
          await update(library['id'].toString(), {
            'name': name.text.trim(),
            'importPaths': paths.text.split('\n').map((value) => value.trim()).where((value) => value.isNotEmpty).toList(),
            'exclusionPatterns': exclusions.text.split('\n').map((value) => value.trim()).where((value) => value.isNotEmpty).toList(),
          });
          if (context.mounted) {
            Navigator.pop(context);
          }
        }, child: Text(zh ? '保存' : 'Save')),
      ],
    ));
    name.dispose();
    paths.dispose();
    exclusions.dispose();
  }

  Future<void> _showCreateUser(BuildContext context, Future<void> Function(Map<String, dynamic>) create) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final name = TextEditingController();
    final email = TextEditingController();
    final password = TextEditingController();
    var admin = false;
    await showDialog<void>(context: context, builder: (context) => StatefulBuilder(builder: (context, setState) =>
      AlertDialog(
        title: Text(zh ? '创建用户' : 'Create user'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: zh ? '名称' : 'Name')),
          TextField(controller: email, keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(labelText: zh ? '邮箱' : 'Email')),
          TextField(controller: password, obscureText: true,
            decoration: InputDecoration(labelText: zh ? '初始密码' : 'Initial password')),
          SwitchListTile(value: admin, onChanged: (value) => setState(() => admin = value),
            title: Text(zh ? '管理员' : 'Administrator')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(zh ? '取消' : 'Cancel')),
          FilledButton(onPressed: () async {
            if (name.text.trim().isEmpty || email.text.trim().isEmpty || password.text.isEmpty) {
              return;
            }
            await create({'name': name.text.trim(), 'email': email.text.trim(), 'password': password.text, 'isAdmin': admin});
            if (context.mounted) {
              Navigator.pop(context);
            }
          }, child: Text(zh ? '创建用户' : 'Create user')),
        ],
      )));
    name.dispose();
    email.dispose();
    password.dispose();
  }

  Future<void> _showEditUser(BuildContext context, Map<String, dynamic> user,
      Future<void> Function(String, Map<String, dynamic>) update) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final name = TextEditingController(text: user['name']?.toString() ?? '');
    final storageLabel = TextEditingController(text: user['storageLabel']?.toString() ?? '');
    var quota = (user['quotaSizeInBytes'] as num?)?.toInt() ?? 0;
    var shouldChangePassword = false;
    var admin = user['isAdmin'] == true;
    await showDialog<void>(context: context, builder: (context) => StatefulBuilder(builder: (context, setState) =>
      AlertDialog(
        title: Text(zh ? '编辑用户' : 'Edit user'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: zh ? '名称' : 'Name')),
          TextField(controller: storageLabel, decoration: InputDecoration(labelText: zh ? '存储标签' : 'Storage label')),
          SwitchListTile(value: admin, onChanged: (value) => setState(() => admin = value),
            title: Text(zh ? '管理员' : 'Administrator')),
          ListTile(title: Text(zh ? '存储配额（字节）' : 'Storage quota (bytes)'),
            subtitle: TextFormField(initialValue: quota.toString(), keyboardType: TextInputType.number,
              onChanged: (value) => quota = int.tryParse(value) ?? 0)),
          SwitchListTile(value: shouldChangePassword, onChanged: (value) => setState(() => shouldChangePassword = value),
            title: Text(zh ? '下次登录时要求更改密码' : 'Require password change on next login')),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(zh ? '取消' : 'Cancel')),
          FilledButton(onPressed: () async {
            await update(user['id'].toString(), {
              'name': name.text.trim(),
              'storageLabel': storageLabel.text.trim(),
              'quotaSizeInBytes': quota == 0 ? null : quota,
              'isAdmin': admin,
              'shouldChangePassword': shouldChangePassword,
            });
            if (context.mounted) {
              Navigator.pop(context);
            }
          }, child: Text(zh ? '保存' : 'Save')),
        ],
      )));
    name.dispose();
    storageLabel.dispose();
  }

  Future<void> _confirmDelete(
    BuildContext context,
    bool zh,
    String titleZh,
    String titleEn,
    Future<void> Function() action,
  ) async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text(zh ? titleZh : titleEn),
      content: Text(zh ? '此操作可能影响媒体库中的内容，且无法撤销。' : 'This may affect library content and cannot be undone.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(zh ? '取消' : 'Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(zh ? '确认删除' : 'Delete')),
      ],
    ));
    if (confirmed == true) {
      await action();
    }
  }

  Future<void> _confirmDeleteUser(BuildContext context, bool zh, String email,
      Future<void> Function(String, bool) delete, String id) async {
    var force = false;
    final approved = await showDialog<bool>(context: context, builder: (context) => StatefulBuilder(builder: (context, setState) =>
      AlertDialog(
        title: Text(zh ? '删除用户？' : 'Delete user?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(zh ? '将删除 $email 及其账号。' : 'Delete the account $email.'),
          SwitchListTile(value: force, onChanged: (value) => setState(() => force = value),
            title: Text(zh ? '同时删除媒体资源' : 'Also delete media assets')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(zh ? '取消' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(zh ? '删除用户' : 'Delete user')),
        ],
      )));
    if (approved == true) {
      await delete(id, force);
    }
  }
}

class _ConfigurationEditor extends StatelessWidget {
  final Map<String, dynamic> before;
  final Map<String, dynamic> defaults;
  final Map<String, dynamic> edited;
  final bool saving;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final VoidCallback onReset;
  final VoidCallback onSave;
  const _ConfigurationEditor({required this.before, required this.defaults, required this.edited,
    required this.saving, required this.onChanged, required this.onReset, required this.onSave});

  @override
  Widget build(BuildContext context) {
    if (before.isEmpty) {
      return const SizedBox.shrink();
    }
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final changes = jsonEncode(before) != jsonEncode(edited);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.fromLTRB(8, 20, 8, 8), child: Row(children: [
        Expanded(child: Text(zh ? '服务器设置' : 'Server settings', style: Theme.of(context).textTheme.titleLarge)),
        TextButton(onPressed: saving ? null : () async {
          final reset = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
            title: Text(zh ? '恢复默认设置？' : 'Restore default settings?'),
            content: Text(zh ? '服务器的全部设置将恢复为默认值。' : 'All server settings will be reset to their defaults.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(zh ? '取消' : 'Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(zh ? '恢复默认设置' : 'Restore defaults')),
            ],
          ));
          if (reset == true) {
            onReset();
          }
        }, child: Text(zh ? '恢复默认' : 'Defaults')),
      ])),
      for (final group in _configGroups)
        ExpansionTile(
          key: PageStorageKey(group.key), title: Text(zh ? group.zh : group.en),
          children: _fields(context, group, before[group.key], edited[group.key],
            (value) { final copy = copyConfig(edited); copy[group.key] = value; onChanged(copy); }),
        ),
      if (changes) Padding(padding: const EdgeInsets.only(top: 12), child: FilledButton.icon(
        onPressed: saving ? null : onSave, icon: saving ? const SizedBox.square(dimension: 18,
          child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.save_outlined),
        label: Text(zh ? '保存更改' : 'Save changes'),
      )),
    ]);
  }

  List<Widget> _fields(BuildContext context, AdminConfigGroup group, dynamic baseline, dynamic current,
      ValueChanged<dynamic> update) {
    if (baseline is! Map<String, dynamic> || current is! Map<String, dynamic>) {
      return [_MapEditor(value: current, title: group.zh, onChanged: update)];
    }
    return [for (final entry in current.entries) ..._field(context, group, entry.key, baseline[entry.key], entry.value,
      (value) { final copy = Map<String, dynamic>.from(current); copy[entry.key] = value; update(copy); })];
  }

  List<Widget> _field(BuildContext context, AdminConfigGroup group, String key, dynamic baseline, dynamic value,
      ValueChanged<dynamic> update) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final labels = {...group.fields, ..._generalConfigFields};
    final title = labels[key] ?? _humanize(key);
    if (value is bool) {
      return [SwitchListTile.adaptive(title: Text(title), value: value, onChanged: update)];
    }
    if (value is Map<String, dynamic>) {
      return [
        Padding(
          padding: const EdgeInsets.only(left: 12),
          child: ExpansionTile(
            title: Text(labels[key] ?? _humanize(key)),
            children: [
              for (final entry in value.entries)
                ..._field(
                  context,
                  group,
                  entry.key,
                  (baseline as Map<String, dynamic>? ?? const {})[entry.key],
                  entry.value,
                  (next) {
                    final copy = Map<String, dynamic>.from(value);
                    copy[entry.key] = next;
                    update(copy);
                  },
                ),
            ],
          ),
        ),
      ];
    }
    if (value is List) {
      return [_ListEditor(title: title, value: value, onChanged: update)];
    }
    if (value is int || value is double) {
      return [_NumberEditor(title: title, value: value, onChanged: update)];
    }
    if (value is String) {
      return [
        _StringEditor(
          title: title,
          value: value,
          multiline: key == 'customCss',
          obscure: key.toLowerCase().contains('password') || key.toLowerCase().contains('secret'),
          onChanged: update,
        ),
      ];
    }
    final label = value == null ? (zh ? '未设置' : 'Not set') : value is String ? value : jsonEncode(value);
    return [ListTile(title: Text(title), subtitle: Text(label, maxLines: 3, overflow: TextOverflow.ellipsis))];
  }

  String _humanize(String value) => value
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .replaceAll('_', ' ')
      .split(' ').map((word) => word.isEmpty ? word : '${word[0].toUpperCase()}${word.substring(1)}').join(' ');
}

const _generalConfigFields = <String, String>{
  'enabled': '启用', 'modelName': '模型', 'urls': '机器学习服务地址', 'url': '网址', 'host': '主机', 'port': '端口',
  'concurrency': '并发数', 'availabilityChecks': '服务可用性检查', 'interval': '检查间隔', 'timeout': '超时时间',
  'maxResolution': '最大分辨率', 'maxDistance': '最大距离', 'minFaces': '最少人脸数', 'minScore': '最低分数',
  'minDetectionScore': '最低检测分数', 'minRecognitionScore': '最低识别分数', 'nightlyTasks': '夜间任务',
  'missingThumbnails': '补齐缺失缩略图', 'generateMemories': '生成人物回忆', 'clusterNewFaces': '整理新识别人脸',
  'databaseCleanup': '清理数据库', 'syncQuotaUsage': '更新存储用量', 'days': '天数', 'time': '时间',
  'retention': '保留时间', 'deleteDelay': '删除前等待天数', 'template': '模板', 'subject': '主题', 'body': '内容',
  'maxUsers': '最大用户数', 'format': '格式', 'quality': '画质', 'colorspace': '色彩空间', 'thumbnail': '缩略图',
  'preview': '预览图', 'fullsize': '原图', 'theme': '主题', 'customCss': '自定义 CSS', 'storage': '存储',
  'enabledForAll': '对所有用户启用', 'isEnabled': '启用', 'isPaused': '已暂停', 'excludePatterns': '排除规则',
  'includePatterns': '包含规则', 'passwordLogin': '密码登录', 'password': '密码', 'username': '用户名',
  'apiKey': 'API 密钥', 'clientId': '客户端 ID', 'clientSecret': '客户端密钥', 'issuerUrl': '身份提供方地址',
  'redirectUri': '回调地址', 'scope': '权限范围', 'providerId': '提供方 ID', 'email': '邮箱', 'name': '名称',
  'source': '来源', 'path': '路径', 'folder': '文件夹', 'tagline': '签名', 'color': '颜色', 'key': '密钥',
  'defaultQuota': '默认配额', 'maxBitrate': '最大码率', 'targetResolution': '目标分辨率', 'preset': '预设',
  'acceleratedDecode': '硬件加速解码', 'accelDecode': '硬件加速解码', 'accel': '硬件加速', 'transcode': '转码策略',
  'reverseGeocoding': '反向地理编码', 'map': '地图', 'faces': '人脸识别', 'ocr': '文字识别', 'clip': '图像语义搜索',
  'duplicateDetection': '重复资源检测', 'facialRecognition': '人脸识别', 'smartSearch': '智能搜索',
};

class _MapEditor extends StatefulWidget {
  final dynamic value;
  final String title;
  final ValueChanged<dynamic> onChanged;
  const _MapEditor({required this.value, required this.title, required this.onChanged});

  @override
  State<_MapEditor> createState() => _MapEditorState();
}

class _MapEditorState extends State<_MapEditor> {
  late final TextEditingController _controller = TextEditingController(
    text: const JsonEncoder.withIndent('  ').convert(widget.value),
  );
  String? _invalidJson;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return ListTile(title: Text(widget.title), subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(zh ? '此对象使用 JSON 编辑' : 'Edit this object as JSON'),
      TextField(controller: _controller, maxLines: 5, minLines: 2, onChanged: (input) {
        try {
          widget.onChanged(jsonDecode(input));
          setState(() => _invalidJson = null);
        } on FormatException {
          setState(() => _invalidJson = zh ? 'JSON 格式有误' : 'Invalid JSON');
        }
      }),
      if (_invalidJson != null) Text(_invalidJson!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    ]));
  }
}

class _StringEditor extends StatefulWidget {
  final String title;
  final String value;
  final bool multiline;
  final bool obscure;
  final ValueChanged<String> onChanged;
  const _StringEditor({required this.title, required this.value, required this.multiline, required this.obscure,
    required this.onChanged});

  @override
  State<_StringEditor> createState() => _StringEditorState();
}

class _StringEditorState extends State<_StringEditor> {
  late final TextEditingController _controller = TextEditingController(text: widget.value);

  @override
  void didUpdateWidget(covariant _StringEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && _controller.text != widget.value) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(title: Text(widget.title), subtitle: TextField(
    controller: _controller,
    maxLines: widget.multiline ? 6 : 1,
    obscureText: widget.obscure,
    onChanged: widget.onChanged,
  ));
}

class _NumberEditor extends StatefulWidget {
  final String title;
  final num value;
  final ValueChanged<num> onChanged;
  const _NumberEditor({required this.title, required this.value, required this.onChanged});

  @override
  State<_NumberEditor> createState() => _NumberEditorState();
}

class _NumberEditorState extends State<_NumberEditor> {
  late final TextEditingController _controller = TextEditingController(text: widget.value.toString());

  @override
  void didUpdateWidget(covariant _NumberEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final updatedText = widget.value.toString();
    if (oldWidget.value != widget.value && _controller.text != updatedText) {
      _controller.value = TextEditingValue(
        text: updatedText,
        selection: TextSelection.collapsed(offset: updatedText.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(title: Text(widget.title), subtitle: TextField(
    controller: _controller,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    onChanged: (value) {
      final parsed = num.tryParse(value);
        if (parsed != null) {
        widget.onChanged(value.contains('.') ? parsed.toDouble() : parsed.toInt());
        }
    },
  ));
}

class _ListEditor extends StatefulWidget {
  final String title;
  final List<dynamic> value;
  final ValueChanged<List<dynamic>> onChanged;
  const _ListEditor({required this.title, required this.value, required this.onChanged});
  @override
  State<_ListEditor> createState() => _ListEditorState();
}

class _ListEditorState extends State<_ListEditor> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value.map((item) => item is String ? item : jsonEncode(item)).join('\n'),
  );

  String _text(List<dynamic> value) =>
      value.map((item) => item is String ? item : jsonEncode(item)).join('\n');

  @override
  void didUpdateWidget(covariant _ListEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final updatedText = _text(widget.value);
    if (oldWidget.value != widget.value && _controller.text != updatedText) {
      _controller.value = TextEditingValue(
        text: updatedText,
        selection: TextSelection.collapsed(offset: updatedText.length),
      );
    }
  }
  @override
  void dispose() { _controller.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => ListTile(title: Text(widget.title), subtitle: TextField(
    controller: _controller,
    maxLines: 4,
    onChanged: (value) => widget.onChanged(
      value.split('\n').map((item) {
        if (widget.value.every((element) => element is String)) {
          return item;
        }
        try {
          return jsonDecode(item);
        } on FormatException {
          return item;
        }
      }).toList(),
    ),
  ));
}

class _ErrorPanel extends StatelessWidget {
  final String message;
  const _ErrorPanel({required this.message});
  @override
  Widget build(BuildContext context) => Card(color: Theme.of(context).colorScheme.errorContainer,
    child: Padding(padding: const EdgeInsets.all(12), child: Text(message)));
}
