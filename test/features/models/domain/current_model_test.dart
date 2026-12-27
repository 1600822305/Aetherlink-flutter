import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/models/domain/current_model.dart';
import 'package:aetherlink_flutter/shared/domain/api_key_config.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';

void main() {
  bool usable({
    String? modelKey,
    String? providerKey,
    String? baseUrl = 'https://api.example.com/v1',
    List<ApiKeyConfig>? pool,
    KeyManagementConfig? management,
  }) => hasUsableEndpoint(
    CurrentModel(
      provider: ModelProvider(
        id: 'p',
        name: 'P',
        avatar: 'P',
        color: '#000000',
        apiKey: providerKey,
        apiKeys: pool,
        keyManagement: management,
        baseUrl: baseUrl,
      ),
      model: Model(id: 'm', name: 'M', provider: 'p', apiKey: modelKey),
    ),
  );

  ApiKeyConfig key({String value = 'sk', bool isEnabled = true}) =>
      ApiKeyConfig(
        id: 'k',
        key: value,
        isEnabled: isEnabled,
        createdAt: 0,
        updatedAt: 0,
      );

  test('单个 Key 或启用中的多 Key 池都算可用', () {
    expect(usable(), isFalse);
    expect(usable(modelKey: 'sk'), isTrue);
    expect(usable(providerKey: 'sk'), isTrue);
    expect(usable(providerKey: '  '), isFalse);
    expect(usable(pool: [key()]), isTrue);
    expect(usable(pool: [key(isEnabled: false)]), isFalse);
    expect(usable(pool: [key(value: '')]), isFalse);
    expect(
      usable(
        pool: [key()],
        management: const KeyManagementConfig(enabled: false),
      ),
      isFalse,
    );
  });

  test('本机和局域网接口不需要 Key', () {
    for (final url in [
      'http://localhost:11434',
      'http://127.0.0.1:1234/v1',
      'http://[::1]:11434',
      '192.168.1.20:11434',
      'http://10.0.2.2:11434',
      'http://172.16.0.5:8080',
      'http://nas.local:11434',
    ]) {
      expect(usable(baseUrl: url), isTrue, reason: url);
    }
    for (final url in [
      null,
      '',
      'https://10.example.com',
      'http://172.32.0.5',
      'https://localhost.example.com',
    ]) {
      expect(usable(baseUrl: url), isFalse, reason: '$url');
    }
  });
}
