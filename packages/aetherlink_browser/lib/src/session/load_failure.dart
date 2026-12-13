import 'package:flutter_inappwebview/flutter_inappwebview.dart';

enum BrowserLoadFailure {
  cleartext('系统不允许 HTTP 明文连接，请使用 HTTPS 地址'),
  certificate('网站证书无效或不受信任，已停止连接'),
  tls('无法建立安全连接，请检查网站的 HTTPS 配置'),
  dns('无法解析域名，请检查网址或 DNS 设置'),
  offline('网络连接已断开，请联网后重试'),
  timeout('连接网站超时，请稍后重试'),
  redirects('网页重定向次数过多，已停止加载'),
  connection('无法连接到网站，请检查网址和端口'),
  other('网页加载失败，请检查网址或网络连接');

  const BrowserLoadFailure(this.message);
  final String message;

  static BrowserLoadFailure classify(WebResourceError error) {
    final type = error.type;
    final code = error.description.toUpperCase();
    if (code.contains('CLEARTEXT_NOT_PERMITTED') ||
        type ==
            WebResourceErrorType
                .APP_TRANSPORT_SECURITY_REQUIRES_SECURE_CONNECTION) {
      return cleartext;
    }
    if (code.contains('ERR_CERT_') ||
        type == WebResourceErrorType.SERVER_CERTIFICATE_HAS_BAD_DATE ||
        type == WebResourceErrorType.SERVER_CERTIFICATE_HAS_UNKNOWN_ROOT ||
        type == WebResourceErrorType.SERVER_CERTIFICATE_NOT_YET_VALID ||
        type == WebResourceErrorType.SERVER_CERTIFICATE_UNTRUSTED) {
      return certificate;
    }
    if (type == WebResourceErrorType.FAILED_SSL_HANDSHAKE ||
        type == WebResourceErrorType.SECURE_CONNECTION_FAILED ||
        code.contains('ERR_SSL_')) {
      return tls;
    }
    if (type == WebResourceErrorType.NOT_CONNECTED_TO_INTERNET ||
        type == WebResourceErrorType.NETWORK_CONNECTION_LOST ||
        code.contains('INTERNET_DISCONNECTED')) {
      return offline;
    }
    if (type == WebResourceErrorType.HOST_LOOKUP ||
        code.contains('NAME_NOT_RESOLVED')) {
      return dns;
    }
    if (type == WebResourceErrorType.TIMEOUT || code.contains('TIMED_OUT')) {
      return timeout;
    }
    if (type == WebResourceErrorType.TOO_MANY_REDIRECTS ||
        code.contains('TOO_MANY_REDIRECTS')) {
      return redirects;
    }
    if (type == WebResourceErrorType.CANNOT_CONNECT_TO_HOST ||
        code.contains('CONNECTION_REFUSED')) {
      return connection;
    }
    return other;
  }
}
