import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/providers/api.provider.dart';
import 'package:openapi/api.dart';

final serverAdminServiceProvider = Provider((ref) => ServerAdminService(ref.watch(apiServiceProvider).apiClient));

class AdminRequestException implements Exception {
  final String message;
  const AdminRequestException(this.message);
  @override
  String toString() => message;
}

class ServerAdminService {
  final ApiClient client;
  ServerAdminService(this.client);

  Future<dynamic> request(String method, String path, [Object? body]) async {
    final response = await client.invokeAPI(
      path, method, const [], body, <String, String>{}, const {}, body == null ? null : 'application/json',
    ).timeout(const Duration(seconds: 110));
    final text = utf8.decode(response.bodyBytes);
    if (response.statusCode >= 400) {
      if (response.statusCode == 401) {
        throw const AdminRequestException('登录已过期，请重新登录');
      }
      if (response.statusCode == 403) {
        throw const AdminRequestException('此操作需要管理员权限');
      }
      String message = '服务器请求失败（${response.statusCode}）';
      try {
        final data = jsonDecode(text);
        final detail = data['message'] ?? data['error'];
        if (detail != null) {
          message = detail is List ? detail.join('\n') : detail.toString();
        }
      } on FormatException {
        // A proxy may return an HTML error instead of an API response.
      }
      throw AdminRequestException(message);
    }
    return text.isEmpty ? null : jsonDecode(text);
  }

  Future<Map<String, dynamic>> config(String path) async => Map<String, dynamic>.from(await request('GET', path));

  Future<Map<String, dynamic>> machineLearningStatus() => config('/local-machine-learning/control');

  Future<Map<String, dynamic>> setMachineLearning(bool enabled) async => Map<String, dynamic>.from(
    await request('POST', '/local-machine-learning/control', {'action': enabled ? 'start' : 'stop'}),
  );

  Future<void> saveConfig(String path, Map<String, dynamic> before, Map<String, dynamic> edited) async {
    final latest = await config(path);
    final merged = mergeConfigChanges(before, edited, latest);
    await request('PUT', path, merged);
  }
}

Map<String, dynamic> copyConfig(Map<String, dynamic> value) => jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

Map<String, dynamic> mergeConfigChanges(
  Map<String, dynamic> before, Map<String, dynamic> edited, Map<String, dynamic> latest,
) {
  final result = copyConfig(latest);
  const equal = DeepCollectionEquality();
  for (final entry in edited.entries) {
    if (equal.equals(before[entry.key], entry.value)) {
      continue;
    }
    if (entry.value is Map<String, dynamic> && before[entry.key] is Map<String, dynamic> &&
        latest[entry.key] is Map<String, dynamic>) {
      result[entry.key] = mergeConfigChanges(before[entry.key], entry.value, latest[entry.key]);
    } else {
      if (!equal.equals(before[entry.key], latest[entry.key]) && !equal.equals(entry.value, latest[entry.key])) {
        throw const AdminRequestException('此设置已在其他设备修改，请刷新后再保存');
      }
      result[entry.key] = entry.value;
    }
  }
  return result;
}
