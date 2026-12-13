import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../session/browser_session.dart';

/// 人机共驾用的可见 WebView（升级设计 §2.4 M4d）：把会话的 headless
/// WebView 转为可见渲染——用户看到并操作的就是 agent 正在用的**同一个**
/// 原生 WebView（同页面、同登录态、同 JS 状态）。keepAlive 保证退出
/// 共驾页后原生 WebView 不销毁，agent 工具继续可用。
class CoDriveWebView extends StatefulWidget {
  const CoDriveWebView({
    super.key,
    required this.session,
    this.onUrlChanged,
    this.onProgress,
    this.onTitleChanged,
    this.onNavigationChanged,
    this.onScroll,
    this.onPreviewTap,
    this.onNavigationBlocked,
    this.isUserControlled = false,
  });

  /// 要可见化的会话（必须是 headless 实现）。
  final HeadlessBrowserSession session;

  final ValueChanged<String>? onUrlChanged;

  /// 加载进度 0~1（地址栏进度条用）。
  final ValueChanged<double>? onProgress;

  /// 页面标题变化。
  final ValueChanged<String?>? onTitleChanged;
  final VoidCallback? onNavigationChanged;
  final ValueChanged<int>? onScroll;
  final VoidCallback? onPreviewTap;
  final ValueChanged<String>? onNavigationBlocked;
  final bool isUserControlled;

  @override
  State<CoDriveWebView> createState() => _CoDriveWebViewState();
}

class _CoDriveWebViewState extends State<CoDriveWebView> {
  final _owner = Object();
  double _scrollDelta = 0;
  bool _scrollPending = false;

  // 旁观层只转发滚动距离，不把触摸、点击或键盘事件送进网页。
  Future<void> _scrollPreview(double delta) async {
    final scale = defaultTargetPlatform == TargetPlatform.android
        ? View.of(context).devicePixelRatio
        : 1.0;
    _scrollDelta += delta * scale;
    if (_scrollPending) return;
    _scrollPending = true;
    try {
      while (mounted && !widget.isUserControlled && _scrollDelta.abs() >= 1) {
        final dy = _scrollDelta.truncate();
        _scrollDelta -= dy;
        await widget.session.scrollPreview(dy);
      }
    } catch (_) {
      // 标签可能已在一次原生滚动期间关闭。
    } finally {
      _scrollPending = false;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.session.mountVisible(_owner);
  }

  @override
  void dispose() {
    widget.session.detachVisible(_owner);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final view = InAppWebView(
      // 首次：接管 headless 实例；之后：headlessWebView 为 null，
      // 由同一个 keepAlive 复挂原生 WebView。
      headlessWebView: session.headlessWebView,
      keepAlive: session.keepAlive,
      webViewEnvironment: session.environment,
      initialSettings: session.viewSettings,
      onWebViewCreated: session.attachVisible,
      // 与 headless 完全同一套回调：导航门控、SSRF 复检、对话框、
      // 新窗口、崩溃处理，转可见后都不能丢。
      onLoadStart: (controller, url) {
        final previous = session.lastUrl;
        session.handleLoadStart(controller, url);
        if (!mounted) return;
        widget.onProgress?.call(0);
        if (url != null && url.toString() != previous) {
          widget.onUrlChanged?.call(url.toString());
        }
      },
      onLoadStop: (controller, url) async {
        final previous = session.lastUrl;
        await session.handleLoadStop(controller, url);
        if (!mounted) return;
        if (url != null &&
            url.toString() == session.lastUrl &&
            session.lastUrl != previous) {
          widget.onUrlChanged?.call(url.toString());
        }
        widget.onProgress?.call(1);
        widget.onNavigationChanged?.call();
      },
      shouldOverrideUrlLoading: (_, action) => session.policeNavigation(
        action,
        onBlocked: (message) {
          if (mounted) widget.onNavigationBlocked?.call(message);
        },
      ),
      onCreateWindow: session.handleCreateWindow,
      onCloseWindow: session.handleCloseWindow,
      onDownloadStartRequest: session.handleDownload,
      onReceivedIcon: session.handleIcon,
      onReceivedError: session.handleLoadError,
      onReceivedServerTrustAuthRequest: session.handleTrustChallenge,
      onJsAlert: (c, r) async => mounted && widget.isUserControlled
          ? null
          : session.handleJsAlert(c, r),
      onJsConfirm: (c, r) async => mounted && widget.isUserControlled
          ? null
          : session.handleJsConfirm(c, r),
      onJsPrompt: (c, r) async => mounted && widget.isUserControlled
          ? null
          : session.handleJsPrompt(c, r),
      onRenderProcessGone: session.handleRenderProcessGone,
      onRenderProcessUnresponsive: session.handleRenderProcessUnresponsive,
      onWebContentProcessDidTerminate:
          session.handleWebContentProcessTerminated,
      onScrollChanged: (_, x, y) {
        if (mounted) widget.onScroll?.call(y);
      },
      onProgressChanged: (controller, progress) {
        if (mounted) widget.onProgress?.call(progress / 100.0);
      },
      onTitleChanged: (controller, title) {
        session.noteTitle(title);
        if (mounted) widget.onTitleChanged?.call(title);
      },
      onUpdateVisitedHistory: (controller, url, isReload) {
        final s = url?.toString();
        if (s == null) return;
        session.noteHistory(s);
        if (mounted) widget.onUrlChanged?.call(s);
      },
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: !widget.isUserControlled,
          child: IgnorePointer(ignoring: !widget.isUserControlled, child: view),
        ),
        if (!widget.isUserControlled)
          Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent) {
                unawaited(_scrollPreview(event.scrollDelta.dy));
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onPreviewTap,
              onVerticalDragUpdate: (details) =>
                  _scrollPreview(-details.delta.dy),
            ),
          ),
      ],
    );
  }
}
