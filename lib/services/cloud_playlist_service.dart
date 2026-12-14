import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/music_track.dart';
import 'cloud_daily_service.dart';
import 'cloud_music_service.dart';
import 'qishui_car.dart';

/// 歌单归属：自己创建 / 收藏（别人创建后收藏） / 添加（“添加到我的歌单”）。
enum CloudPlaylistKind { created, collected, added }

extension CloudPlaylistKindX on CloudPlaylistKind {
  String get label => switch (this) {
    CloudPlaylistKind.created => '创建的歌单',
    CloudPlaylistKind.collected => '收藏的歌单',
    CloudPlaylistKind.added => '添加的歌单',
  };
}

/// 一张第三方平台的歌单（只带展示需要的元信息）。
class CloudPlaylist {
  const CloudPlaylist({
    required this.provider,
    required this.id,
    required this.name,
    required this.cover,
    required this.count,
    required this.kind,
    this.owner = '',
    this.dirId = '',
    this.mid = '',
  });

  final CloudDailyProvider provider;
  final String id;
  final String name;
  final String cover;
  final int count;
  final CloudPlaylistKind kind;
  final String owner;

  /// QQ 自建歌单的 dirId（取歌单详情时要一起带上）。
  final String dirId;

  /// 酷狗登录时用的设备号（取曲目时签名要沿用同一个 mid）。
  final String mid;
}

/// 我的歌单：QQ音乐 / 网易云 / 酷狗 / 汽水音乐 四家的个人歌单。
///
/// 三家都用云播推荐里已经登录好的凭据（同一份 Cookie / 同一个网关会话），
/// 不需要再单独登录一次：
/// - QQ：`GetPlaylistByUin` 取自建（一次返回全部），`CgiGetPlaylistFavInfo`
///   取收藏；
/// - 网易云：`/api/user/playlist`，按 `subscribed` / creator 区分自建与收藏；
/// - 酷狗：网关 `/v7/get_all_list`，按 `create_userid` 区分；
/// - 汽水：车机网关 `/playlists`（与汽水漫游同一份账号数据）。
class CloudPlaylistService {
  CloudPlaylistService._();

  static final CloudPlaylistService instance = CloudPlaylistService._();

