import '../models/music_track.dart';
import 'music_plugin.dart';
import '../services/http_service.dart';
import '../services/joox_api.dart';
import '../services/migu_api.dart';
import '../services/guazi_api.dart';

/// LX 音源本身只提供「取流」，搜索由宿主完成。
/// 这里内置了酷狗 / QQ / 网易云 / 酷我 的公开搜索接口。
class LxSearchService {
  LxSearchService(this.http);

  final HttpService http;

  /// 宿主自己能不能搜这个源（导入脚本的 chip 是否值得出现）。
  ///
  /// 脚本只声明取流、宿主又没有对应搜索接口时（如 `git`），点进去必然
  /// 搜不到任何东西，看起来就是「导入的源错乱 / 坏了」。这类源不放进
  /// 搜索栏，但歌单 / 历史里带这个 id 的歌仍然能正常取流。
  static bool supports(String source) {
    switch (source) {
      case 'kg':
      case 'bd':
      case 'bodian':
      case 'tx':
      case 'qq':
      case 'wy':
      case 'kw':
      case 'mg':
      case 'jo':
      case 'joox':
      case 'gdjoox':
      case 'sd':
      case 'qishui':
      case 'qs':
      case 'am':
      case 'apple':
        return true;
      default:
        return false;
    }
  }

  Future<List<MusicTrack>> search(
    String source,
    String keyword, {
    int page = 1,
  }) async {
    switch (source) {
      case 'kg':
        return _kugou(keyword, page);
      case 'bd':
      case 'bodian':
        // 波点音乐已下线：不再提供搜索，历史歌单里的歌也不再解析。
        return const [];
      case 'tx':
      case 'qq':
        return _qq(keyword, page);
      case 'wy':
        return _netease(keyword, page);
      case 'kw':
        return _kuwo(keyword, page);
      case 'mg':
        // 咪咕：宿主直连 search_all（免登录免签名），取流见 MiguApi.stream。
        return MiguApi.instance.search(keyword, page: page);
      case 'jo':
      case 'joox':
      case 'gdjoox':
        // JOOX：脚本只声明取流，搜索走 JOOX 自己的曲库接口。
        // 结果的 source 改回调用方的 id（脚本里叫 `jo`），
        // 这样点歌时仍由声明 jo 的 LX 脚本取流，链接与 id 同源。
        final list = await JooxApi.instance.search(keyword, page: page);
        return list
            .map(
              (e) => e.copyWith(
                source: source,
                extra: <String, dynamic>{...e.extra, 'source': source},
              ),
            )
            .toList();
      case 'sd':
      case 'qishui':
      case 'qs':
        // 汽水：走自建网关的 /lx/search。id 与 /lx/url 完全同源，
        // 不会出现「搜出来的 id 取流对不上」拿到试听片段的情况。
        // source 用调用方传入的原始 id（墨澜等第三方脚本声明的是 `qs`），
        // 这样取流时脚本收到的 source 与它自己的音源表对得上。
        return _soda(keyword, page, source: source);
      case 'am':
      case 'apple':
        // Apple Music：脚本（CIT）只声明取流，搜索走 iTunes 公开搜索，
        // 拿到的 trackId 与 /am/play.php 完全同源，128k / 320k / 无损都能取。
        return _apple(keyword, page, source: source);
      default:
        throw PluginException('$source 暂未提供搜索');
    }
  }

  // ------------------------------------------------------------------
  // Apple Music（iTunes 公开搜索）
  // ------------------------------------------------------------------
  /// 搜索区服：Apple 曲库按地区分区，同一张专辑 / 同一首歌可能只挂在其中
  /// 一两个区（日系、华语、欧美各不相同）。只查港区会漏掉日区独占的专辑，
  /// 所以每次并行查这几区，按顺序合并去重，等于「搜全部 Apple Music 曲库」。
  static const List<String> _appleRegions = ['hk', 'tw', 'jp', 'us'];

  /// 单次请求上限：iTunes 允许 200，这里每区取 50 条，四区合并后
  /// 去重通常还剩百来条，足够翻看；再大的结果对移动端没有意义。
  static const int _applePerRegion = 50;

