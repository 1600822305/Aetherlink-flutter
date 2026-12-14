import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/controls/browser_pill_button.dart';
import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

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
    final p = BrowserPalette.of(context);
    final retry = onRetry;
    final tryHttp = onTryHttp;
    return ColoredBox(
      color: p.card,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isTlsError ? LucideIcons.shieldAlert : LucideIcons.cloudOff,
                size: 44,
                color: p.textMuted,
              ),
              const SizedBox(height: 14),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
              if (host != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    host!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.textMuted),
                  ),
                ),
              if (retry != null) ...[
                const SizedBox(height: 20),
                BrowserPillButton(
                  label: retryLabel,
                  height: 42,
                  onPressed: retry,
                ),
                if (tryHttp != null)
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: p.textSecondary,
                    ),
                    onPressed: tryHttp,
                    child: const Text('尝试 HTTP（不安全）'),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
