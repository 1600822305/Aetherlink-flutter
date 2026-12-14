import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// 网页加载失败 / 进程崩溃的提示页。
class PageErrorView extends StatelessWidget {
  const PageErrorView({
    super.key,
    required this.message,
    required this.isTlsError,
    this.host,
    this.retryLabel = '重新加载',
    this.onRetry,
    this.onTryHttp,
  });

  final String message;

  /// 证书 / TLS 错误换成盾牌图标，与断网区分开。
  final bool isTlsError;
  final String? host;
  final String retryLabel;
  final VoidCallback? onRetry;

  /// 提供"尝试 HTTP（不安全）"入口；只在有 [onRetry] 时显示。
  final VoidCallback? onTryHttp;

  @override
  Widget build(BuildContext context) {
    final retry = onRetry;
    final tryHttp = onTryHttp;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isTlsError ? LucideIcons.shieldAlert : LucideIcons.cloudOff,
              size: 40,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (host != null)
              Text(host!, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (retry != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: retry, child: Text(retryLabel)),
              if (tryHttp != null)
                TextButton(
                  onPressed: tryHttp,
                  child: const Text('尝试 HTTP（不安全）'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
