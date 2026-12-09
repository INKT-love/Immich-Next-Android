import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/server_admin.service.dart';

void main() {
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
