import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _discovery = MethodChannel('app.immich/lan_discovery');

bool _localIpv4(Uri uri) {
  final address = InternetAddress.tryParse(uri.host);
  if (uri.scheme != 'http' ||
      uri.userInfo.isNotEmpty ||
      uri.path.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      address?.type != InternetAddressType.IPv4) {
    return false;
  }
  final bytes = address!.rawAddress;
  return bytes[0] == 10 ||
      (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
      (bytes[0] == 192 && bytes[1] == 168);
}

Future<bool> _isImmich(HttpClient client, Uri origin) async {
  try {
    final request = await client.getUrl(origin.replace(path: '/api/server/ping')).timeout(const Duration(seconds: 2));
    request.followRedirects = false;
    final response = await request.close().timeout(const Duration(seconds: 2));
    if (response.statusCode != HttpStatus.ok) {
      return false;
    }
    final chunks = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 2))) {
      chunks.addAll(chunk);
      if (chunks.length > 1024) {
        return false;
      }
    }
    final json = jsonDecode(utf8.decode(chunks));
    return json is Map<String, dynamic> && json['res'] == 'pong';
  } on Exception {
    return false;
  }
}

Future<List<({String name, String url})>> _discoverServers() async {
  final records = await _discovery.invokeListMethod<Map<Object?, Object?>>('discover') ?? const [];
  final candidates = <Uri, String>{};
  for (final record in records.take(12)) {
    final name = record['name'];
    final url = record['url'];
    if (name is! String || name.isEmpty || url is! String) {
      continue;
    }
    final uri = Uri.tryParse(url);
    if (uri != null && _localIpv4(uri)) {
      candidates[uri] = name;
    }
  }
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 2)
    ..findProxy = (_) => 'DIRECT';
  try {
    final verified = await Future.wait(
      candidates.entries.map((entry) async {
        final ok = await _isImmich(client, entry.key).timeout(const Duration(seconds: 3), onTimeout: () => false);
        return ok ? (name: entry.value, url: entry.key.toString()) : null;
      }),
    );
    return verified.nonNulls.toList();
  } finally {
    client.close(force: true);
  }
}

class LanDiscoveryButton extends StatelessWidget {
  const LanDiscoveryButton({super.key, required this.onSelected, required this.enabled});

  final ValueChanged<String> onSelected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return TextButton.icon(
      onPressed: enabled
          ? () async {
              final selected = await showModalBottomSheet<String>(
                context: context,
                builder: (_) => const _LanServers(),
              );
              if (context.mounted && selected != null) {
                onSelected(selected);
              }
            }
          : null,
      icon: const Icon(Icons.wifi_find_outlined),
      label: Text(zh ? '查找局域网服务器' : 'Find local servers'),
    );
  }
}

class _LanServers extends StatefulWidget {
  const _LanServers();

  @override
  State<_LanServers> createState() => _LanServersState();
}

class _LanServersState extends State<_LanServers> {
  late Future<List<({String name, String url})>> _results;

  @override
  void initState() {
    super.initState();
    _results = _discoverServers();
  }

  @override
  void dispose() {
    unawaited(_discovery.invokeMethod<void>('stop').catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: FutureBuilder(
          future: _results,
          builder: (context, snapshot) {
            final servers = snapshot.data ?? const [];
            final searching = snapshot.connectionState != ConnectionState.done;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(zh ? '局域网服务器' : 'Local servers', style: Theme.of(context).textTheme.titleLarge),
                if (searching) ...[
                  const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: LinearProgressIndicator()),
                  Text(zh ? '正在查找…' : 'Searching…'),
                ] else if (servers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      snapshot.hasError
                          ? (zh
                                ? '无法查找。检查局域网权限，也可以手动输入地址。'
                                : 'Check local network access or enter the address manually.')
                          : (zh
                                ? '没找到服务器。确认已连上同一 Wi‑Fi，也可以手动输入地址。'
                                : 'No servers found. Check Wi‑Fi or enter the address manually.'),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final server in servers)
                          ListTile(
                            leading: const Icon(Icons.storage_outlined),
                            title: Text(server.name),
                            subtitle: Text(server.url),
                            onTap: () => Navigator.pop(context, server.url),
                          ),
                      ],
                    ),
                  ),
                if (!searching && servers.isEmpty)
                  TextButton(
                    onPressed: () => setState(() => _results = _discoverServers()),
                    child: Text(zh ? '重新查找' : 'Search again'),
                  ),
                TextButton(onPressed: () => Navigator.pop(context), child: Text(zh ? '关闭' : 'Close')),
              ],
            );
          },
        ),
      ),
    );
  }
}
