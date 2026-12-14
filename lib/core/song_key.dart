/// 一首歌的「去重键」：同名同歌手视为同一首，跟来自哪个平台无关。
///
/// 为什么要它：QQ、酷狗、网易云、汽水 都有同一首歌，`uid` 是 `source:id`，
/// 四个平台就是四个 id。听歌榜单按 uid 统计会出现「同一个歌名连着好几行、
/// 每行几次」的观感（截图里就是这样），次数也被拆散。改成按标题 + 歌手
/// 归并后，同一首只留一行、次数累加。
///
/// 归一化的尺度很克制：
/// - 小写、去掉所有空白；
/// - 全角括号 / 顿号 / 逗号统一成半角；
/// - 去掉歌名里的 `feat.` 尾巴与歌手串里的 `&`/`、`/`/` 分隔符差异；
/// - **保留括号内容**：`(DJ版)`、`(Live)`、`(女声版)` 是不同编曲，合并会把
///   两个版本算成一首，宁可留着分开。
String songKeyOf(String title, String artist) {
  return '${_normTitle(title)}|${_normArtist(artist)}';
}

String _normTitle(String raw) {
  var s = raw.toLowerCase().trim();
  // 全角 → 半角
  s = s
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll('【', '[')
      .replaceAll('】', ']')
      .replaceAll('　', ' ');
  // `(feat. xxx)` / `feat.xxx` 这类合作署名不参与去重
  s = s.replaceAll(RegExp(r'[\(\[\-]?\s*feat\.?\s*[^\)\]]*[\)\]]?$'), '');
  s = s.replaceAll(RegExp(r'\s+'), '');
  // 结尾的装饰性符号（"歌名 -" / "歌名、"）
  s = s.replaceAll(RegExp(r'[\-–—_·,，、\.。~\s]+$'), '');
  return s;
}

String _normArtist(String raw) {
  var s = raw.toLowerCase().trim();
  s = s
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll('　', ' ');
  // 多歌手的分隔符写法五花八门：`/` `、` `&` `,` `feat.` 都按同一套拆
  s = s.replaceAll(RegExp(r'\s*(/|、|&|,|，|\+|feat\.|ft\.)\s*'), '/');
  final parts = s
      .split('/')
      .map((e) => e.replaceAll(RegExp(r'\s+'), ''))
      .where((e) => e.isNotEmpty)
      .toList()
    ..sort(); // 顺序不影响「是不是同一批人」
  return parts.join('/');
}
