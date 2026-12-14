import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/guazi_tone.dart';
import '../../services/account_service.dart';
import '../../services/listen_rank.dart';
import '../widgets/listen_whisper.dart';
import '../../services/listen_time.dart';

/// 听歌排行榜：日榜 / 周榜 / 月榜 / 总榜，按累计收听时长排名。
class ListenRankPage extends StatefulWidget {
  const ListenRankPage({super.key});

  @override
  State<ListenRankPage> createState() => _ListenRankPageState();
}

class _ListenRankPageState extends State<ListenRankPage> {
  static const _tabs = <(String, String)>[
    ('day', '日榜'),
    ('week', '周榜'),
    ('month', '月榜'),
    ('all', '总榜'),
  ];

  static const _notes = <String, String>{
    'day': '按今天的收听时长排名，每天 0 点重置。',
    'week': '按本周（周一起）的收听时长排名，下周一重置。',
    'month': '按本月的收听时长排名，每月 1 号重置。',
    'all': '注册以来的总收听时长，永不清零。',
  };

  /// 每个榜一句鼓励，换榜就换一句，别让人觉得这页只有冷数字。
  static const _cheers = <String, String>{
    'day': '今天的第一首歌，就是明天榜首的起点。',
    'week': '七天的循环播放，会变成周末的勋章。',
    'month': '这个月听过的歌，月末都会替你说话。',
    'all': '听得越久，你的故事就越长。',
  };

  String _period = 'day';

  @override
  void initState() {
    super.initState();
    ListenRankService.instance.fetch(_period);
    ListenTime.instance.flush();
  }

