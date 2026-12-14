/// 两句「小寄语」：给榜单里的歌、给排行榜里的人。
///
/// 两条约束：
/// 1. 同一屏里**每一条都不一样** —— 选句按行号走，行号不同就不会撞同一句；
/// 2. 文案里带上歌名 / 昵称，即使行号绕回同一模板，整句仍然各不相同，
///    而且看着像是专门为它写的。
library;

const List<String> _songLines = <String>[
  '《{t}》已经 {n} 次了，闭着眼都知道下一句往哪走。',
  '{t} 被你点开 {n} 次，像不用常联系也不会走远的朋友。',
  '{n} 次按下播放，每次都是同一个念头：想再听一遍。',
  '《{t}》是你歌单里那个「不用挑」的答案。',
  '{n} 次了。有些歌不是爱听，是习惯了它在。',
  '这首 {t}，大概见过你很多个不想说话的时刻。',
  '听 {n} 次还不腻，说明它确实长在了你的审美上。',
  '{t} 一响，前奏就把人带回某个具体的下午。',
  '《{t}》里那句词，你应该是真的听进去了。',
  '{n} 次播放，副歌一次都没跳过去吧。',
  '把 {t} 听成背景音，是喜欢它最踏实的样子。',
  '这首的鼓点一出来，你就知道该跟着晃了。',
  '《{t}》像旧外套，不新，但每次穿都合适。',
  '{n} 次。它可能不在你的最爱里，但一直在手边。',
  '难过的时候点它，好起来的时候也点它。',
  '这首 {t}，替你说过不少没说出口的话。',
];

const List<String> _rankLines = <String>[
  '「{k}」的耳机，今天几乎没摘下来过。',
  '「{k}」把音乐当成了空气，安静但一直在。',
  '「{k}」听得安静，排名却很响。',
  '「{k}」的歌单里，应该没有一首是随便放的。',
  '「{k}」上线很勤，像是把旋律当成了日常。',
  '「{k}」这一整天，背景音一直没停。',
  '「{k}」的听歌姿势：音量不大，时间很长。',
  '「{k}」大概是在通勤路上把时间听没的。',
  '「{k}」听得多，话不多，榜上见。',
  '「{k}」的歌单很长，耐心也很长。',
  '「{k}」今天的心情，多半写在歌里了。',
  '「{k}」把一天拆成一首一首地过。',
  '「{k}」不太挑，但一直在听。',
  '「{k}」的耳朵，比嘴更诚实。',
  '「{k}」这个名字，最近出现得很稳定。',
  '「{k}」听歌像是在给自己留一小块安静。',
];

/// 榜单里一首歌的寄语。[index] 是行号（从 0 开始），用来错开文案。
String songWhisper({
  required int index,
  required String title,
  required int count,
  String artist = '',
}) {
  final t = title.trim().isEmpty ? '这首歌' : title.trim();
  final n = count <= 0 ? 1 : count;
  final line = _songLines[index.abs() % _songLines.length];
  return line.replaceAll('{t}', t).replaceAll('{n}', '$n');
}

/// 排行榜里一个人的寄语（只给第 4 名往后用）。
String rankWhisper({
  required int index,
  required String nick,
  int sec = 0,
}) {
  final k = nick.trim().isEmpty ? '这位听众' : nick.trim();
  final line = _rankLines[index.abs() % _rankLines.length];
  return line.replaceAll('{k}', k);
}
