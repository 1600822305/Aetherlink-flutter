// 「新建 SSH 工作区」 / 「编辑 SSH 连接」 form. Collects connection details, runs a
// one-shot probe (测试连接) that captures the host key for TOFU, then on
// confirmation persists the SshConnection profile + its secret (separate
// plaintext KV, excluded from backup — 设计文档 §5.2).
//
// Three flows share this page:
//   · 新建 (editConnection == null): create a fresh connection + workspace.
//   · 复用已有连接: tap an existing profile, pick a root → open a workspace that
//     references it (no new connection/credential — 设计文档 §5.1 方案 C 的复用).
//   · 编辑 (editConnection != null): 管理页「重新授权」rebinds an existing profile's
//     host/credential; saves through and invalidates the pooled transport.
//
// dartssh2 is never imported here: the probe goes through the application-layer
// pool, which returns the neutral domain [SshProbeResult].
//
// This is a full-screen route (was a bottom sheet): the form is long and
// keyboard-heavy, so it owns its own navigation entry and uses its own ref. An
// edit pops with `true` so the caller (管理页) can refresh its health badges.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/settings/presentation/widgets/model_settings_widgets.dart';
import 'package:aetherlink_flutter/features/workspace/application/ssh_connection_pool.dart';
import 'package:aetherlink_flutter/features/workspace/application/ssh_connection_store.dart';
import 'package:aetherlink_flutter/features/workspace/application/ssh_credential_store.dart';
import 'package:aetherlink_flutter/features/workspace/application/ssh_workspace_setup.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_store.dart';
import 'package:aetherlink_flutter/features/workspace/domain/ssh_connection.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/file_ops/setup_page_widgets.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// The SSH connection form page. Pass [editConnection] to edit an existing
/// profile (管理页「重新授权」); leave it null to create a new connection / reuse
/// an existing one. Pops with `true` when an edit was saved.
class SshConnectionFormPage extends ConsumerStatefulWidget {
  const SshConnectionFormPage({super.key, this.editConnection});

  /// Non-null = edit an existing profile instead of creating a new one.
  final SshConnection? editConnection;

  @override
  ConsumerState<SshConnectionFormPage> createState() =>
      _SshConnectionFormPageState();
}

class _SshConnectionFormPageState extends ConsumerState<SshConnectionFormPage> {
  final _label = TextEditingController();
  final _host = TextEditingController();
  final _port = TextEditingController(text: '22');
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _privateKey = TextEditingController();
  final _passphrase = TextEditingController();
  final _root = TextEditingController(text: '.');

  SshAuthType _authType = SshAuthType.password;
  bool _busy = false;
  bool _showPassword = false;
  bool _showPassphrase = false;

  bool get _isEdit => widget.editConnection != null;

  @override
  void initState() {
    super.initState();
    final conn = widget.editConnection;
    if (conn == null) _cleanupDuplicates();
    if (conn != null) {
      _label.text = conn.label;
      _host.text = conn.host;
      _port.text = conn.port.toString();
      _username.text = conn.username;
      _authType = conn.authType;
      _loadCredential(conn.credentialKeyId);
    }
  }

  // 一次性合并存量重复连接（同 endpoint 多条档案），避免「复用已有连接」
  // 列表被历史重复条目污染。
  Future<void> _cleanupDuplicates() async {
    await ref.read(sshConnectionStoreProvider.future);
    await ref.read(workspaceStoreProvider.future);
    await dedupeSshConnections(
      connections: ref.read(sshConnectionStoreProvider.notifier),
      credentials: ref.read(sshCredentialStoreProvider.notifier),
      workspaces: ref.read(workspaceStoreProvider.notifier),
    );
  }

  // Prefill the secret fields from the credential KV so an edit can keep the
  // existing password / key without re-typing it.
  Future<void> _loadCredential(String credentialKeyId) async {
    final cred = await ref
        .read(sshCredentialStoreProvider.notifier)
        .read(credentialKeyId);
    if (!mounted || cred == null) return;
    setState(() {
      if (cred.password != null) _password.text = cred.password!;
      if (cred.privateKeyPem != null) _privateKey.text = cred.privateKeyPem!;
      if (cred.passphrase != null) _passphrase.text = cred.passphrase!;
    });
  }

