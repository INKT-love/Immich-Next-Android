import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:immich_mobile/services/server_admin.service.dart';
import 'package:openapi/api.dart';

void main() {
  group('ServerAdminService requests', () {
    test('loads configuration through ApiClient with mutable request headers', () async {
      final client = ApiClient(basePath: 'http://immich.example/api')
        ..addDefaultHeader('x-test-header', 'present')
        ..client = MockClient((request) async {
          expect(request.url.path, '/api/admin/config');
          expect(request.headers['x-test-header'], 'present');
          return http.Response('{"machineLearning":{"enabled":false}}', 200);
        });
      final result = await ServerAdminService(client).config('/admin/config');
      expect(result['machineLearning']['enabled'], false);
    });

    test('sends queue changes through ApiClient with a JSON content type', () async {
      final client = ApiClient(basePath: 'http://immich.example/api')
        ..client = MockClient((request) async {
          expect(request.method, 'PUT');
          expect(request.headers['content-type'], contains('application/json'));
          expect(jsonDecode(request.body), {'isPaused': false});
          return http.Response('', 204);
        });
      await ServerAdminService(client).request('PUT', '/queues/smartSearch', {'isPaused': false});
    });
  });

  group('mergeConfigChanges', () {
    test('preserves server changes outside the edited fields', () {
      final result = mergeConfigChanges(
        {
          'machineLearning': {'enabled': false, 'urls': ['http://ml-host.example:3003']},
          'theme': {'customCss': ''},
        },
        {
          'machineLearning': {'enabled': true, 'urls': ['http://ml-host.example:3003']},
          'theme': {'customCss': ''},
        },
        {
          'machineLearning': {'enabled': false, 'urls': ['http://ml-host.example:3003']},
          'theme': {'customCss': 'changed from the web'},
          'newServerSetting': true,
        },
      );

      expect((result['machineLearning'] as Map<String, dynamic>)['enabled'], true);
      expect((result['theme'] as Map<String, dynamic>)['customCss'], 'changed from the web');
      expect(result['newServerSetting'], true);
    });

    test('rejects a concurrent edit to the same field', () {
      expect(
        () => mergeConfigChanges(
          {'machineLearning': {'enabled': false}},
          {'machineLearning': {'enabled': true}},
          {'machineLearning': {'enabled': null}},
        ),
        throwsA(isA<AdminRequestException>()),
      );
    });

    test('accepts a server update that already matches the requested value', () {
      final result = mergeConfigChanges(
        {'machineLearning': {'enabled': false}},
        {'machineLearning': {'enabled': true}},
        {'machineLearning': {'enabled': true}},
      );

      expect((result['machineLearning'] as Map<String, dynamic>)['enabled'], true);
    });
  });
}
