import 'package:aetherlink_flutter/features/browser/application/browser_address_controller.dart';

bool _isBlank(String? url) =>
    url == null || url.isEmpty || url == 'about:blank';

/// 去掉 `www.` 的主机名；空白页返回空串。用于标签标题、地址胶囊和错误页。
String browserHostOf(String? url) {
  if (_isBlank(url)) return '';
  final host = Uri.tryParse(url!)?.host ?? '';
  return host.startsWith('www.') ? host.substring(4) : host;
}

/// 地址胶囊未编辑时的显示：搜索结果页显示搜索词，其余显示域名。
String browserDisplayOf(String? url) {
  if (_isBlank(url)) return '';
  final uri = Uri.tryParse(url!);
  if (uri == null) return url;
  final query = BrowserAddressController.searchText(uri);
  if (query != null && query.isNotEmpty) return query;
  return browserHostOf(url);
}

/// 资料库列表用的原始主机名：保留 `www.`，解析不了时原样返回。
String browserRawHostOf(String url) => Uri.tryParse(url)?.host ?? url;
