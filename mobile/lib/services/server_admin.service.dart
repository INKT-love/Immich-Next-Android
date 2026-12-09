import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/providers/api.provider.dart';
import 'package:openapi/api.dart';

final serverAdminServiceProvider = Provider((ref) => ServerAdminService(ref.watch(apiServiceProvider).apiClient));

String _decodeMessage(int statusCode, String body) {
  try {
    final value = jsonDecode(body) as Map<String, dynamic>;
    final message = value['message'] ?? value['error'];
    if (message != null) {
      return message.toString();
    }
  } on FormatException {
    // The proxy can return a non-JSON response.
  }
  if (statusCode == 401) {
    return '登录已过期，请重新登录';
  }
  if (statusCode == 403) {
    return '此操作需要管理员权限';
  }
  return '本机机器学习服务请求失败（$statusCode）';
}
LocalMlControlService localMlControlService(String? mlUrl) {
  final endpoint = Store.tryGet(StoreKey.serverEndpoint);
  if (endpoint == null) {
    throw const AdminRequestException('请先连接 Immich 服务器');
  }
  final mlHost = Uri.parse(mlUrl ?? endpoint).host;
  return LocalMlControlService(client: NetworkRepository.client, host: mlHost);
}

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

class LocalMlControlService {
  final http.Client client;
  final String host;
  LocalMlControlService({required this.client, required this.host});

  Future<Map<String, dynamic>> request(String method, String path, String accessToken, [Object? body]) async {
    final uri = Uri(scheme: 'http', host: host, port: 3004, path: path);
    final encodedToken = Uri.encodeComponent(accessToken);
    final request = http.Request(method, uri)
      ..headers['Authorization'] = 'Bearer $accessToken'
      ..headers['x-immich-user-token'] = accessToken
      ..headers['Cookie'] =
          'immich_access_token=$encodedToken; immich_is_authenticated=true; immich_auth_type=password'
      ..headers['Accept'] = 'application/json'
      ..headers['Cache-Control'] = 'no-store';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await client.send(request).then(http.Response.fromStream)
        .timeout(const Duration(seconds: 110));
    if (response.statusCode >= 400) {
      throw AdminRequestException(_decodeMessage(response.statusCode, response.body));
    }
    return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
  }
}
