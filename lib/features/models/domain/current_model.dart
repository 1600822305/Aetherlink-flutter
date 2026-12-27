import 'package:aetherlink_flutter/shared/domain/api_key_manager.dart';
import 'package:aetherlink_flutter/shared/domain/model.dart';
import 'package:aetherlink_flutter/shared/domain/model_provider.dart';

/// The app-level "current chat model": the [model] the composer sends to,
/// together with the [provider] that holds its endpoint config (apiKey /
/// baseUrl / providerType / extra headers / body).
///
/// Pure Dart (boundary Rule 2) so both `chat` and `settings` can depend on it
/// across features through `models`' `domain` layer.
class CurrentModel {
  const CurrentModel({required this.provider, required this.model});

  final ModelProvider provider;
  final Model model;
}

/// The single app-level current model: the first model flagged
/// [Model.isDefault] scanning providers in their user-defined order, or `null`
/// when none is selected (a fresh install, or every provider empty).
///
/// Reusing `isDefault` as the app-wide selection keeps the choice persisted by
/// the existing provider store — no extra table or dependency. Selecting a
/// model is therefore "clear `isDefault` everywhere, set it on the chosen one"
/// (see [providersWithCurrentModel]).
CurrentModel? findCurrentModel(List<ModelProvider> providers) {
  for (final provider in providers) {
    for (final model in provider.models) {
      if (model.isDefault ?? false) {
        return CurrentModel(provider: provider, model: model);
      }
    }
  }
  return null;
}

/// Finds a model by id or display name (case-insensitive) scanning providers
/// in user-defined order, or `null` when no configured model matches. Used by
/// subagent profiles that pin a specific `model:` in their frontmatter.
CurrentModel? findModelNamed(List<ModelProvider> providers, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return null;
  for (final provider in providers) {
    for (final model in provider.models) {
      if (model.id.toLowerCase() == q || model.name.toLowerCase() == q) {
        return CurrentModel(provider: provider, model: model);
      }
    }
  }
  return null;
}

/// The providers list with the app-level current model set to ([providerId],
/// [modelId]): `isDefault` is cleared on every other model and set on the
/// chosen one. Providers whose models are unchanged are returned as-is, so a
/// caller can persist only what actually changed.
List<ModelProvider> providersWithCurrentModel(
  List<ModelProvider> providers, {
  required String providerId,
  required String modelId,
}) {
  return [
    for (final provider in providers)
      provider.copyWith(
        models: [
          for (final model in provider.models)
            model.copyWith(
              isDefault: provider.id == providerId && model.id == modelId,
            ),
        ],
      ),
  ];
}

/// The [Model] to send with: the chosen model enriched with the provider's
/// endpoint config where the model does not override it. The provider's
/// `apiKey` / `baseUrl` / `providerType` fill in for an empty model value, and
/// the provider's extra headers / body are exposed via
/// [providerExtraHeaders] / [providerExtraBody] for callers building a request.
///
/// With a multi-key pool the provider-level key is strategy-selected from the
/// pool ([ApiKeyManager]), so every flow resolving through here — translate,
/// title/suggestions, multi-model, OCR, memory, notes… — load-balances across
/// the pool instead of requiring the single provider key. The chat send path
/// additionally re-selects per failover attempt in `_streamInto`.
Model effectiveModelFor(CurrentModel current) {
  final model = current.model;
  final provider = current.provider;
  return model.copyWith(
    apiKey: _firstNonEmpty(model.apiKey, _providerApiKey(provider)),
    baseUrl: _firstNonEmpty(model.baseUrl, provider.baseUrl),
    providerType: model.providerType ?? provider.providerType,
    providerExtraHeaders: provider.extraHeaders,
    providerExtraBody: provider.extraBody,
  );
}

/// 能不能直接拿 [current] 发请求：模型或供应商填了 Key、启用中的多 Key 池里有
/// Key，或者接口在本机 / 局域网（Ollama、LM Studio 等默认不校验 Key）。
bool hasUsableEndpoint(CurrentModel current) {
  final model = current.model;
  final provider = current.provider;
  bool filled(String? value) => value != null && value.trim().isNotEmpty;
  if (filled(model.apiKey) || filled(provider.apiKey)) return true;
  final pool = provider.apiKeys;
  if ((provider.keyManagement?.enabled ?? true) &&
      pool != null &&
      pool.any((key) => key.isEnabled && filled(key.key))) {
    return true;
  }
  return _isLocalEndpoint(_firstNonEmpty(model.baseUrl, provider.baseUrl));
}

final RegExp _localHost = RegExp(
  r'^(?:localhost|::1|.+\.local|(?:127|10)(?:\.\d{1,3}){3}|'
  r'192\.168(?:\.\d{1,3}){2}|172\.(?:1[6-9]|2\d|3[01])(?:\.\d{1,3}){2})$',
  caseSensitive: false,
);

bool _isLocalEndpoint(String? baseUrl) {
  final url = baseUrl?.trim() ?? '';
  if (url.isEmpty) return false;
  final uri = Uri.tryParse(url.contains('://') ? url : 'http://$url');
  return uri != null && _localHost.hasMatch(uri.host);
}

/// The provider-level key: a usable pool key under the configured strategy
/// when a multi-key pool exists, else the provider's single [ModelProvider.apiKey].
String? _providerApiKey(ModelProvider provider) {
  final pool = provider.apiKeys;
  final poolEnabled = provider.keyManagement?.enabled ?? true;
  if (poolEnabled && pool != null && pool.isNotEmpty) {
    final selected = ApiKeyManager.instance.selectApiKey(
      pool,
      provider.keyManagement?.strategy ?? 'round_robin',
      config: provider.keyManagement,
    );
    if (selected != null) return selected.key;
  }
  return provider.apiKey;
}

String? _firstNonEmpty(String? a, String? b) {
  if (a != null && a.isNotEmpty) return a;
  if (b != null && b.isNotEmpty) return b;
  return a ?? b;
}
