/// 把一行参数文本切成参数列表：空白分隔，单/双引号包住的内容算一个参数
/// （引号本身去掉），所以 `--dir "C:\Program Files\x"` 是两个参数而不是三个。
/// 反斜杠不做转义，Windows 路径原样保留。
List<String> splitCommandLine(String input) {
  final args = <String>[];
  final current = StringBuffer();
  String? quote;
  var hasToken = false;
  for (final rune in input.runes) {
    final char = String.fromCharCode(rune);
    if (quote != null) {
      if (char == quote) {
        quote = null;
      } else {
        current.write(char);
      }
    } else if (char == '"' || char == "'") {
      quote = char;
      hasToken = true;
    } else if (char.trim().isEmpty) {
      if (hasToken) args.add(current.toString());
      current.clear();
      hasToken = false;
    } else {
      current.write(char);
      hasToken = true;
    }
  }
  if (hasToken) args.add(current.toString());
  return args;
}

/// [splitCommandLine] 的逆操作，供编辑框回显：含空白或为空的参数加引号。
String joinCommandLine(List<String> args) => args
    .map((arg) {
      if (arg.isNotEmpty && !arg.contains(RegExp(r'''[\s"']'''))) return arg;
      return arg.contains('"') ? "'$arg'" : '"$arg"';
    })
    .join(' ');

/// POSIX shell 单引号转义，值原样传给被拉起的程序。
String posixShellQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

/// 拼出经 POSIX shell 执行的命令行：参数逐个转义，命令本身保持原样以允许
/// `npx` 这类 PATH 查找。
String buildPosixCommandLine(String command, List<String> args) =>
    [command, ...args.map(posixShellQuote)].join(' ');
