import 'package:aetherlink_flutter/features/browser/domain/entities/user_tab_snapshot.dart';

/// 用户标签持久化端口。
///
/// 读取失败返回 [UserTabSnapshot.empty]，浏览器照常以空标签启动；写入按调用
/// 顺序串行执行，失败静默——标签恢复是锦上添花，不能阻塞浏览。
abstract interface class UserTabRepository {
  Future<UserTabSnapshot> load();

  Future<void> save(UserTabSnapshot snapshot);
}