  static const String _musicu = 'https://u.y.qq.com/cgi-bin/musicu.fcg';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 18),
      sendTimeout: const Duration(seconds: 10),
      followRedirects: true,
      validateStatus: (int? code) => code != null && code < 500,
    ),
  );

  String _dayKey = '';

  final Map<String, List<CloudPlaylist>> _cache = <String, List<CloudPlaylist>>{};

  /// 最近一次拉取失败 / 为空的真实原因（UI 上给一句提示，方便定位）。
  String lastError = '';

  /// 最近一次请求是不是「有登录态但接口没给数据」（用于区分未登录）。
  bool lastHadError = false;

  /// 最近一次拉曲目为空 / 失败的真实原因（歌单详情页会显示一行小字）。
  String lastTracksError = '';

  /// 拉某一家的全部歌单（按 kind 分组交给 UI）。
  Future<List<CloudPlaylist>> fetch(
    CloudDailyProvider p, {
    bool force = false,
  }) async {
    final day = CloudDailyService.today;
    if (_dayKey != day) {
      _cache.clear();
      _dayKey = day;
    }
    final key = p.name;
    if (!force && _cache[key] != null) return _cache[key]!;
    lastError = '';
    lastHadError = false;
    if (!await CloudDailyService.instance.hasLogin(p)) {
      lastError = '还没有登录${p.label}';
      return const [];
    }

    List<CloudPlaylist> out = const [];
    try {
      out = switch (p) {
        CloudDailyProvider.qq => await _qqPlaylists(),
        CloudDailyProvider.netease => await _neteasePlaylists(),
        CloudDailyProvider.kugou => await _kugouPlaylists(),
        CloudDailyProvider.qishui => await _qishuiPlaylists(),
      };
    } catch (e) {
      out = const [];
      lastError = '请求异常：$e';
      lastHadError = true;
    }
    if (out.isNotEmpty) {
      _cache[key] = out;
      lastError = '';
      lastHadError = false;
    }
    return out;
  }

  /// 歌单内曲目（最多 [limit] 首，够播放页/队列用）。
  Future<List<MusicTrack>> tracks(
    CloudPlaylist pl, {
    int limit = 200,
  }) async {
    lastTracksError = '';
    try {
      return switch (pl.provider) {
        CloudDailyProvider.qq => await _qqTracks(pl, limit),
        CloudDailyProvider.netease => await _neteaseTracks(pl, limit),
        CloudDailyProvider.kugou => await _kugouTracks(pl, limit),
        CloudDailyProvider.qishui => await _qishuiTracks(pl, limit),
      };
    } catch (e) {
      lastTracksError = '请求异常：$e';
      return const [];
    }
  }

  // -------------------------------------------------------------------- QQ

  Future<List<CloudPlaylist>> _qqPlaylists() async {
    final ck = await CloudDailyService.instance.cookie(CloudDailyProvider.qq);
    final uin = _qqUin(ck);
    if (uin.isEmpty) return const [];
    final out = <CloudPlaylist>[];
    const headers = {
      'Referer': 'https://y.qq.com/',
      'Origin': 'https://y.qq.com',
    };

    // 自建歌单：一次返回全部。
    // ★ uin 必须是**字符串**：musicu 收到数字型 uin 会直接回 10006
    //   （歌单接口报错、页面就是「一个歌单都没有」），这是拿不到歌单的主因。
    final created = await _postJson(_musicu, <String, dynamic>{
      'comm': {'ct': 24, 'cv': 0, 'uin': uin},
      'req': {
        'module': 'music.musicasset.PlaylistBaseRead',
        'method': 'GetPlaylistByUin',
        'param': {'uin': uin},
      },
    }, headers: {...headers, if (ck.isNotEmpty) 'Cookie': ck});
    final vPlaylist =
        _dig(created, const ['req', 'data', 'v_playlist']) ??
        _dig(created, const ['req', 'data', 'data', 'v_playlist']);
    if (vPlaylist is List) {
      for (final raw in vPlaylist.whereType<Map>()) {
        final m = raw.cast<String, dynamic>();
        final tid = '${m['tid'] ?? m['dissid'] ?? ''}';
        final name = '${m['dirName'] ?? m['dissName'] ?? m['name'] ?? ''}';
        if (tid.isEmpty || name.isEmpty) continue;
        out.add(
          CloudPlaylist(
            provider: CloudDailyProvider.qq,
            id: tid,
            name: name,
            cover: _qqCover(m),
            count: _int(m['songNum'] ?? m['songnum'] ?? m['song_count']),
            kind: CloudPlaylistKind.created,
            dirId: '${m['dirId'] ?? m['dirid'] ?? '0'}',
          ),
        );
      }
    }

    // musicu 没给自建歌单时，退回旧版接口（字段名不同，单独解析）。
    if (out.isEmpty) {
      final legacy = await _qqLegacyCreated(ck, uin, size: 100);
      final diss = legacy?['disslist'];
      if (diss is List) {
        for (final raw in diss.whereType<Map>()) {
          final m = raw.cast<String, dynamic>();
          final tid = '${m['tid'] ?? ''}';
          final name = '${m['diss_name'] ?? ''}'.trim();
          if (tid.isEmpty || tid == '0' || name.isEmpty) continue;
          out.add(
            CloudPlaylist(
              provider: CloudDailyProvider.qq,
              id: tid,
              name: name,
              cover: '${m['diss_cover'] ?? ''}'.replaceFirst(
                'http://',
                'https://',
              ),
              count: _int(m['song_cnt']),
              kind: CloudPlaylistKind.created,
              dirId: '${m['dirid'] ?? '0'}',
            ),
          );
        }
      }
    }

    // 收藏歌单：`CgiGetPlaylistFavInfo` 的 uin 参数要的是**加密 uin**
    // （形如 oKnzoen*），传纯数字会回 80050 → v_list 为空，
    // 这就是「QQ 没有收藏的歌单」的根因。拿不到加密 uin 时再退回纯 uin。
    final favList = <Map<String, dynamic>>[];
    final encUin = await _qqEncryptUin(ck, uin);
    final targets = <String>[if (encUin.isNotEmpty) encUin, uin];
    outer:
    for (final target in targets) {
      for (final method in const <String>[
        'CgiGetPlaylistFavInfo',
        'GetPlaylistFavInfo',
      ]) {
        final fav = await _postJson(_musicu, <String, dynamic>{
          'comm': {'ct': 24, 'cv': 0, 'uin': uin},
          'req': {
            'module': 'music.musicasset.PlaylistFavRead',
            'method': method,
            'param': {'uin': target, 'offset': 0, 'size': 100},
          },
        }, headers: {...headers, if (ck.isNotEmpty) 'Cookie': ck});
        final vList = _dig(fav, const ['req', 'data', 'v_list']) ??
            _dig(fav, const ['req', 'data', 'v_fav']) ??
            _dig(fav, const ['req', 'data', 'list']) ??
            _dig(fav, const ['req', 'data', 'data', 'v_list']);
        if (vList is List && vList.isNotEmpty) {
          favList
            ..clear()
            ..addAll(
              vList.whereType<Map>().map((e) => e.cast<String, dynamic>()),
            );
          break outer;
        }
      }
    }

    final needDetail = <String>[];
    for (final m in favList) {
      final id = _qqListId(m);
      if (id.isEmpty) continue;
      if (_qqListName(m).isEmpty) needDetail.add(id);
    }
    final detail = needDetail.isEmpty
        ? const <String, Map<String, dynamic>>{}
        : await _qqDissInfoBatch(needDetail, ck);

    for (final m in favList) {
      final id = _qqListId(m);
      if (id.isEmpty) continue;
      final d = detail[id] ?? const <String, dynamic>{};
      final name = _qqListName(m).isNotEmpty ? _qqListName(m) : _qqListName(d);
      if (name.isEmpty) continue;
      final dirinfo = d['dirinfo'] is Map
          ? (d['dirinfo'] as Map).cast<String, dynamic>()
          : const <String, dynamic>{};
      out.add(
        CloudPlaylist(
          provider: CloudDailyProvider.qq,
          id: id,
          name: name,
          cover: _qqCover(m).isNotEmpty
              ? _qqCover(m)
              : _qqCover(<String, dynamic>{...d, ...dirinfo}),
          count: _int(m['songNum'] ?? m['songnum'] ?? m['song_count']) > 0
              ? _int(m['songNum'] ?? m['songnum'] ?? m['song_count'])
              : _int(d['songnum'] ?? dirinfo['songnum']),
          kind: CloudPlaylistKind.collected,
          owner: '${m['nick'] ?? m['creator'] ?? d['nick'] ?? ''}',
          dirId: '${m['dirId'] ?? m['dirid'] ?? '0'}',
        ),
      );
    }
    // 同一张歌单可能同时出现在自建 / 收藏两个接口里，按 id 去重（保留自建）。
    final seen = <String>{};
    return out.where((e) => seen.add(e.id)).toList();
  }

  /// 取加密 uin（收藏歌单接口认这个，不认纯数字 uin）。
  ///
  /// 顺带能拿到自建歌单的旧版列表，musicu 空返回时用它兜底。
  Future<String> _qqEncryptUin(String ck, String uin) async {
    if (uin.isEmpty) return '';
    final json = await _qqLegacyCreated(ck, uin, size: 1);
    return '${json?['encrypt_uin'] ?? ''}';
  }

  /// 旧版「我创建的歌单」接口：`fcg_user_created_diss`。
  Future<Map<String, dynamic>?> _qqLegacyCreated(
    String ck,
    String uin, {
    int size = 20,
  }) async {
    try {
      final json = await _getJson(
        'https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss',
        query: {
          'hostuin': uin,
          'sin': '0',
          'size': '$size',
          'format': 'json',
        },
        headers: {
          'Referer': 'https://y.qq.com/',
          'User-Agent': 'Mozilla/5.0',
          if (ck.isNotEmpty) 'Cookie': ck,
        },
      );
      final data = json is Map ? json['data'] : null;
      return data is Map ? data.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  String _qqListId(Map<String, dynamic> m) =>
      '${m['tid'] ?? m['dissid'] ?? m['dissId'] ?? m['dirId'] ?? ''}';
  String _qqListName(Map<String, dynamic> m) {
    for (final v in <dynamic>[
      m['dirName'],
      m['dissName'],
      m['dissname'],
      m['name'],
      m['title'],
    ]) {
      final s = '${v ?? ''}'.trim();
      if (s.isNotEmpty) return s;
    }
    final dirinfo = m['dirinfo'];
    if (dirinfo is Map) {
      return _qqListName(dirinfo.cast<String, dynamic>());
    }
    return '';
  }

  /// 批量补歌单详情：一次 musicu 请求塞多个 req_N（最多 20 个），
  /// 比逐个请求快很多，也不至于被风控。
  Future<Map<String, Map<String, dynamic>>> _qqDissInfoBatch(
    List<String> ids,
    String ck,
  ) async {
    final batch = ids.take(20).toList();
    final out = <String, Map<String, dynamic>>{};
    if (batch.isEmpty) return out;
    final body = <String, dynamic>{
      'comm': {'ct': 24, 'cv': 0, 'uin': _qqUin(ck)},
    };
    for (var i = 0; i < batch.length; i++) {
      body['req_$i'] = {
        'module': 'music.srfDissInfo.DissInfo',
        'method': 'CgiGetDiss',
        'param': {
          'disstid': int.tryParse(batch[i]) ?? batch[i],
          'dirid': 0,
          'tag': 1,
          'song_begin': 0,
          'song_num': 1,
          'userinfo': 1,
          'orderlist': 0,
          'onlysonglist': 0,
        },
      };
    }
    final json = await _postJson(_musicu, body, headers: {
      'Referer': 'https://y.qq.com/',
      if (ck.isNotEmpty) 'Cookie': ck,
    });
    for (var i = 0; i < batch.length; i++) {
      final data = _dig(json, <String>['req_$i', 'data']);
      if (data is Map) {
        out[batch[i]] = data.cast<String, dynamic>();
      }
    }
    return out;
  }

  String _qqCover(Map<String, dynamic> m) {
    final raw =
        '${m['picUrl'] ?? m['coverUrl'] ?? m['coverUrlMedium'] ?? m['dissCover'] ?? m['logo'] ?? ''}';
    if (raw.isEmpty) return '';
    if (raw.startsWith('http://')) {
      return raw.replaceFirst('http://', 'https://');
    }
    return raw;
  }

  Future<List<MusicTrack>> _qqTracks(CloudPlaylist pl, int limit) async {
    final ck = await CloudDailyService.instance.cookie(CloudDailyProvider.qq);
    final json = await _postJson(_musicu, <String, dynamic>{
      'comm': {'ct': 24, 'cv': 0, 'uin': _qqUin(ck)},
      'req': {
        'module': 'music.srfDissInfo.DissInfo',
        'method': 'CgiGetDiss',
        'param': {
          'disstid': int.tryParse(pl.id) ?? pl.id,
          'dirid': int.tryParse(pl.dirId) ?? 0,
          'tag': 1,
          'song_begin': 0,
          'song_num': limit,
          'userinfo': 1,
          'orderlist': 0,
          'onlysonglist': 0,
        },
      },
    }, headers: {
      'Referer': 'https://y.qq.com/',
      if (ck.isNotEmpty) 'Cookie': ck,
    });
    final list = _dig(json, const ['req', 'data', 'songlist']);
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) => _qqTrack(raw.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  MusicTrack _qqTrack(Map<String, dynamic> item) {
    final mid = '${item['mid'] ?? item['songmid'] ?? ''}';
    final album = item['album'] is Map
        ? (item['album'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final albumMid = '${item['albummid'] ?? album['mid'] ?? ''}';
    final singers = item['singer'];
    final artist = singers is List
        ? singers
              .whereType<Map>()
              .map((e) => '${e['name'] ?? ''}'.trim())
              .where((e) => e.isNotEmpty)
              .join(' / ')
        : '';
    final file = item['file'] is Map
        ? (item['file'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final mediaMid = '${file['media_mid'] ?? mid}';
    return MusicTrack(
      id: mid,
      source: 'tx',
      title: '${item['name'] ?? item['title'] ?? item['songname'] ?? '未知歌曲'}',
      artist: artist,
      album: '${album['name'] ?? item['albumname'] ?? ''}',
      cover: albumMid.isEmpty
          ? null
          : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg',
      duration: Duration(seconds: _int(item['interval'])),
      extra: {
        'songmid': mid,
        'mid': mid,
        'hash': mid,
        'albumMid': albumMid,
        'strMediaMid': mediaMid,
        'source': 'tx',
      },
    );
  }

  // ---------------------------------------------------------------- 网易云

  Future<String> _neteaseCookie() =>
      CloudDailyService.instance.cookie(CloudDailyProvider.netease);

  Future<List<CloudPlaylist>> _neteasePlaylists() async {
    final ck = await _neteaseCookie();
    final uid = await _neteaseUid(ck);
    if (uid.isEmpty) return const [];
    final json = await _getJson(
      'https://music.163.com/api/user/playlist',
      query: {'uid': uid, 'limit': '200', 'offset': '0', 'includeVideo': 'true'},
      headers: _wyHeaders(ck),
    );
    final list = json is Map ? json['playlist'] : null;
    if (list is! List) return const [];
    final out = <CloudPlaylist>[];
    for (final raw in list.whereType<Map>()) {
      final m = raw.cast<String, dynamic>();
      final id = '${m['id'] ?? ''}';
      final name = '${m['name'] ?? ''}';
      if (id.isEmpty || name.isEmpty) continue;
      final creator = m['creator'] is Map
          ? (m['creator'] as Map).cast<String, dynamic>()
          : const <String, dynamic>{};
      final creatorId = '${creator['userId'] ?? ''}';
      final subscribed = m['subscribed'] == true;
      final mine = creatorId.isNotEmpty && creatorId == uid;
      final cover = '${m['coverImgUrl'] ?? m['picUrl'] ?? ''}';
      out.add(
        CloudPlaylist(
          provider: CloudDailyProvider.netease,
          id: id,
          name: name,
          cover: cover.startsWith('http://')
              ? cover.replaceFirst('http://', 'https://')
              : cover,
          count: _int(m['trackCount']),
          kind: subscribed && !mine
              ? CloudPlaylistKind.collected
              : CloudPlaylistKind.created,
          owner: '${creator['nickname'] ?? ''}',
        ),
      );
    }
    return out;
  }

  Future<String> _neteaseUid(String ck) async {
    try {
      final json = await _getJson(
        'https://music.163.com/api/nuser/account/get',
        headers: _wyHeaders(ck),
      );
      final data = json is Map ? json['account'] : null;
      if (data is Map && data['id'] != null) return '${data['id']}';
      final profile = json is Map ? json['profile'] : null;
      if (profile is Map && profile['userId'] != null) {
        return '${profile['userId']}';
      }
    } catch (_) {}
    return '';
  }

  Future<List<MusicTrack>> _neteaseTracks(CloudPlaylist pl, int limit) async {
    final ck = await _neteaseCookie();
    final json = await _getJson(
      'https://music.163.com/api/v6/playlist/detail',
      query: {'id': pl.id, 'n': '$limit', 's': '8'},
      headers: _wyHeaders(ck),
    );
    final playlist = json is Map ? json['playlist'] : null;
    final list = playlist is Map ? playlist['tracks'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) => _wyTrack(raw.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  MusicTrack _wyTrack(Map<String, dynamic> s) {
    final al = s['al'] is Map
        ? (s['al'] as Map).cast<String, dynamic>()
        : (s['album'] is Map
              ? (s['album'] as Map).cast<String, dynamic>()
              : const <String, dynamic>{});
    final ar = s['ar'] is List
        ? s['ar'] as List
        : (s['artists'] is List ? s['artists'] as List : const []);
    final artist = ar
        .whereType<Map>()
        .map((e) => '${e['name'] ?? ''}'.trim())
        .where((e) => e.isNotEmpty)
        .join(' / ');
    var cover = '${al['picUrl'] ?? s['picUrl'] ?? ''}';
    if (cover.startsWith('http://')) {
      cover = cover.replaceFirst('http://', 'https://');
    }
    final id = '${s['id'] ?? ''}';
    return MusicTrack(
      id: id,
      source: 'wy',
      title: '${s['name'] ?? '未知歌曲'}',
      artist: artist,
      album: '${al['name'] ?? ''}',
      cover: cover.isEmpty ? null : cover,
      duration: Duration(
        milliseconds: (s['dt'] as num? ?? s['duration'] as num?)?.toInt() ?? 0,
      ),
      extra: {'id': id, 'source': 'wy'},
    );
  }

  Map<String, String> _wyHeaders(String ck) => {
    'Referer': 'https://music.163.com/',
    'Origin': 'https://music.163.com',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
    'Cookie': ck.isEmpty ? 'os=pc; appver=2.0.2' : ck,
  };

  // ------------------------------------------------------------------ 酷狗

  Future<List<CloudPlaylist>> _kugouPlaylists() async {
    final ck = await CloudDailyService.instance.cookie(CloudDailyProvider.kugou);
    final uid = _cookie(ck, 'userid');
    final token = _cookie(ck, 'token');
    if (uid.isEmpty || token.isEmpty) {
      lastError = '酷狗登录态不完整（userid / token 缺失），请重新扫码登录';
      lastHadError = true;
      return const [];
    }
    // ★ 签名里的 mid 必须和登录时一致：网关把 token 绑在登录那一刻的设备号上，
    //   重启后 mid 重新随机 → token 被判无效，`/v7/get_all_list` 直接回 20017，
    //   表现就是「酷狗歌单加载不出来」。所以优先用登录时写进 Cookie 的 mid。
    final mid = _cookie(ck, 'mid');

    final out = <CloudPlaylist>[];
    final seen = <String>{};

    // type=2 是酷狗官方的「我的全部歌单」（自建 + 收藏），拿不到再用 0 / 1 兜底。
    // 归属（创建 / 收藏）按 create_userid 和 global_collection_id 判断，
    // 这样「收藏的歌单」这一栏才出得来。
    var list = await _kugouList(2, uid, token, mid);
    if (list.isEmpty) list = await _kugouList(0, uid, token, mid);
    if (list.isEmpty) list = await _kugouList(1, uid, token, mid);
    _appendKugou(out, seen, list, null, uid, mid: mid);

    if (out.isEmpty && lastError.isEmpty) {
      lastError = '酷狗接口没有返回歌单（可能该账号确实没有自建 / 收藏歌单）';
    }
    return out;
  }

  /// 调一次 `/v7/get_all_list`，空响应时退回 `/v2/get_all_list`。
  Future<List<Map<String, dynamic>>> _kugouList(
    int type,
    String uid,
    String token,
    String mid,
  ) async {
    for (final path in const <String>['/v7/get_all_list', '/v2/get_all_list']) {
      try {
        final json = await _kgGatewayPost(
          path,
          query: <String, String>{'plat': '1', 'userid': uid, 'token': token},
          body: <String, dynamic>{
            'userid': int.tryParse(uid) ?? uid,
            'token': token,
            'total_ver': 979,
            'type': type,
            'page': 1,
            'pagesize': 100,
          },
          router: 'cloudlist.service.kugou.com',
          mid: mid,
        );
        final map = json is Map ? json.cast<String, dynamic>() : null;
        if (map == null) continue;
        final code = _int(map['error_code'] ?? map['errcode']);
        if (code != 0) {
          lastError = switch (code) {
            20010 || 20011 => '酷狗登录态已失效，请重新扫码登录',
            20017 => '酷狗拒绝了本次请求（token / 设备号不匹配），请重新扫码登录',
            _ => '酷狗歌单接口错误码 $code',
          };
          lastHadError = true;
          continue;
        }
        final data = map['data'];
        final list = data is Map
            ? (data['info'] ?? data['list'] ?? data['list_info'])
            : data;
        if (list is! List || list.isEmpty) continue;
        lastError = '';
        lastHadError = false;
        return list
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
      } catch (_) {
        continue;
      }
    }
    return const [];
  }

  void _appendKugou(
    List<CloudPlaylist> out,
    Set<String> seen,
    List<Map<String, dynamic>> list,
    CloudPlaylistKind? kind,
    String uid, {
    String mid = '',
  }) {
    for (final m in list) {
      final gcid = '${m['global_collection_id'] ?? ''}';
      final listid = '${m['listid'] ?? m['list_create_listid'] ?? ''}';
      final id = gcid.isNotEmpty ? gcid : listid;
      final name = '${m['name'] ?? m['listname'] ?? ''}'.trim();
      if (id.isEmpty || name.isEmpty) continue;
      if (!seen.add(id)) continue;
      final creator = '${m['create_userid'] ?? m['list_create_userid'] ?? ''}';
      var cover = '${m['pic'] ?? m['cover'] ?? ''}'.replaceAll('{size}', '240');
      if (cover.isEmpty && listid.isNotEmpty) {
        cover = 'https://imge.kugou.com/msoft/240/$listid.jpg';
      }
      if (cover.startsWith('http://')) {
        cover = cover.replaceFirst('http://', 'https://');
      }
      out.add(
        CloudPlaylist(
          provider: CloudDailyProvider.kugou,
          id: id,
          name: name,
          cover: cover,
          count: _int(m['songcount'] ?? m['count'] ?? m['song_count']),
          kind: kind ?? _kugouKind(gcid, listid, creator, uid),
          owner: '${m['list_create_username'] ?? m['nickname'] ?? ''}',
          mid: mid,
        ),
      );
    }
  }

  /// 判断一张酷狗歌单是自己建的还是收藏别人的。
  CloudPlaylistKind _kugouKind(
    String gcid,
    String listid,
    String creator,
    String uid,
  ) {
    if (creator.isNotEmpty) {
      return creator == uid
          ? CloudPlaylistKind.created
          : CloudPlaylistKind.collected;
    }
    // 没有创建人信息：云端收藏歌单的 id 形如 collection_3_xxx。
    if (gcid.startsWith('collection_')) return CloudPlaylistKind.collected;
    return listid.isNotEmpty
        ? CloudPlaylistKind.created
        : CloudPlaylistKind.collected;
  }

  Future<List<MusicTrack>> _kugouTracks(CloudPlaylist pl, int limit) async {
    // 三条链路按「最可能通」的顺序试，谁先给出曲目就用谁：
    //
    // 1. 云端歌单网关 GET（与「导入全部曲目」同一条链路，实测能翻页拿全）；
    // 2. 老接口 special/song（部分自建歌单只有 specialid 能读）；
    // 3. 网关再用 listid 拼 `collection_3_` 试一次（有的账号只回 listid）。
    //
    // 以前只走网关 POST + JSON body，且把 mid 绑成歌单列表那次的设备号：
    // 网关对 body 形态的校验和 query 形态不一样，签名一过不了就回空 data，
    // 表现就是「歌单点得开、里面一首都没有」。
    final out = <MusicTrack>[];

    if (pl.id.startsWith('collection_') || RegExp(r'^\d+$').hasMatch(pl.id)) {
      out.addAll(await _kugouCollectionTracks(pl, limit));
    }
    if (out.isEmpty) out.addAll(await _kugouSpecialTracks(pl, limit));
    if (out.isEmpty && !pl.id.startsWith('collection_')) {
      out.addAll(await _kugouCollectionTracks(pl, limit));
    }
    // 4. 登录态专属：cloudlist 的 get_list_file（自己建的歌单最稳的一条）
    if (out.isEmpty) out.addAll(await _kugouListFileTracks(pl, limit));

    if (out.isEmpty && lastTracksError.isEmpty) {
      lastTracksError = '酷狗没有返回这首歌单的曲目（歌单可能已失效，或登录态过期）';
    }
    return out;
  }

  /// 云端歌单曲目：GET `pubsongs/v2/get_other_list_file_nofilt`。
  ///
  /// 参数、签名、头部与插件里的「导入全部曲目」完全一致（那条链路是实测可用的），
  /// 不用 POST body —— 网关对 body 形态的校验更严，参数少一个就回空。
  Future<List<MusicTrack>> _kugouCollectionTracks(
    CloudPlaylist pl,
    int limit,
  ) async {
    final size = limit.clamp(1, 300);
    var ids = <String>[pl.id];
    // 只有 listid 的歌单，云端集合 id 通常是 collection_3_<listid>
    if (RegExp(r'^\d+$').hasMatch(pl.id)) {
      ids.add('collection_3_${pl.id}');
    }
    for (final id in ids) {
      final songs = await _kgCollectionSongs(id, 0, size);
      if (songs.isEmpty) continue;
      final tracks = songs
          .map((raw) => _kgTrack(raw))
          .where((e) => e.id.isNotEmpty)
          .toList();
      if (tracks.isNotEmpty) return tracks;
    }
    return const [];
  }

  /// 拉一页云端歌单曲目原始数据（GET + 签名）。
  Future<List<Map<String, dynamic>>> _kgCollectionSongs(
    String gc,
    int begin,
    int size,
  ) async {
    final ct = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final params = <String, String>{
      'area_code': '1',
      'appid': '1005',
      'begin_idx': '$begin',
      'clienttime': ct,
      'clientver': '20489',
      'extend_fields': 'abtags,hot_cmt,popularization',
      'global_collection_id': gc,
      'mode': '1',
      'pagesize': '$size',
      'personal_switch': '1',
      'plat': '1',
      'type': '1',
      'uuid': '-',
    };
    final keys = params.keys.toList()..sort();
    final joined = keys.map((String k) => '$k=${params[k]}').join();
    params['signature'] = CloudMusicService.kugouSignAndroid(joined);
    final query = params.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    try {
      final r = await _dio.get<String>(
        'https://gateway.kugou.com/pubsongs/v2/get_other_list_file_nofilt?$query',
        options: Options(
          responseType: ResponseType.plain,
          headers: const <String, String>{
            'User-Agent':
                'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
            'kg-rc': '1',
            'kg-thash': '5d816a0',
            'kg-rec': '1',
            'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
          },
        ),
      );
      final map = _decode(r.data);
      if (map is Map) {
        final code = _int(map['error_code'] ?? map['errcode']);
        if (code != 0) {
          lastTracksError = '酷狗接口错误码 $code（登录态可能已过期）';
          return const [];
        }
        final data = map['data'];
        final list = data is Map
            ? (data['info'] ?? data['songs'] ?? data['list'])
            : data;
        if (list is List) {
          return list
              .whereType<Map>()
              .map((e) => e.cast<String, dynamic>())
              .toList();
        }
      }
    } catch (e) {
      lastTracksError = '酷狗曲目请求失败：$e';
    }
    return const [];
  }

  /// 自己账号下的歌单曲目：`cloudlist.service.kugou.com/v2/get_list_file`。
  ///
  /// 数字 listid 的「我创建的歌单」既不是 specialid、也不一定有
  /// global_collection_id，上面两条都会空。这条接口只认 listid + 登录态，
  /// 是酷狗 App 里打开自己歌单时用的那一条。
  Future<List<MusicTrack>> _kugouListFileTracks(
    CloudPlaylist pl,
    int limit,
  ) async {
    final ck = await CloudDailyService.instance.cookie(CloudDailyProvider.kugou);
    final uid = _cookie(ck, 'userid');
    final token = _cookie(ck, 'token');
    if (uid.isEmpty || token.isEmpty) return const [];
    final digits = RegExp(r'(\d{4,})').firstMatch(pl.id)?.group(1) ?? '';
    if (digits.isEmpty) return const [];
    try {
      final json = await _kgGatewayPost(
        '/v2/get_list_file',
        query: <String, String>{'plat': '1', 'userid': uid, 'token': token},
        body: <String, dynamic>{
          'listid': int.tryParse(digits) ?? digits,
          'userid': int.tryParse(uid) ?? uid,
          'token': token,
          'type': 0,
          'page': 1,
          'pagesize': limit.clamp(1, 300),
        },
        router: 'cloudlist.service.kugou.com',
        mid: pl.mid,
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map
          ? (data['info'] ?? data['songs'] ?? data['list'])
          : data;
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((raw) => _kgTrack(raw.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 老接口：`mobileservice.kugou.com/api/v3/special/song`。
  Future<List<MusicTrack>> _kugouSpecialTracks(
    CloudPlaylist pl,
    int limit,
  ) async {
    try {
      final json = await _getJson(
        'https://mobileservice.kugou.com/api/v3/special/song',
        query: {
          'specialid': pl.id,
          'page': '1',
          'pagesize': '$limit',
          'plat': '0',
          'version': '8000',
        },
        headers: const {
          'User-Agent': 'KuGou2012-9020-ExpandBusiness-minidownload',
        },
        stripKugouTag: true,
      );
      final data = json is Map ? json['data'] : null;
      final list = data is Map ? data['info'] : null;
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((raw) => _kgTrack(raw.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  MusicTrack _kgTrack(Map<String, dynamic> item) {
    final hash = '${item['hash'] ?? ''}';
    final albumId = '${item['album_id'] ?? ''}';
    final filename = '${item['filename'] ?? ''}';
    var title = '${item['songname'] ?? item['name'] ?? filename}';
    if (filename.contains(' - ')) title = filename.split(' - ').last.trim();
    var artist = '';
    final authors = item['authors'];
    if (authors is List) {
      artist = authors
          .whereType<Map>()
          .map((e) => '${e['author_name'] ?? ''}'.trim())
          .where((e) => e.isNotEmpty)
          .join('、');
    }
    if (artist.isEmpty) {
      final singers = item['singerinfo'];
      if (singers is List) {
        artist = singers
            .whereType<Map>()
            .map((e) => '${e['name'] ?? ''}'.trim())
            .where((e) => e.isNotEmpty)
            .join('、');
      }
    }
    if (artist.isEmpty) {
      artist = '${item['singername'] ?? item['author_name'] ?? ''}';
    }
    if (artist.isEmpty && filename.contains(' - ')) {
      artist = filename.split(' - ').first.trim();
    }
    var cover = '';
    final trans = item['trans_param'] is Map
        ? (item['trans_param'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    for (final raw in <dynamic>[
      item['album_sizable_cover'],
      item['sizable_cover'],
      item['cover'],
      trans['union_cover'],
      trans['cpy_cover'],
    ]) {
      final s = '${raw ?? ''}'.trim();
      if (s.startsWith('http')) {
        cover = s;
        break;
      }
    }
    cover = cover.replaceAll('{size}', '240');
    if (cover.isEmpty && albumId.isNotEmpty) {
      cover = 'https://imge.kugou.com/stdmusic/240/$albumId.jpg';
    }
    if (cover.startsWith('http://')) {
      cover = cover.replaceFirst('http://', 'https://');
    }
    final sec =
        _int(item['duration']) > 0 ? _int(item['duration']) : _int(item['time_length']);
    final ms = _int(item['timelength']);
    return MusicTrack(
      id: hash,
      source: 'kg',
      title: title,
      artist: artist,
      album: '${item['album_name'] ?? item['albumname'] ?? ''}',
      cover: cover.isEmpty ? null : cover,
      duration: sec > 0
          ? Duration(seconds: sec)
          : (ms > 0 ? Duration(milliseconds: ms) : null),
      extra: {
        'hash': hash,
        'album_id': albumId,
        'audio_id': item['audio_id'],
        'songname': '${item['songname'] ?? ''}',
        'singername': artist,
        'source': 'kg',
      },
    );
  }

  // ------------------------------------------------------------------ 汽水

  Future<List<CloudPlaylist>> _qishuiPlaylists() async {
    final list = await QishuiCar.instance.playlists(limit: 100);
    return list
        .map(
          (e) => CloudPlaylist(
            provider: CloudDailyProvider.qishui,
            id: e.id,
            name: e.name,
            cover: e.cover,
            count: e.count,
            kind: CloudPlaylistKind.created,
            owner: e.ownerId,
          ),
        )
        .toList();
  }

  Future<List<MusicTrack>> _qishuiTracks(CloudPlaylist pl, int limit) async {
    final r = await QishuiCar.instance.playlistTracksAll(
      pl.id,
      ownerId: pl.owner,
      total: pl.count,
    );
    final fallback = r.ok
        ? null
        : await QishuiCar.instance.playlistTracksPage(
            pl.id,
            ownerId: pl.owner,
            // 整单接口失败时才走分页：一次多要一点，别又停在 200 首
            limit: limit < 500 ? 500 : limit,
          );
    final items = r.ok ? r.items : (fallback?.items ?? const <QishuiCarSong>[]);
    if (items.isEmpty) {
      lastTracksError = '汽水没有返回这张歌单的曲目（可能登录态过期，或歌单设为私密）';
    }
    return items
        .map(
          (s) => MusicTrack(
            id: s.id,
            source: 'qishui_car',
            title: s.name,
            artist: s.artist,
            album: s.album,
            cover: s.cover.isEmpty ? null : s.cover,
            duration: s.durationMs > 0
                ? Duration(milliseconds: s.durationMs)
                : null,
            // 汽水歌单曲目永久标记：音质页固定显示汽水三档。
            extra: const {'qishui': true},
          ),
        )
        // 不再按 limit 截断：抖音 / 汽水歌单动辄几百首，截到 200 首会
        // 出现「歌单里明明有 500 首，只显示 200 首」。
        // 5000 只是防呆上限（一张歌单的正常容量远小于它）。
        .take(5000)
        .toList();
  }

  // ------------------------------------------------------------------ 工具

  Future<dynamic> _kgGatewayPost(
    String path, {
    Map<String, String> query = const <String, String>{},
    Map<String, dynamic> body = const <String, dynamic>{},
    required String router,
    String mid = '',
  }) async {
    final ct = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    // 传了登录时的 mid 就用它，没传才用本次会话的随机值。
    final device = mid.isNotEmpty ? mid : CloudMusicService.kugouMid;
    final params = <String, String>{
      'appid': '1005',
      'clientver': '20489',
      'clienttime': ct,
      'dfid': '-',
      'mid': device,
      'uuid': '-',
      ...query,
    };
    final raw = body.isEmpty ? '' : jsonEncode(body);
    final keys = params.keys.toList()..sort();
    final joined = keys.map((String k) => '$k=${params[k]}').join();
    params['signature'] = CloudMusicService.kugouSignAndroid(joined, raw);
    final r = await _dio.post<String>(
      'https://gateway.kugou.com$path',
      queryParameters: params,
      data: raw.isEmpty ? null : raw,
      options: Options(
        headers: <String, String>{
          'User-Agent':
              'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
          'x-router': router,
          if (raw.isNotEmpty) 'Content-Type': 'application/json',
          'mid': device,
          'dfid': '-',
          'clienttime': ct,
        },
        responseType: ResponseType.plain,
      ),
    );
    return _decode(r.data);
  }

  Future<dynamic> _postJson(
    String url,
    Map<String, dynamic> body, {
    Map<String, String>? headers,
  }) async {
    final r = await _dio.post<String>(
      url,
      data: jsonEncode(body),
      options: Options(
        headers: {...?headers, 'Content-Type': 'application/json'},
        responseType: ResponseType.plain,
      ),
    );
    return _decode(r.data);
  }

  Future<dynamic> _getJson(
    String url, {
    Map<String, dynamic>? query,
    Map<String, String>? headers,
    bool stripKugouTag = false,
  }) async {
    final r = await _dio.get<String>(
      url,
      queryParameters: query,
      options: Options(headers: headers, responseType: ResponseType.plain),
    );
    var body = r.data ?? '';
    if (stripKugouTag || body.contains('KG_TAG_RES_START')) {
      final i = body.indexOf('{');
      final j = body.lastIndexOf('}');
      if (i >= 0 && j > i) body = body.substring(i, j + 1);
    }
    return _decode(body);
  }

  dynamic _decode(String? body) {
    final text = (body ?? '').trim();
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  dynamic _dig(dynamic node, List<String> path) {
    dynamic cur = node;
    for (final k in path) {
      if (cur is Map && cur.containsKey(k)) {
        cur = cur[k];
      } else {
        return null;
      }
    }
    return cur;
  }

  int _int(dynamic v) => v is num ? v.toInt() : (int.tryParse('$v') ?? 0);

  String _qqUin(String ck) {
    final raw = _cookie(ck, 'uin').isNotEmpty
        ? _cookie(ck, 'uin')
        : _cookie(ck, 'wxuin');
    return raw.replaceAll(RegExp(r'^[oO]'), '').replaceAll(RegExp(r'\D'), '');
  }

  String _cookie(String raw, String key) {
    if (raw.isEmpty) return '';
    for (final part in raw.split(';')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      if (part.substring(0, i).trim().toLowerCase() == key.toLowerCase()) {
        final v = part.substring(i + 1).trim();
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }
}
