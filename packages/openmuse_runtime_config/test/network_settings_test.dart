import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_runtime_config/openmuse_runtime_config.dart';

void main() {
  for (final key in ['network.dnsResolver', 'navigation.helpUri']) {
    test('$key accepts only a validated HTTPS recipient', () {
      final config = ClientSettings.fromJson({
        'parameters': {key: 'https://services.example.test/resolve'},
      });
      expect(config.parameters[key], 'https://services.example.test/resolve');
      for (final value in [
        'http://services.example.test/resolve',
        'https://credentials@services.example.test/resolve',
        'https://services.example.test/resolve?token=value',
        'https://services.example.test/resolve#fragment',
        'https://services.example.test/../resolve',
        true,
      ]) {
        expect(
          () => ClientSettings.fromJson({
            'parameters': {key: value},
          }),
          throwsFormatException,
        );
      }
    });
  }
  test('older snapshots do not opt in to a new DNS recipient', () {
    expect(
      ClientSettings.fromJson(null).parameters['network.dnsResolver'],
      isNull,
    );
  });
}