  /// 一次 iTunes 搜索（单个区服）。失败不抛：多区并行时某区超时
  /// 不该把整页搜索拖垮，直接当这一区没结果。
  Future<List<Map<String, dynamic>>> _itunesQuery({
    required String country,
    required String term,
    required String entity,
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      final json = await http
          .getJson(
            'https://itunes.apple.com/search',
            query: {
              'term': term,
              'entity': entity,
              'media': 'music',
              'limit': '$limit',
              'offset': '$offset',
              'country': country,
            },
            headers: _itunesHeaders,
          )
          .timeout(const Duration(seconds: 9));
      final results = _map(json)['results'];
      if (results is! List) return const <Map<String, dynamic>>[];
      return [
        for (final raw in results.whereType<Map>())
          raw.cast<String, dynamic>(),
      ];
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  /// Apple Music 搜索：iTunes Search API（多区并行）。
  ///
  /// 只用来「找歌 + 拿 trackId」——试听链接（30 秒）不用，真正播放走
  /// 音源脚本的整首通道（CIT 的 `/am/play.php`，id 就是这里的 trackId）。
  Future<List<MusicTrack>> _apple(
    String keyword,
    int page, {
    String source = 'am',
  }) async {
    final offset = (page - 1) * _applePerRegion;
    final pages = await Future.wait([
      for (final region in _appleRegions)
        _itunesQuery(
          country: region,
          term: keyword,
          entity: 'song',
          limit: _applePerRegion,
          offset: offset,
        ),
    ]);
    final tracks = <MusicTrack>[];
    final seen = <String>{};
    for (final item in pages.expand((e) => e)) {
      final t = _itunesTrack(item, source);
      if (t == null || !seen.add(t.id)) continue;
      tracks.add(t);
    }
    return tracks;
  }

  static const Map<String, String> _itunesHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
    'Accept': 'application/json',
  };

  /// iTunes 单条结果 → 宿主曲目（id 就是 Apple 的 trackId）。
  MusicTrack? _itunesTrack(Map<String, dynamic> item, String source) {
    final id = '${item['trackId'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    final title = '${item['trackName'] ?? ''}'.trim();
    if (title.isEmpty) return null;
    final artist = '${item['artistName'] ?? ''}'.trim();
    final album = '${item['collectionName'] ?? ''}'.trim();
    // 封面：iTunes 只给 100x100，把尺寸段换成 600x600 直接拿大图。
    final artwork = '${item['artworkUrl100'] ?? ''}'.trim();
    final cover = artwork.isEmpty
        ? ''
        : artwork
              .replaceAll('100x100bb', '600x600bb')
              .replaceAll('100x100', '600x600');
    final ms = (item['trackTimeMillis'] as num?)?.toInt() ?? 0;
    return MusicTrack(
      id: id,
      source: source,
      title: title,
      artist: artist,
      album: album,
      cover: cover,
      duration: Duration(milliseconds: ms),
      extra: {
        'id': id,
        'hash': id,
        'name': title,
        'album': album,
        'singer': artist,
        'source': source,
      },
    );
  }

  /// Apple Music 专辑搜索：iTunes `entity=album`（多区并行）。
  ///
  /// 单曲搜索里能聚合出一部分专辑，但「专辑名搜专辑」经常聚合不出来
  /// （一张专辑只命中一两首歌时会被别的同名专辑挤掉），所以专辑 tab
  /// 直接问 iTunes 要专辑列表，点进去再用 collectionId 拉整张曲目。
  /// 区服同样多区合并：日系 / 华语 / 欧美专辑挂在不同区，
  /// 只查一个区会出现「明明有这张专辑却搜不到」。
  Future<List<AppleAlbum>> appleAlbums(
    String keyword, {
    int limit = 50,
  }) async {
    final pages = await Future.wait([
      for (final region in _appleRegions)
        _itunesQuery(
          country: region,
          term: keyword,
          entity: 'album',
          limit: limit,
        ),
    ]);
    final out = <AppleAlbum>[];
    final seen = <String>{};
    for (final item in pages.expand((e) => e)) {
      final id = '${item['collectionId'] ?? ''}'.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      final name = '${item['collectionName'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final artwork = '${item['artworkUrl100'] ?? ''}'.trim();
      out.add(
        AppleAlbum(
          id: id,
          name: name,
          artist: '${item['artistName'] ?? ''}'.trim(),
          cover: artwork.isEmpty
              ? null
              : artwork
                    .replaceAll('100x100bb', '600x600bb')
                    .replaceAll('100x100', '600x600'),
          trackCount: (item['trackCount'] as num?)?.toInt() ?? 0,
        ),
      );
    }
    return out;
  }

  /// 按 collectionId 拉整张专辑的曲目（iTunes lookup）。
  Future<List<MusicTrack>> appleAlbumTracks(
    String collectionId, {
    String source = 'am',
    int limit = 100,
  }) async {
    final id = collectionId.trim();
    if (id.isEmpty) return const <MusicTrack>[];
    final json = await http.getJson(
      'https://itunes.apple.com/lookup',
      query: {
        'id': id,
        'entity': 'song',
        'limit': '$limit',
        'country': 'hk',
      },
      headers: _itunesHeaders,
    );
    final root = _map(json);
    final results = root['results'];
    if (results is! List) return const <MusicTrack>[];
    final tracks = <MusicTrack>[];
    for (final raw in results.whereType<Map>()) {
      final item = raw.cast<String, dynamic>();
      // lookup 的第一条是专辑本身，没有 trackName，会被丢掉。
      final t = _itunesTrack(item, source);
      if (t != null) tracks.add(t);
    }
    return tracks;
  }

  // ------------------------------------------------------------------
  // 汽水
  // ------------------------------------------------------------------
  Future<List<MusicTrack>> _soda(
    String keyword,
    int page, {
    String source = 'sd',
  }) async {
    try {
      // 网关一次给一页，翻页就多要一些再切片，避免多一个参数把服务端搞乱。
      final all = await GuaziApi.instance.sodaSearch(keyword, limit: 20 * page);
      final start = (page - 1) * 20;
      if (start >= all.length) return const [];
      final end = (start + 20).clamp(0, all.length);
      return all
          .sublist(start, end)
          .map((e) {
            final id = '${e['songId'] ?? e['id'] ?? ''}'.trim();
            final cover = '${e['cover'] ?? e['pic'] ?? ''}'.trim();
            return MusicTrack(
              id: id,
              source: source,
              title: '${e['name'] ?? e['title'] ?? '未知歌曲'}',
              artist: '${e['singer'] ?? e['artist'] ?? ''}',
              album: '${e['album'] ?? ''}',
              cover: cover.isEmpty ? null : cover,
              duration: Duration(
                seconds: (e['interval'] as num?)?.toInt() ?? 0,
              ),
              // 插件侧按 musicInfo 取流：source 与 id 都要给全，
              // 墨澜的汽水后端只认自己的 `qs` 音源名。
              extra: <String, dynamic>{...e, 'songId': id, 'source': source},
            );
          })
          .where((t) => t.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------------
  // 酷我
  // ------------------------------------------------------------------
  Future<List<MusicTrack>> _kuwo(String keyword, int page) async {
    // 实测：search.kuwo.cn 返回的是「单引号伪 JSON」，直接当 JSON 解析必失败，
    // 这就是检测里「酷我音乐 无结果」的根因。这里按原文取回后再宽松解析。
    try {
      final uri = Uri.http('search.kuwo.cn', '/r.s', {
        'all': keyword,
        'ft': 'music',
        'itemset': 'web_2013',
        'client': 'kt',
        'pn': '${page - 1}',
        'rn': '20',
        'rformat': 'json',
        'encoding': 'utf8',
      });
      final raw = await http.getText(
        uri.toString(),
        headers: {
          'Referer': 'http://www.kuwo.cn/',
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
        },
      );
      final tracks = _parseKuwoLenient(raw);
      if (tracks.isNotEmpty) return tracks;
    } catch (_) {}
    return const [];
  }

  /// 解析 `{'abslist':[{...},{...}]}` 这种单引号格式。
  /// 注意：记录里含嵌套对象（如 'pay':{'download':...}），
  /// 不能用 `\{[^{}]*\}` 抓取，必须按花括号深度切分。
  /// 歌名字段是 NAME（不是 SONGNAME）。
  List<MusicTrack> _parseKuwoLenient(String raw) {
    final listStart = raw.indexOf("'abslist'");
    if (listStart < 0) return const [];
    final body = raw.substring(listStart);
    final records = <String>[];
    var depth = 0;
    var start = -1;
    for (var i = 0; i < body.length; i++) {
      final c = body[i];
      if (c == '{') {
        if (depth == 0) start = i;
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0 && start >= 0) {
          records.add(body.substring(start + 1, i));
          start = -1;
        }
      }
    }

    final field = RegExp(r"'([A-Za-z_0-9]+)'\s*:\s*'([^']*)'");
    final tracks = <MusicTrack>[];
    for (final record in records) {
      final map = <String, String>{};
      for (final f in field.allMatches(record)) {
        map[f.group(1)!] = (f.group(2) ?? '').trim();
      }
      final rid = (map['MUSICRID'] ?? map['DC_TARGETID'] ?? '')
          .replaceAll('MUSIC_', '')
          .trim();
      if (rid.isEmpty) continue;
      final name = (map['NAME'] ?? map['SONGNAME'] ?? '')
          .replaceAll('&nbsp;', ' ')
          .trim();
      final artist = (map['ARTIST'] ?? '').replaceAll('&nbsp;', ' ').trim();
      final album = (map['ALBUM'] ?? '').replaceAll('&nbsp;', ' ').trim();
      final duration = int.tryParse(map['DURATION'] ?? '') ?? 0;
      final shortPic = (map['web_albumpic_short'] ?? '').trim();
      tracks.add(
        MusicTrack(
          id: rid,
          source: 'kw',
          title: name.isEmpty ? '未知歌曲' : name,
          artist: artist,
          album: album,
          cover: shortPic.isEmpty
              ? null
              : 'https://img2.kuwo.cn/star/albumcover/$shortPic',
          duration: Duration(seconds: duration),
          extra: {
            'rid': rid,
            'musicrid': 'MUSIC_$rid',
            'id': rid,
            'songmid': rid,
            'hash': rid,
            'name': name,
            'singer': artist,
            'album': album,
            'source': 'kw',
          },
        ),
      );
    }
    return tracks;
  }

  // ------------------------------------------------------------------
  // 酷狗
  // ------------------------------------------------------------------
  Future<List<MusicTrack>> _kugou(String keyword, int page) async {
    // 主接口：song_search_v2 返回封面字段 Image，解决「搜得到歌没有封面」。
    try {
      final json = await http.getJson(
        'https://songsearch.kugou.com/song_search_v2',
        query: {
          'keyword': keyword,
          'page': '$page',
          'pagesize': '20',
          'platform': 'WebFilter',
          'userid': '-1',
          'clientver': '2000',
          'iscorrection': '1',
          'privilege_filter': '0',
          'filter': '10',
          'srcappid': '2919',
          'srcmid': '0',
          'token': '',
        },
        headers: {
          'Referer': 'https://www.kugou.com/',
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
        },
      );
      final lists = _map(_map(json)['data'])['lists'];
      final tracks = _parseKugouV2(lists);
      if (tracks.isNotEmpty) return tracks;
    } catch (_) {
      // 落到旧接口
    }

    final json = await http.getJson(
      'https://mobilecdn.kugou.com/api/v3/search/song',
      query: {
        'format': 'json',
        'keyword': keyword,
        'page': page,
        'pagesize': 20,
        'showtype': 1,
      },
      headers: {'User-Agent': 'Mozilla/5.0'},
    );
    final data = _map(_map(json)['data']);
    final list = data['info'];
    if (list is! List) return const [];

    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final hash = '${item['hash'] ?? ''}';
          final albumId = '${item['album_id'] ?? ''}';
          return MusicTrack(
            id: hash,
            source: 'kg',
            title: '${item['songname'] ?? item['filename'] ?? '未知歌曲'}',
            artist: '${item['singername'] ?? ''}',
            album: '${item['album_name'] ?? ''}',
            cover: albumId.isEmpty
                ? null
                : 'https://imge.kugou.com/stdmusic/240/$albumId.jpg',
            duration: Duration(
              seconds: (item['duration'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'hash': hash,
              'album_id': albumId,
              'audio_id': item['audio_id'],
              'songname': item['songname'],
              'singername': item['singername'],
              'source': 'kg',
            },
          );
        })
        .where((track) => track.id.isNotEmpty)
        .toList();
  }

  List<MusicTrack> _parseKugouV2(dynamic lists) {
    if (lists is! List) return const [];
    return lists
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final hash = '${item['FileHash'] ?? item['EMixSongID'] ?? ''}';
          final albumId = '${item['AlbumID'] ?? ''}';
          String? cover = '${item['Image'] ?? ''}'.trim();
          if (cover.contains('{size}')) {
            // 酷狗 v2 接口的 Image 是模板：.../stdmusic/{size}/2023xxx.jpg
            // 不替换 {size} 就是一条 404 链接 —— 这就是「搜得到歌没封面」的根因。
            cover = cover.replaceAll('{size}', '240');
          }
          if (cover.isEmpty) {
            cover = albumId.isEmpty
                ? null
                : 'https://imge.kugou.com/stdmusic/240/$albumId.jpg';
          } else if (!cover.startsWith('http')) {
            cover = 'https://imge.kugou.com/stdmusic/$cover';
          }
          if (cover != null && cover.startsWith('http://')) {
            cover = cover.replaceFirst('http://', 'https://');
          }
          return MusicTrack(
            id: hash,
            source: 'kg',
            title: '${item['SongName'] ?? '未知歌曲'}',
            artist: '${item['SingerName'] ?? ''}',
            album: '${item['AlbumName'] ?? ''}',
            cover: cover,
            duration: Duration(
              seconds: (item['Duration'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'hash': hash,
              'album_id': albumId,
              'audio_id': item['Audioid'] ?? item['AudioID'],
              'songname': item['SongName'],
              'singername': item['SingerName'],
              'source': 'kg',
            },
          );
        })
        .where((track) => track.id.isNotEmpty)
        .toList();
  }

  // ------------------------------------------------------------------
  // QQ 音乐
  // ------------------------------------------------------------------
  Future<List<MusicTrack>> _qq(String keyword, int page) async {
    final json = await http.getJson(
      'https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp',
      query: {
        'format': 'json',
        'p': '$page',
        'n': '20',
        'w': keyword,
        'new_json': '1',
      },
      headers: {
        'Referer': 'https://y.qq.com/',
        'Origin': 'https://y.qq.com',
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
      },
    );
    final data = _map(json)['data'];
    final list = _map(_map(data)['song'])['list'];
    if (list is! List) return const [];

    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final albumNode = _map(item['album']);
          final mid = '${item['songmid'] ?? item['mid'] ?? ''}';
          final albumMid = '${item['albummid'] ?? albumNode['mid'] ?? ''}';
          final singers = item['singer'];
          final artist = singers is List
              ? singers
                    .whereType<Map>()
                    .map((e) => '${e['name'] ?? ''}')
                    .where((e) => e.isNotEmpty)
                    .join(' / ')
              : '';
          return MusicTrack(
            id: mid,
            source: 'tx',
            title:
                '${item['songname'] ?? item['name'] ?? item['title'] ?? '未知歌曲'}',
            artist: artist,
            album: '${item['albumname'] ?? albumNode['name'] ?? ''}',
            cover: albumMid.isEmpty
                ? null
                : 'https://y.gtimg.cn/music/photo_new/T002R150x150M000$albumMid.jpg',
            duration: Duration(
              seconds: (item['interval'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'songmid': mid,
              'hash': mid,
              'albumMid': albumMid,
              'strMediaMid': '${_map(item['file'])['media_mid'] ?? mid}',
              'source': 'tx',
            },
          );
        })
        .where((track) => track.id.isNotEmpty)
        .toList();
  }

  // ------------------------------------------------------------------
  // 网易云
  // ------------------------------------------------------------------
  Future<List<MusicTrack>> _netease(String keyword, int page) async {
    // 首选的 cloudsearch 接口：/api/search/get/web 只回 picId（没有 picUrl），
    // 封面必挂；cloudsearch 直接给 al.picUrl，一次请求就能拿到封面。
    try {
      final cloud = await http.getJson(
        'https://music.163.com/api/cloudsearch/pc',
        query: {
          's': keyword,
          'type': '1',
          'limit': '30',
          'offset': '${(page - 1) * 30}',
        },
        headers: {
          'Referer': 'https://music.163.com/',
          'Cookie': 'appver=2.0.2; os=pc;',
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
        },
      );
      final songs = _map(_map(cloud)['result'])['songs'];
      if (songs is List && songs.isNotEmpty) {
        final tracks = <MusicTrack>[];
        for (final raw in songs.whereType<Map>()) {
          final item = raw.cast<String, dynamic>();
          final id = '${item['id'] ?? ''}';
          if (id.isEmpty) continue;
          final ar = item['ar'];
          final artist = ar is List
              ? ar
                    .whereType<Map>()
                    .map((e) => '${e['name'] ?? ''}')
                    .where((e) => e.isNotEmpty)
                    .join(' / ')
              : '';
          final al = _map(item['al']);
          final cover = _pickCover(item, al);
          tracks.add(
            MusicTrack(
              id: id,
              source: 'wy',
              title: '${item['name'] ?? '未知歌曲'}',
              artist: artist,
              album: '${al['name'] ?? ''}',
              cover: cover,
              duration: Duration(
                milliseconds:
                    (item['dt'] as num?)?.toInt() ??
                    (item['duration'] as num?)?.toInt() ??
                    0,
              ),
              extra: {
                'id': id,
                'hash': id,
                'name': item['name'],
                'album': al['name'],
                'singer': artist,
                'source': 'wy',
              },
            ),
          );
        }
        if (tracks.isNotEmpty) return tracks;
      }
    } catch (_) {
      // 落到旧搜索接口
    }

    final json = await http.getJson(
      'https://music.163.com/api/search/get/web',
      query: {
        's': keyword,
        'type': '1',
        'offset': '${(page - 1) * 50}',
        'limit': '50',
        'total': 'true',
      },
      headers: {
        'Referer': 'https://music.163.com/',
        'Cookie': 'appver=2.0.2; os=pc;',
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
      },
    );
    final result = _map(_map(json)['result'])['songs'];
    if (result is! List) return const [];

    return result
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final id = '${item['id'] ?? ''}';
          final artists = item['artists'] ?? item['ar'];
          final artist = artists is List
              ? artists
                    .whereType<Map>()
                    .map((e) => '${e['name'] ?? ''}')
                    .where((e) => e.isNotEmpty)
                    .join(' / ')
              : '';
          final album = _map(item['album'] ?? item['al']);
          // 网易云 / 酷狗等返回的封面字段不统一，且常是 http://，
          // 多字段回退 + 统一升级 https，避免「搜索有歌无封面」。
          final cover = _pickCover(item, album);
          return MusicTrack(
            id: id,
            source: 'wy',
            title: '${item['name'] ?? '未知歌曲'}',
            artist: artist,
            album: '${album['name'] ?? ''}',
            cover: cover is String ? cover : null,
            duration: Duration(
              milliseconds: ((item['duration'] as num?) ?? 0).toInt(),
            ),
            extra: {'id': id, 'hash': id, 'name': item['name'], 'source': 'wy'},
          );
        })
        .where((track) => track.id.isNotEmpty)
        .toList();
  }

  Map<String, dynamic> _map(dynamic value) {
    if (value is Map) return value.cast<String, dynamic>();
    return const {};
  }
}

Map<String, dynamic> _asMap(dynamic value) =>
    value is Map ? value.cast<String, dynamic>() : const <String, dynamic>{};

String? _pickCover(Map item, Map album) {
  final candidates = <dynamic>[
    album['picUrl'],
    album['blurPicUrl'],
    album['img1v1Url'],
    item['picUrl'],
    item['cover'],
    item['img1v1Url'],
    _asMap(item['artist'])['img1v1Url'],
    _asMap(album['artist'])['img1v1Url'],
  ];
  for (final value in candidates) {
    if (value is String && value.trim().isNotEmpty) {
      final url = value.trim();
      return url.startsWith('http://')
          ? url.replaceFirst('http://', 'https://')
          : url;
    }
  }
  return null;
}

/// Apple Music 专辑条目（iTunes 专辑搜索结果）。
class AppleAlbum {
  const AppleAlbum({
    required this.id,
    required this.name,
    this.artist = '',
    this.cover,
    this.trackCount = 0,
  });

  /// iTunes collectionId：拉整张曲目时用它。
  final String id;
  final String name;
  final String artist;
  final String? cover;
  final int trackCount;

  String get title => artist.isEmpty ? name : '$name · $artist';
}
