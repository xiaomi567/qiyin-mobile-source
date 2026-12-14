/// 123 云盘开放接口签名（`k` / `v` 两个 query 参数）。
///
/// 2024 年之后 123 的 `/b/api/*` 接口不再接受「裸请求」：每一次调用都必须带
/// 一对时间相关的签名参数，否则服务端直接回 401 / 一段 HTML —— 表现就是
/// 「登录态明明有效，但加载文件一直失败」。
///
/// 算法与网页端 `signPath` 一致（alist / openlist 的 123 驱动同款）：
///   1. 取东八区当前时间，格式化成 `yyyyMMddHHmm`，把每个数字按查表换成字母；
///   2. `k` = 这串字母的 CRC32；
///   3. `v` = `时间戳-随机数-CRC32(时间戳|随机数|path|web|3|k)`。
library;

import 'dart:math' as math;

/// 结果直接拼到 query 上：`?k=xxx&v=yyy`。
class Pan123Sign {
  Pan123Sign._();

  /// 数字 → 字母的置换表（网页端原样搬过来，只有前 10 位会被用到）。
  static const String _table = 'adefghlmyijnopkqrstubcvwsz';

  static final math.Random _random = math.Random();

  /// 2026 起下载类接口改成 android 端签名（platform:web 会被判 5113），
  /// 列目录仍然是 web；所以签名的 platform 必须跟请求头一致。
  static ({String k, String v}) of(String path, {String platform = 'web'}) {
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    final timestamp = '${now.millisecondsSinceEpoch ~/ 1000}';
    final stamp = '${now.year}'
        '${_two(now.month)}${_two(now.day)}'
        '${_two(now.hour)}${_two(now.minute)}';
    final mapped = StringBuffer();
    for (final ch in stamp.split('')) {
      final d = int.tryParse(ch) ?? 0;
      mapped.write(_table[d % _table.length]);
    }
    final k = '${crc32(mapped.toString().codeUnits)}';
    final random = '${(1e7 * _random.nextDouble()).round()}';
    final data = '$timestamp|$random|$path|$platform|3|$k';
    final v = '$timestamp-$random-${crc32(data.codeUnits)}';
    return (k: k, v: v);
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  /// 标准 CRC-32（IEEE，等价 Go 的 crc32.ChecksumIEEE / Python zlib.crc32）。
  static int crc32(List<int> bytes) {
    var crc = 0xFFFFFFFF;
    for (final b in bytes) {
      crc ^= b & 0xFF;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
      }
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }
}
