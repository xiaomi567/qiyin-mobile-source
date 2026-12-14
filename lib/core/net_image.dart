/// 网络图片统一请求头。
///
/// 网易云 CDN（p1/p2/p3.music.126.net）对 `Dart/x.y (dart:io)` 这类
/// User-Agent 直接返回 403，而 Flutter 的 `CachedNetworkImage` / `Image.network`
/// 默认就是 Dart UA —— 于是歌单海报、专辑封面在真机上全变灰。
/// 这里统一带上浏览器 UA（+ 网易云 Referer），保证和浏览器 / 首页接口同源可加载。
library;

const String kBrowserUserAgent =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

bool isNeteaseImage(String url) =>
    url.contains('music.126.net') ||
    url.contains('126.net') ||
    url.contains('music.163.com');

/// 给图片 URL 配上可用的请求头。非网易云图也统一用浏览器 UA，避免其它 CDN 同类风控。
Map<String, String> imageHeaders(String url) => {
      'User-Agent': kBrowserUserAgent,
      'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      if (isNeteaseImage(url)) 'Referer': 'https://music.163.com/',
      // 酷狗图片 CDN 不带 Referer 会 403（榜单卡封面全灰就是这个原因）
      if (url.contains('kugou.com')) 'Referer': 'https://www.kugou.com/',
      // QQ 封面主域名是 y.gtimg.cn / y.qq.com。以前写成「含 qq.com 就加」，
      // 会把 i.qq.com、第三方图床也套上 y.qq.com 的 Referer，部分 CDN 直接 403，
      // 表现就是「封面一片灰」。这里只认真正的封面域名。
      if (url.contains('gtimg.cn') ||
          url.contains('y.qq.com') ||
          url.contains('i.y.qq.com'))
        'Referer': 'https://y.qq.com/',
      // 咪咕：图床对空 Referer 的请求偶尔 403（封面偶尔整页空白）。
      if (url.contains('migu.cn')) 'Referer': 'https://music.migu.cn/',
    };

/// 网易云封面统一补尺寸参数：原图偶尔过大超时，带 param 的缩略图更稳。
///
/// 顺手把所有平台的大图**统一压到列表够用的尺寸**（用户要求：别为了
/// 一张 48px 的列表封面去缓存 60~120KB 的大图）：
///   · 网易云 param=500y500 / 600y600 → 240y240（约 60KB → 12KB）
///   · QQ    T002R300x300 / R500x500 → R150x150（33KB → 11KB）
///   · 汽水  抖音图 crop-center:300:300 → 200:200（21KB → 11KB）
///   · Apple 600x600bb → 300x300bb
String normalizeCoverUrl(String url) {
  var cover = url.trim();
  if (cover.isEmpty) return cover;
  if (cover.startsWith('http://')) {
    // 只对确认支持 https 的图床升级协议：以前是无条件 http→https，
    // 少数小图床 / 自建 CDN 没有 https 或证书过期，升级后直接加载失败，
    // 表现就是「有封面的歌也全是灰块」。不在名单里的保持原协议。
    const httpsOk = <String>[
      'music.126.net',
      '126.net',
      'music.163.com',
      'qq.com',
      'gtimg.cn',
      'douyinpic.com',
      'douyincdn.com',
      'mzstatic.com',
      'kugou.com',
      'migu.cn',
      'bilibili.com',
      'hdslb.com',
    ];
    if (httpsOk.any(cover.contains)) {
      cover = cover.replaceFirst('http://', 'https://');
    }
  }
  // 网易云
  if (cover.contains('music.126.net')) {
    if (cover.contains('param=')) {
      cover = cover.replaceAll(RegExp(r'param=\d+y\d+'), 'param=240y240');
    } else {
      cover = cover.contains('?')
          ? '$cover&param=240y240'
          : '$cover?param=240y240';
    }
  }
  // QQ 音乐
  if (cover.contains('y.qq.com') || cover.contains('y.gtimg.cn')) {
    cover = cover.replaceAll(RegExp(r'R\d+x\d+M000'), 'R150x150M000');
  }
  // 汽水（抖音图床）
  if (cover.contains('douyinpic.com')) {
    cover = cover.replaceAll(
      RegExp(r'crop-center:\d+:\d+'),
      'crop-center:200:200',
    );
  }
  // Apple Music
  if (cover.contains('mzstatic.com')) {
    cover = cover.replaceAll(RegExp(r'\d+x\d+bb'), '300x300bb');
  }
  return cover;
}