  void _switchTab(String p) {
    if (_period == p) return;
    setState(() => _period = p);
    ListenRankService.instance.fetch(p);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? GuaziTone.darkBg : GuaziTone.lightBg;
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded,
              color: dark ? Colors.white : const Color(0xFF1B1D21)),
        ),
        title: Text(
          '听歌排行榜',
          style: TextStyle(
            color: dark ? Colors.white : const Color(0xFF1B1D21),
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: AnimatedBuilder(
        animation: ListenRankService.instance,
        builder: (context, _) {
          final s = ListenRankService.instance;
          final rows = s.rowsOf(_period);
          return RefreshIndicator(
            color: const Color(0xFF3B7BFF),
            onRefresh: () async {
              await ListenTime.instance.flush();
              await s.fetch(_period);
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                  16, 4, 16, MediaQuery.paddingOf(context).bottom + 28),
              children: [
                _tabBar(dark),
                const SizedBox(height: 12),
                _noteCard(dark, rows.length, s.playersOf(_period)),
                const SizedBox(height: 14),
                if (rows.isEmpty)
                  _empty(dark)
                else ...[
                  _podium(dark, rows),
                  const SizedBox(height: 16),
                  if (rows.length > 3) _restList(dark, rows),
                  _cheerFooter(dark),
                ],
                if (AccountService.instance.loggedIn) _mineBar(dark),
              ],
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------------ 顶部

  Widget _tabBar(bool dark) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Row(
        children: [
          for (final t in _tabs)
            Expanded(
              child: GestureDetector(
                onTap: () => _switchTab(t.$1),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(11),
                    gradient: _period == t.$1
                        ? const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF3B7BFF), Color(0xFF6C7BFF)],
                          )
                        : null,
                  ),
                  child: Text(
                    t.$2,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: _period == t.$1
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: _period == t.$1
                          ? Colors.white
                          : (dark
                              ? Colors.white.withValues(alpha: 0.66)
                              : const Color(0xFF5A6270)),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _noteCard(bool dark, int shown, int players) {
    final colors = MiuixColors.of(context, dark);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
      decoration: BoxDecoration(
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(7),
                  color: const Color(0xFF3B7BFF).withValues(alpha: 0.12),
                ),
                child: const Icon(Icons.info_outline_rounded,
                    size: 14, color: Color(0xFF3B7BFF)),
              ),
              const SizedBox(width: 8),
              Text(
                '${_tabs.firstWhere((e) => e.$1 == _period).$2}说明',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: colors.title,
                ),
              ),
              const Spacer(),
              if (players > 0)
                Text(
                  '$players 人上榜',
                  style: TextStyle(fontSize: 11, color: colors.sub),
                ),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            _notes[_period] ?? '',
            style: TextStyle(fontSize: 12, height: 1.5, color: colors.sub),
          ),
          const SizedBox(height: 9),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: const Color(0xFF3B7BFF).withValues(alpha: dark ? 0.14 : 0.07),
            ),
            child: Row(
              children: [
                const Icon(Icons.auto_awesome_rounded,
                    size: 13, color: Color(0xFF3B7BFF)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _cheers[_period] ?? '',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                      color: dark
                          ? Colors.white.withValues(alpha: 0.86)
                          : const Color(0xFF2F4E8F),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- 前三领奖台

  Widget _podium(bool dark, List<ListenRankRow> rows) {
    final top3 = rows.take(3).toList();
    while (top3.length < 3) {
      top3.add(const ListenRankRow(
          rank: 0, nick: '', avatar: '', sec: 0, me: false));
    }
    // 视觉顺序：第二 左，第一 中，第三 右
    final order = <(int, ListenRankRow)>[(1, top3[1]), (0, top3[0]), (2, top3[2])];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final o in order)
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: o.$1 == 0 ? 0 : 20),
              child: o.$2.rank == 0
                  ? const SizedBox(height: 1)
                  : _podiumCard(dark, o.$2),
            ),
          ),
      ],
    );
  }

  Widget _podiumCard(bool dark, ListenRankRow r) {
    final style = _medalStyle(r.rank);
    final isChampion = r.rank == 1;
    final avatarSize = isChampion ? 66.0 : 54.0;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 5),
      padding: EdgeInsets.fromLTRB(8, isChampion ? 26 : 22, 8, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? [
                  Color.alphaBlend(
                      style.main.withValues(alpha: 0.16), GuaziTone.darkCard),
                  GuaziTone.darkCard,
                ]
              : [
                  Color.alphaBlend(
                      style.main.withValues(alpha: 0.13), Colors.white),
                  Colors.white,
                ],
        ),
        border: Border.all(
          color: style.main.withValues(alpha: isChampion ? 0.55 : 0.34),
          width: isChampion ? 1.4 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: style.main.withValues(alpha: dark ? 0.16 : 0.18),
            blurRadius: isChampion ? 18 : 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _avatar(dark, r, avatarSize, style),
              const SizedBox(height: 9),
              Text(
                r.nick.isEmpty ? '暂无' : r.nick,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: isChampion ? 13.5 : 12.5,
                  fontWeight: FontWeight.w700,
                  color: dark ? Colors.white : const Color(0xFF1B1D21),
                ),
              ),
              const SizedBox(height: 4),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  color: style.main.withValues(alpha: dark ? 0.22 : 0.14),
                ),
                child: Text(
                  r.durationText,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: style.deep,
                  ),
                ),
              ),
            ],
          ),
          // 奖牌压在头像上方
          Positioned(
            top: -22,
            left: 0,
            right: 0,
            child: Center(child: _medal(style, r.rank, isChampion)),
          ),
        ],
      ),
    );
  }

  Widget _avatar(bool dark, ListenRankRow r, double size, _Medal style) {
    final ring = style.main;
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [ring, ring.withValues(alpha: 0.45)],
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: dark ? GuaziTone.darkContainer : GuaziTone.lightContainer,
        ),
        clipBehavior: Clip.antiAlias,
        child: r.avatarUrl.isEmpty
            ? Icon(Icons.person_rounded,
                size: size * 0.46,
                color: dark
                    ? Colors.white.withValues(alpha: 0.6)
                    : const Color(0xFF9AA3B2))
            : Image.network(
                r.avatarUrl,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Icon(Icons.person_rounded,
                    size: size * 0.46,
                    color: dark
                        ? Colors.white.withValues(alpha: 0.6)
                        : const Color(0xFF9AA3B2)),
              ),
      ),
    );
  }

  Widget _medal(_Medal style, int rank, bool big) {
    final d = big ? 30.0 : 26.0;
    return Container(
      width: d,
      height: d,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [style.light, style.main, style.deep],
        ),
        boxShadow: [
          BoxShadow(
            color: style.main.withValues(alpha: 0.45),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
        border: Border.all(color: Colors.white.withValues(alpha: 0.55), width: 1.2),
      ),
      child: Text(
        '$rank',
        style: TextStyle(
          fontSize: big ? 15 : 13,
          fontWeight: FontWeight.w900,
          color: Colors.white,
          shadows: const [Shadow(color: Color(0x33000000), blurRadius: 2)],
        ),
      ),
    );
  }

  // --------------------------------------------------------------- 4 名起

  Widget _restList(bool dark, List<ListenRankRow> rows) {
    return Container(
      decoration: BoxDecoration(
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Column(
        children: [
          for (var i = 3; i < rows.length; i++) ...[
            _restRow(dark, rows[i]),
            if (i != rows.length - 1)
              Divider(
                height: 1,
                thickness: 1,
                indent: 62,
                color: GuaziTone.line(Theme.of(context).brightness),
              ),
          ],
        ],
      ),
    );
  }

  /// 点昵称下方的小字 → 弹层看完整寄语。
  ///
  /// 列表里只留一行（窄屏必然截断），点开才看全句；顺带把名次、昵称、时长
  /// 放在上面，用户不会失去「这是谁」的上下文。
  Future<void> _showWhisper(BuildContext context, ListenRankRow r) async {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = MiuixColors.of(context, dark);
    final nick = r.nick.isEmpty ? '匿名用户' : r.nick;
    final text = rankWhisper(index: r.rank, nick: nick, sec: r.sec);
    HapticFeedback.selectionClick();
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.34),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 40),
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
            border: Border.all(color: GuaziTone.line(Theme.of(ctx).brightness)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 7, vertical: 2.5),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: const Color(0xFF3B7BFF).withValues(alpha: 0.12),
                    ),
                    child: Text(
                      '第 ${r.rank} 名',
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF3B7BFF),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      nick,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.sub,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    r.durationText,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: colors.sub.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.format_quote_rounded,
                    size: 16,
                    color: const Color(0xFFFF7A59).withValues(alpha: 0.8),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: 14.5,
                        height: 1.65,
                        color: colors.title,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    '知道了',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF3B7BFF),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _restRow(bool dark, ListenRankRow r) {
    final colors = MiuixColors.of(context, dark);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 14, 11),
      decoration: r.me
          ? BoxDecoration(
              color: const Color(0xFF3B7BFF).withValues(alpha: dark ? 0.12 : 0.06),
              borderRadius: BorderRadius.circular(16),
            )
          : null,
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Text(
              '${r.rank}',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: r.rank <= 10
                    ? const Color(0xFF3B7BFF)
                    : colors.sub,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Container(
            width: 38,
            height: 38,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dark ? GuaziTone.darkContainer : GuaziTone.lightContainer,
            ),
            child: r.avatarUrl.isEmpty
                ? Icon(Icons.person_rounded,
                    size: 20, color: colors.sub)
                : Image.network(
                    r.avatarUrl,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Icon(Icons.person_rounded,
                        size: 20, color: colors.sub),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        r.nick.isEmpty ? '匿名用户' : r.nick,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: colors.title,
                        ),
                      ),
                    ),
                    if (r.me) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: const Color(0xFF3B7BFF),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '我',
                          style: TextStyle(
                              fontSize: 9.5,
                              color: Colors.white,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                // 第 4 名往后：昵称下方一句寄语，每行都不重复。
                // 列表里只给一行，点一下弹层看全文（长句在窄屏会被截断）。
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _showWhisper(context, r),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          rankWhisper(
                            index: r.rank,
                            nick: r.nick.isEmpty ? '匿名用户' : r.nick,
                            sec: r.sec,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            height: 1.3,
                            fontStyle: FontStyle.italic,
                            color: colors.sub.withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 9,
                        color: colors.sub.withValues(alpha: 0.45),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            r.durationText,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: colors.title.withValues(alpha: 0.86),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ 我的

  Widget _mineBar(bool dark) {
    final colors = MiuixColors.of(context, dark);
    final s = ListenRankService.instance;
    final rank = s.meRankOf(_period);
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: dark
              ? [
                  const Color(0xFF3B7BFF).withValues(alpha: 0.22),
                  const Color(0xFF6C7BFF).withValues(alpha: 0.10),
                ]
              : [
                  const Color(0xFF3B7BFF).withValues(alpha: 0.10),
                  const Color(0xFF6C7BFF).withValues(alpha: 0.04),
                ],
        ),
        border: Border.all(
            color: const Color(0xFF3B7BFF).withValues(alpha: dark ? 0.3 : 0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.timelapse_rounded,
              size: 17, color: const Color(0xFF3B7BFF)),
          const SizedBox(width: 8),
          Text(
            rank > 0 ? '我的排名 第 $rank 名' : '今天还没上榜',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: colors.title,
            ),
          ),
          const Spacer(),
          Text(
            '本机今日 ${fmtListenDuration(ListenTime.instance.todaySec)}',
            style: TextStyle(fontSize: 11.5, color: colors.sub),
          ),
        ],
      ),
    );
  }

  /// 榜尾一句轻鼓励，别让页面结尾是个硬邦邦的列表。
  Widget _cheerFooter(bool dark) {
    final colors = MiuixColors.of(context, dark);
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.headphones_rounded,
              size: 13, color: colors.sub.withValues(alpha: 0.8)),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '每多听十分钟，名次就可能往前挪一位 —— 慢慢听，别急着刷。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                height: 1.5,
                color: colors.sub.withValues(alpha: 0.9),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(bool dark) {
    final colors = MiuixColors.of(context, dark);
    return Container(
      height: 210,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.emoji_events_outlined, size: 42, color: colors.sub),
          const SizedBox(height: 10),
          Text('榜上还没有人，第一名空着等你',
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: colors.title)),
          const SizedBox(height: 5),
          Text('随便放一首歌，你就直接是榜首',
              style: TextStyle(fontSize: 11.5, color: colors.sub)),
        ],
      ),
    );
  }
}

/// 奖牌配色。
class _Medal {
  const _Medal(this.light, this.main, this.deep);
  final Color light;
  final Color main;
  final Color deep;
}

_Medal _medalStyle(int rank) {
  switch (rank) {
    case 1:
      return const _Medal(Color(0xFFFFE79A), Color(0xFFF7B733), Color(0xFFC8871B));
    case 2:
      return const _Medal(Color(0xFFF3F6FA), Color(0xFFC3CCD9), Color(0xFF8D98A8));
    default:
      return const _Medal(Color(0xFFFFD3AC), Color(0xFFE09B5B), Color(0xFFB0672C));
  }
}

/// 页面里用到的一组文字色，避免到处写三元表达式。
class MiuixColors {
  const MiuixColors({required this.title, required this.sub});
  final Color title;
  final Color sub;

  static MiuixColors of(BuildContext context, bool dark) {
    return MiuixColors(
      title: dark ? Colors.white : const Color(0xFF1B1D21),
      sub: dark
          ? Colors.white.withValues(alpha: 0.58)
          : const Color(0xFF7A8290),
    );
  }
}