  @override
  void dispose() {
    for (final c in [
      _label,
      _host,
      _port,
      _username,
      _password,
      _privateKey,
      _passphrase,
      _root,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    AppToast.info(context, message);
  }

  String? _validate() {
    if (_host.text.trim().isEmpty) return '请填写主机';
    if (_username.text.trim().isEmpty) return '请填写用户名';
    if (!_isEdit && _root.text.trim().isEmpty) return '请填写远端起始路径';
    if (_authType == SshAuthType.password && _password.text.isEmpty) {
      return '请填写密码';
    }
    if (_authType == SshAuthType.privateKey &&
        _privateKey.text.trim().isEmpty) {
      return '请粘贴私钥 (PEM)';
    }
    return null;
  }

  SshConnectParams _params({String? expectedFingerprint}) => SshConnectParams(
    host: _host.text.trim(),
    port: int.tryParse(_port.text.trim()) ?? 22,
    username: _username.text.trim(),
    authType: _authType,
    password: _authType == SshAuthType.password ? _password.text : null,
    privateKeyPem: _authType == SshAuthType.privateKey
        ? _privateKey.text
        : null,
    passphrase:
        _authType == SshAuthType.privateKey && _passphrase.text.isNotEmpty
        ? _passphrase.text
        : null,
    expectedFingerprint: expectedFingerprint,
  );

  Future<void> _testAndConnect() async {
    final error = _validate();
    if (error != null) {
      _snack(error);
      return;
    }
    setState(() => _busy = true);
    final root = _root.text.trim();
    try {
      final result = await ref
          .read(sshBackendPoolProvider)
          .probe(_params(), rootToStat: root);
      if (!mounted) return;
      if (!result.ok) {
        _snack('连接失败 · ${result.error ?? '未知错误'}');
        return;
      }
      // TOFU: show the host key fingerprint for the user to trust on first use.
      final fingerprint = result.fingerprint;
      if (fingerprint != null) {
        final trusted = await _confirmHostKey(fingerprint);
        if (!trusted || !mounted) return;
      }
      await _persistAndOpen(root: root, fingerprint: fingerprint);
    } catch (e) {
      _snack('连接失败 · $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmHostKey(String fingerprint) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认主机指纹'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('首次连接该主机，请核对其密钥指纹后再信任：'),
            const SizedBox(height: 8),
            SelectableText(
              fingerprint,
              style: const TextStyle(fontFamily: 'monospace'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('信任并保存'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _persistAndOpen({
    required String root,
    required String? fingerprint,
  }) async {
    final label = _label.text.trim().isEmpty
        ? '${_username.text.trim()}@${_host.text.trim()}'
        : _label.text.trim();

    final connection = await persistSshConnection(
      connections: ref.read(sshConnectionStoreProvider.notifier),
      credentials: ref.read(sshCredentialStoreProvider.notifier),
      label: label,
      params: _params(expectedFingerprint: fingerprint),
      fingerprint: fingerprint,
    );
    // 同 endpoint 复用时凭据可能已更新，丢掉连接池里的旧通道。
    await ref.read(sshBackendPoolProvider).invalidate(connection.id);

    await _openWorkspaceFor(connection, root: root);
  }

  // ── 编辑已有连接（管理页「重新授权」）─────────────────────────────────────
  Future<void> _testAndSave() async {
    final error = _validate();
    if (error != null) {
      _snack(error);
      return;
    }
    final conn = widget.editConnection!;
    setState(() => _busy = true);
    try {
      final result = await ref.read(sshBackendPoolProvider).probe(_params());
      if (!mounted) return;
      if (!result.ok) {
        _snack('连接失败 · ${result.error ?? '未知错误'}');
        return;
      }
      // Re-confirm via TOFU only when the host key is new or has changed
      // (changed key on an edited host could be a MITM — make the user look).
      final fingerprint = result.fingerprint;
      if (fingerprint != null && fingerprint != conn.hostKeyFingerprint) {
        final trusted = await _confirmHostKey(fingerprint);
        if (!trusted || !mounted) return;
      }
      await _saveEdit(
        conn,
        fingerprint: fingerprint ?? conn.hostKeyFingerprint,
      );
    } catch (e) {
      _snack('连接失败 · $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveEdit(
    SshConnection conn, {
    required String? fingerprint,
  }) async {
    final label = _label.text.trim().isEmpty
        ? '${_username.text.trim()}@${_host.text.trim()}'
        : _label.text.trim();
    await ref
        .read(sshConnectionStoreProvider.notifier)
        .save(
          conn.copyWith(
            label: label,
            host: _host.text.trim(),
            port: int.tryParse(_port.text.trim()) ?? 22,
            username: _username.text.trim(),
            authType: _authType,
            hostKeyFingerprint: fingerprint,
          ),
        );
    await ref
        .read(sshCredentialStoreProvider.notifier)
        .save(
          conn.credentialKeyId,
          SshCredential(
            password: _authType == SshAuthType.password ? _password.text : null,
            privateKeyPem: _authType == SshAuthType.privateKey
                ? _privateKey.text
                : null,
            passphrase:
                _authType == SshAuthType.privateKey &&
                    _passphrase.text.isNotEmpty
                ? _passphrase.text
                : null,
          ),
        );
    // Drop the pooled transport so the next access reconnects with the new
    // host/credential (设计文档 §4.1 connection 复用).
    await ref.read(sshBackendPoolProvider).invalidate(conn.id);
    if (mounted) context.pop(true);
  }

  // ── 复用已有连接 ─────────────────────────────────────────────────────────
  Future<void> _openWithExisting(SshConnection conn) async {
    final root = await _promptRoot();
    if (root == null || root.trim().isEmpty || !mounted) return;
    await _openWorkspaceFor(conn, root: root.trim());
  }

  Future<String?> _promptRoot() {
    final controller = TextEditingController(text: '.');
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('远端起始路径'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '如 /home/alice/project 或 .',
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('打开'),
          ),
        ],
      ),
    );
  }

  // Opens (or refreshes) a workspace pointing at [connection] rooted at [root]
  // and switches into it — shared by the create and reuse flows.
  Future<void> _openWorkspaceFor(
    SshConnection connection, {
    required String root,
  }) async {
    await openAndSwitchSshWorkspace(ref, connection, root: root);
    if (mounted) context.pop();
  }

  Widget _visibilityToggle(bool visible, VoidCallback onToggle) => IconButton(
    icon: Icon(visible ? LucideIcons.eyeOff : LucideIcons.eye, size: 18),
    onPressed: () => setState(onToggle),
  );

  @override
  Widget build(BuildContext context) {
    // 复用已有连接 (设计文档 §5.1 方案 C): only offered in the create flow.
    final existing = _isEdit
        ? const <SshConnection>[]
        : (ref.watch(sshConnectionStoreProvider).asData?.value ??
              const <SshConnection>[]);
    return Scaffold(
      appBar: ModelSettingsAppBar(title: _isEdit ? '编辑 SSH 连接' : '新建 SSH 工作区'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (existing.isNotEmpty) ...[
            const SetupSectionHeader('复用已有连接'),
            SetupRowCard(
              children: [
                for (final conn in existing)
                  SetupRow(
                    icon: LucideIcons.server,
                    title: conn.label,
                    subtitle: '${conn.username}@${conn.host}:${conn.port}',
                    onTap: _busy ? null : () => _openWithExisting(conn),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          SetupSectionHeader(existing.isEmpty ? '连接信息' : '或新建连接'),
          ModelSettingsCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ModelFormField(
                  label: '名称（可选）',
                  hint: '如 我的 VPS',
                  controller: _label,
                ),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: ModelFormField(
                        label: '主机',
                        hint: 'example.com',
                        controller: _host,
                        keyboardType: TextInputType.url,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ModelFormField(
                        label: '端口',
                        controller: _port,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                ModelFormField(
                  label: '用户名',
                  hint: '如 root',
                  controller: _username,
                ),
                if (!_isEdit) ...[
                  const SizedBox(height: 16),
                  ModelFormField(
                    label: '远端起始路径',
                    hint: '如 /home/alice/project',
                    helper: '连接后打开的目录，. 表示登录后的默认目录',
                    controller: _root,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          const SetupSectionHeader('身份认证'),
          ModelSettingsCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _AuthTypeSwitch(
                  value: _authType,
                  onChanged: (v) => setState(() => _authType = v),
                ),
                const SizedBox(height: 16),
                if (_authType == SshAuthType.password)
                  ModelFormField(
                    key: const ValueKey('password'),
                    label: '密码',
                    controller: _password,
                    obscureText: !_showPassword,
                    suffixIcon: _visibilityToggle(
                      _showPassword,
                      () => _showPassword = !_showPassword,
                    ),
                  )
                else ...[
                  ModelFormField(
                    key: const ValueKey('privateKey'),
                    label: '私钥（PEM）',
                    hint: '-----BEGIN OPENSSH PRIVATE KEY-----',
                    controller: _privateKey,
                    minLines: 3,
                    maxLines: 6,
                  ),
                  const SizedBox(height: 16),
                  ModelFormField(
                    label: '私钥口令（可选）',
                    controller: _passphrase,
                    obscureText: !_showPassphrase,
                    suffixIcon: _visibilityToggle(
                      _showPassphrase,
                      () => _showPassphrase = !_showPassphrase,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 24),
          SetupPrimaryButton(
            label: _isEdit ? '测试并保存' : '测试并连接',
            busy: _busy,
            onPressed: _isEdit ? _testAndSave : _testAndConnect,
          ),
        ],
      ),
    );
  }
}

/// 密码 / 私钥分段切换，样式与网络代理页的分段控件一致。
class _AuthTypeSwitch extends StatelessWidget {
  const _AuthTypeSwitch({required this.value, required this.onChanged});

  final SshAuthType value;
  final ValueChanged<SshAuthType> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: cs.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          for (final (type, label) in const [
            (SshAuthType.password, '密码'),
            (SshAuthType.privateKey, '私钥'),
          ])
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(type),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: type == value ? cs.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    boxShadow: type == value
                        ? const [
                            BoxShadow(
                              color: Color(0x1F000000),
                              blurRadius: 3,
                              offset: Offset(0, 1),
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      color: cs.onSurface,
                      fontWeight: type == value
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
