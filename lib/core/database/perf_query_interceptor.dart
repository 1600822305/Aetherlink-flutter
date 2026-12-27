import 'package:aetherlink_perf/aetherlink_perf.dart';
import 'package:drift/drift.dart';

/// 把每条语句的耗时报给性能监控。监控没开时原样放行；只上报语句本身，不带
/// 参数，报告里不会出现聊天内容。
class PerfQueryInterceptor extends QueryInterceptor {
  PerfMonitor get _monitor => PerfMonitor.instance;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _monitor.traceQuery(
    statement,
    () => executor.runSelect(statement, args),
    rows: (result) => result.length,
  );

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) =>
      _monitor.traceQuery(statement, () => executor.runInsert(statement, args));

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) =>
      _monitor.traceQuery(statement, () => executor.runUpdate(statement, args));

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) =>
      _monitor.traceQuery(statement, () => executor.runDelete(statement, args));

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) =>
      _monitor.traceQuery(statement, () => executor.runCustom(statement, args));

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) => _monitor.traceQuery(
    '批量写入：${statements.statements.firstOrNull ?? ''}',
    () => executor.runBatched(statements),
  );
}
