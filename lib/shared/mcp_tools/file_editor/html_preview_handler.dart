// `preview_html`：智能体视觉自检。在离屏沙箱 WebView 里渲染工作区里的
// HTML 文件（或内联 HTML），截图并收集控制台报错，截图以多模态消息随结果
// 注入上下文（智能体模式），让模型自己看到「写出来的页面长什么样」。

import 'dart:convert';
import 'dart:io';

import 'package:aetherlink_html_preview/aetherlink_html_preview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_support.dart';

/// 单次渲染接受的 HTML 上限：再大多半不是手写页面，且会拖慢离屏渲染。
const int kPreviewHtmlMaxChars = 2 * 1024 * 1024;

const int _kMaxReportedErrors = 20;
const int _kMaxReportedWarnings = 10;
const int _kMaxReportedLogs = 10;

const JsonEncoder _json = JsonEncoder.withIndent('  ');

Future<McpToolResult> previewHtml(Ref ref, Map<String, Object?> args) async {
  final path = optionalString(args, 'path');
  final inline = optionalString(args, 'html');
  if ((path == null) == (inline == null)) {
    throw const FileEditorError('path 与 html 必须且只能提供一个');
  }

  final String html;
  if (path != null) {
    final resolved = await resolvePathArg(ref, args, path);
    try {
      html = await resolved.backend.readFile(resolved.path);
    } catch (e) {
      throw FileEditorError('读取文件失败：$path（$e）');
    }
  } else {
    html = inline!;
  }
  if (html.length > kPreviewHtmlMaxChars) {
    throw const FileEditorError('HTML 过大（超过 2MB），无法渲染');
  }
  if (!isHtmlPreviewable('html', html)) {
    throw const FileEditorError('内容里没有任何 HTML 标签');
  }

  final width = (optionalInt(args, 'width') ?? 390).clamp(320, 1920);
  final fullPage = optionalBool(args, 'full_page', fallback: true);

  final HtmlSnapshot snap;
  try {
    snap = await renderHtmlSnapshot(html, width: width, fullPage: fullPage);
  } on HtmlSnapshotException catch (e) {
    throw FileEditorError(e.message);
  }

  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}/html_snapshots');
  await dir.create(recursive: true);
  final imagePath =
      '${dir.path}/${DateTime.now().microsecondsSinceEpoch}_w$width.jpg';
  await File(imagePath).writeAsBytes(snap.image);

  final report = summarizeSnapshotConsole(snap.console);
  return McpToolResult(
    _json.convert({
      'success': true,
      'data': {
        'source': path ?? 'inline',
        'width': snap.width,
        'height': snap.height,
        if (snap.loadTimedOut) 'loadTimedOut': true,
        ...report,
        'note':
            '截图（${snap.width}×${snap.height}）在智能体模式下以图片消息随本结果注入。'
            '控制台行号即源码行号。请对照检查：布局错位/溢出、文字遮挡或截断、'
            '大片空白、配色对比度、控制台报错。页面在断网沙箱里运行：fetch/XHR 被'
            '禁止，相对路径的 CSS/JS/图片不会加载（请内联或用 CDN）。'
            '发现问题修改后再次调用 preview_html 复查。',
      },
    }),
    imagePath: imagePath,
    imageMimeType: snap.mimeType,
  );
}

/// 把控制台条目压成给模型看的摘要：报错全列（有上限），警告/普通日志只列前几条。
Map<String, Object?> summarizeSnapshotConsole(List<HtmlConsoleEntry> entries) {
  String line(HtmlConsoleEntry e) =>
      e.count > 1 ? '${e.message} (×${e.count})' : e.message;
  final errors = [
    for (final e in entries)
      if (e.level == HtmlConsoleLevel.error) line(e),
  ];
  final warnings = [
    for (final e in entries)
      if (e.level == HtmlConsoleLevel.warning) line(e),
  ];
  final logs = [
    for (final e in entries)
      if (e.level != HtmlConsoleLevel.error &&
          e.level != HtmlConsoleLevel.warning)
        line(e),
  ];
  return {
    'errorCount': errors.length,
    'errors': errors.take(_kMaxReportedErrors).toList(),
    if (warnings.isNotEmpty) ...{
      'warningCount': warnings.length,
      'warnings': warnings.take(_kMaxReportedWarnings).toList(),
    },
    if (logs.isNotEmpty) ...{
      'logCount': logs.length,
      'logs': logs.take(_kMaxReportedLogs).toList(),
    },
  };
}
