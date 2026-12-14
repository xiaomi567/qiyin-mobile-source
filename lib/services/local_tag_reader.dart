import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 从本地音频文件里直接解析标签（纯 Dart，不依赖原生通道）。
///
/// 支持：
///   - MP3 / 带 ID3 头的其它格式：ID3v2.2/2.3/2.4 的 TIT2 / TPE1 / TALB / APIC / USLT，兜底 ID3v1
///   - FLAC：Vorbis Comment（TITLE / ARTIST / ALBUM / LYRICS）+ PICTURE 块
///   - M4A / MP4：ilst 里的 ©nam / ©ART / ©alb / covr / ©lyr
///
/// 只读文件头（必要时补读文件尾），不做全文件解码，滚动到哪读到哪。
class LocalTags {
  const LocalTags({
    this.title,
    this.artist,
    this.album,
    this.lyrics,
    this.cover,
    this.sampleRate = 0,
    this.bitsPerSample = 0,
  });

  final String? title;
  final String? artist;
  final String? album;

  /// 内嵌歌词原文（LRC / 纯文本）
  final String? lyrics;

  /// 内嵌封面（JPEG / PNG 原始字节）
  final Uint8List? cover;

  /// 采样率（Hz），读不到为 0。目前从 FLAC 的 STREAMINFO 里取。
  final int sampleRate;

  /// 位深（bit），读不到为 0。
  final int bitsPerSample;
}

class LocalTagReader {
  LocalTagReader._();

  static const int _headCap = 4 * 1024 * 1024;

  /// 同一文件的解析结果缓存（封面 + 歌词共用一次读取）
  static final Map<String, LocalTags?> _cache = <String, LocalTags?>{};
  static final Map<String, Future<LocalTags?>> _inflight =
      <String, Future<LocalTags?>>{};

  static void forget(String path) => _cache.remove(path);

  static Future<LocalTags?> read(String path) {
    if (path.isEmpty) return Future<LocalTags?>.value();
    if (_cache.containsKey(path)) return Future<LocalTags?>.value(_cache[path]);
    final running = _inflight[path];
    if (running != null) return running;
    final future = _read(path).then((v) {
      _cache[path] = v;
      _inflight.remove(path);
      return v;
    }).catchError((Object _) {
      _cache[path] = null;
      _inflight.remove(path);
      return null;
    });
    _inflight[path] = future;
    return future;
  }

  static Future<LocalTags?> _read(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final len = await raf.length();
      if (len < 16) return null;
      final headLen = len < _headCap ? len : _headCap;
      final head = await raf.read(headLen);
      final ext = _ext(path);

      LocalTags? tags;
      if (_hasId3(head)) {
        tags = _parseId3v2(head);
      } else if (head.length > 4 &&
          head[0] == 0x66 &&
          head[1] == 0x4C &&
          head[2] == 0x61 &&
          head[3] == 0x43) {
        tags = _parseFlac(head);
      } else if (ext == 'm4a' || ext == 'mp4' || ext == 'm4b' || ext == 'aac') {
        tags = _parseMp4(head);
        // moov 在文件尾的 m4a：补读尾部再试一次
        if (tags == null && len > headLen) {
          final tailLen = len < _headCap ? len : _headCap;
          await raf.setPosition(len - tailLen);
          tags = _parseMp4(await raf.read(tailLen));
        }
      }
      // ID3v1 兜底（老 MP3 常只有尾部 128 字节标签）
      if (tags == null || (tags.title == null && tags.artist == null)) {
        final v1 = await _parseId3v1(raf, len);
        if (v1 != null) {
          final old = tags;
          tags = LocalTags(
            title: _empty(old?.title) ? v1.title : old?.title,
            artist: _empty(old?.artist) ? v1.artist : old?.artist,
            album: _empty(old?.album) ? v1.album : old?.album,
            lyrics: old?.lyrics,
            cover: old?.cover,
          );
        }
      }
      return tags;
    } catch (_) {
      return null;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  static String _ext(String path) {
    final i = path.lastIndexOf('.');
    return i < 0 ? '' : path.substring(i + 1).toLowerCase();
  }

  static bool _empty(String? s) => s == null || s.trim().isEmpty;

  // ---------------- ID3 ----------------

  static bool _hasId3(Uint8List b) =>
      b.length > 10 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33;

  static int _syncsafe(Uint8List b, int off) {
    if (off + 4 > b.length) return 0;
    return ((b[off] & 0x7F) << 21) |
        ((b[off + 1] & 0x7F) << 14) |
        ((b[off + 2] & 0x7F) << 7) |
        (b[off + 3] & 0x7F);
  }

  static int _be32(Uint8List b, int off) {
    if (off + 4 > b.length) return 0;
    return (b[off] << 24) | (b[off + 1] << 16) | (b[off + 2] << 8) | b[off + 3];
  }

  static int _le32(Uint8List b, int off) {
    if (off + 4 > b.length) return 0;
    return b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);
  }

  static LocalTags? _parseId3v2(Uint8List b) {
    final ver = b[3];
    final flags = b[5];
    final size = _syncsafe(b, 6);
    if (size <= 0) return null;
    var off = 10;
    if ((flags & 0x40) != 0 && off + 4 <= b.length) {
      final exSize = ver >= 4 ? _syncsafe(b, off) : _be32(b, off);
      off += exSize + (ver >= 4 ? 4 : 4);
    }
    final end = (10 + size).clamp(0, b.length);
    final v4 = ver >= 4;
    String? title;
    String? artist;
    String? album;
    String? lyrics;
    Uint8List? cover;

    while (off + 10 <= end) {
      final id = String.fromCharCodes(b.sublist(off, off + 4));
      if (!RegExp(r'^[A-Z0-9]{4}$').hasMatch(id)) break;
      final fsize = v4 ? _syncsafe(b, off + 4) : _be32(b, off + 4);
      if (fsize <= 0 || off + 10 + fsize > b.length) break;
      final body = Uint8List.sublistView(b, off + 10, off + 10 + fsize);
      switch (id) {
        case 'TIT2':
          title ??= _id3Text(body);
          break;
        case 'TPE1':
          artist ??= _id3Text(body);
          break;
        case 'TALB':
          album ??= _id3Text(body);
          break;
        case 'USLT':
          lyrics ??= _uslt(body);
          break;
        case 'APIC':
          cover ??= _apic(body);
          break;
        case 'PIC':
          cover ??= _apicV22(body);
          break;
      }
      off += 10 + fsize;
    }
    if (title == null && artist == null && album == null && cover == null) {
      return null;
    }
    return LocalTags(
      title: _clean(title),
      artist: _clean(artist),
      album: _clean(album),
      lyrics: _clean(lyrics),
      cover: cover,
    );
  }

  static String? _clean(String? s) {
    if (s == null) return null;
    final t = s.replaceAll('\u0000', '').trim();
    return t.isEmpty ? null : t;
  }

  static String _decodeText(int enc, Uint8List d) {
    if (d.isEmpty) return '';
    switch (enc) {
      case 1:
        if (d.length >= 2 && d[0] == 0xFF && d[1] == 0xFE) {
          return _utf16(d, 2, little: true);
        }
        if (d.length >= 2 && d[0] == 0xFE && d[1] == 0xFF) {
          return _utf16(d, 2, little: false);
        }
        return _utf16(d, 0, little: true);
      case 2:
        return _utf16(d, 0, little: false);
      case 3:
        return utf8.decode(d, allowMalformed: true);
      default:
        return latin1.decode(d, allowInvalid: true);
    }
  }

  static String _utf16(Uint8List d, int start, {required bool little}) {
    final codes = <int>[];
    for (var i = start; i + 1 < d.length; i += 2) {
      final c = little ? (d[i] | (d[i + 1] << 8)) : ((d[i] << 8) | d[i + 1]);
      if (c == 0) break;
      codes.add(c);
    }
    return String.fromCharCodes(codes);
  }

  static String _id3Text(Uint8List body) {
    if (body.isEmpty) return '';
    return _decodeText(body[0], Uint8List.sublistView(body, 1));
  }

  static String? _uslt(Uint8List body) {
    if (body.length < 5) return null;
    final enc = body[0];
    var i = 4; // 编码(1) + 语言(3)
    // 跳过内容描述
    if (enc == 1 || enc == 2) {
      while (i + 1 < body.length && !(body[i] == 0 && body[i + 1] == 0)) {
        i += 2;
      }
      i += 2;
    } else {
      while (i < body.length && body[i] != 0) {
        i++;
      }
      i++;
    }
    if (i >= body.length) return null;
    return _decodeText(enc, Uint8List.sublistView(body, i));
  }

  static Uint8List? _apic(Uint8List body) {
    if (body.length < 4) return null;
    final enc = body[0];
    var i = 1;
    // mime（以 0 结尾）
    while (i < body.length && body[i] != 0) {
      i++;
    }
    i++; // 跳过 0
    i++; // 图片类型
    // 描述
    if (enc == 1 || enc == 2) {
      while (i + 1 < body.length && !(body[i] == 0 && body[i + 1] == 0)) {
        i += 2;
      }
      i += 2;
    } else {
      while (i < body.length && body[i] != 0) {
        i++;
      }
      i++;
    }
    return _imageFrom(body, i);
  }

  static Uint8List? _apicV22(Uint8List body) {
    if (body.length < 6) return null;
    var i = 1 + 3; // 编码 + 3 字节图片格式
    i++; // 图片类型
    while (i < body.length && body[i] != 0) {
      i++;
    }
    i++;
    return _imageFrom(body, i);
  }

  /// 从 [start] 起找图片数据起点（JPEG/PNG 魔数），避免描述串长度算错时整块报废。
  static Uint8List? _imageFrom(Uint8List b, int start) {
    if (start < 0) start = 0;
    for (var i = start; i + 3 < b.length; i++) {
      final jpeg = b[i] == 0xFF && b[i + 1] == 0xD8;
      final png = b[i] == 0x89 && b[i + 1] == 0x50 && b[i + 2] == 0x4E;
      if (jpeg || png) {
        if (b.length - i < 1024) return null;
        return Uint8List.sublistView(b, i);
      }
    }
    return null;
  }

  static Future<LocalTags?> _parseId3v1(RandomAccessFile raf, int len) async {
    if (len < 128) return null;
    try {
      await raf.setPosition(len - 128);
      final b = await raf.read(128);
      if (b.length < 128 || b[0] != 0x54 || b[1] != 0x41 || b[2] != 0x47) {
        return null;
      }
      String read(int start, int count) {
        final bytes = <int>[];
        for (var i = start; i < start + count; i++) {
          if (b[i] == 0) break;
          bytes.add(b[i]);
        }
        final s = latin1.decode(bytes, allowInvalid: true).trim();
        return s;
      }

      final title = read(3, 30);
      final artist = read(33, 30);
      final album = read(63, 30);
      if (title.isEmpty && artist.isEmpty) return null;
      return LocalTags(
        title: _clean(title),
        artist: _clean(artist),
        album: _clean(album),
      );
    } catch (_) {
      return null;
    }
  }

  // ---------------- FLAC ----------------

  static LocalTags? _parseFlac(Uint8List b) {
    var off = 4;
    String? title;
    String? artist;
    String? album;
    String? lyrics;
    Uint8List? cover;
    var sampleRate = 0;
    var bitsPerSample = 0;
    while (off + 4 <= b.length) {
      final header = b[off];
      final last = (header & 0x80) != 0;
      final type = header & 0x7F;
      final len = (b[off + 1] << 16) | (b[off + 2] << 8) | b[off + 3];
      final start = off + 4;
      final end = start + len;
      if (len < 0 || end > b.length) break;
      if (type == 0 && len >= 18) {
        // STREAMINFO：第 10 字节起是
        // 20bit 采样率 | 3bit 声道-1 | 5bit 位深-1 | 36bit 总采样数
        final b0 = b[start + 10];
        final b1 = b[start + 11];
        final b2 = b[start + 12];
        final b3 = b[start + 13];
        sampleRate = (b0 << 12) | (b1 << 4) | (b2 >> 4);
        bitsPerSample = (((b2 & 0x01) << 4) | (b3 >> 4)) + 1;
      } else if (type == 4) {
        // Vorbis comment
        var p = start;
        final vendorLen = _le32(b, p);
        p += 4 + vendorLen;
        final count = _le32(b, p);
        p += 4;
        for (var i = 0; i < count && p + 4 <= end; i++) {
          final n = _le32(b, p);
          p += 4;
          if (n < 0 || p + n > end) break;
          final entry = utf8.decode(
            Uint8List.sublistView(b, p, p + n),
            allowMalformed: true,
          );
          p += n;
          final eq = entry.indexOf('=');
          if (eq <= 0) continue;
          final k = entry.substring(0, eq).toUpperCase();
          final v = entry.substring(eq + 1).trim();
          if (v.isEmpty) continue;
          switch (k) {
            case 'TITLE':
              title ??= v;
              break;
            case 'ARTIST':
              artist ??= v;
              break;
            case 'ALBUM':
              album ??= v;
              break;
            case 'LYRICS':
            case 'UNSYNCEDLYRICS':
            case 'UNSYNCED LYRICS':
              lyrics ??= v;
              break;
          }
        }
      } else if (type == 6) {
        // PICTURE
        var p = start;
        p += 4; // 图片类型
        if (p + 4 <= end) {
          final mimeLen = _be32(b, p);
          p += 4 + mimeLen;
        }
        if (p + 4 <= end) {
          final descLen = _be32(b, p);
          p += 4 + descLen;
        }
        p += 16; // 宽/高/色深/索引色
        if (p + 4 <= end) {
          final dataLen = _be32(b, p);
          p += 4;
          if (dataLen > 0 && p + dataLen <= end) {
            cover ??= Uint8List.sublistView(b, p, p + dataLen);
          }
        }
      }
      if (last) break;
      off = end;
    }
    if (title == null && artist == null && cover == null && sampleRate == 0) {
      return null;
    }
    return LocalTags(
      title: _clean(title),
      artist: _clean(artist),
      album: _clean(album),
      lyrics: _clean(lyrics),
      cover: cover,
      sampleRate: sampleRate,
      bitsPerSample: bitsPerSample,
    );
  }

  // ---------------- MP4 / M4A ----------------

  static LocalTags? _parseMp4(Uint8List b) {
    final idx = _indexOf(b, 'ilst'.codeUnits);
    if (idx < 0) return null;
    var off = idx + 4;
    String? title;
    String? artist;
    String? album;
    String? lyrics;
    Uint8List? cover;

    while (off + 8 <= b.length) {
      final size = _be32(b, off);
      if (size < 8 || off + size > b.length) break;
      final type = String.fromCharCodes(b.sublist(off + 4, off + 8));
      var p = off + 8;
      final endOff = off + size;
      while (p + 8 <= endOff) {
        final dsize = _be32(b, p);
        if (dsize < 8 || p + dsize > endOff) break;
        final dtype = String.fromCharCodes(b.sublist(p + 4, p + 8));
        if (dtype == 'data' && p + 16 <= p + dsize) {
          final payload = Uint8List.sublistView(b, p + 16, p + dsize);
          if (type == 'covr') {
            cover ??= payload;
          } else {
            final text = utf8.decode(payload, allowMalformed: true).trim();
            if (text.isNotEmpty) {
              switch (type) {
                case '\u00A9nam':
                  title ??= text;
                  break;
                case '\u00A9ART':
                  artist ??= text;
                  break;
                case '\u00A9alb':
                  album ??= text;
                  break;
                case '\u00A9lyr':
                  lyrics ??= text;
                  break;
              }
            }
          }
          break;
        }
        p += dsize;
      }
      off += size;
    }
    if (title == null && artist == null && cover == null) return null;
    return LocalTags(
      title: _clean(title),
      artist: _clean(artist),
      album: _clean(album),
      lyrics: _clean(lyrics),
      cover: cover,
    );
  }

  static int _indexOf(Uint8List b, List<int> pattern) {
    final first = pattern[0];
    for (var i = 0; i + pattern.length <= b.length; i++) {
      if (b[i] != first) continue;
      var ok = true;
      for (var j = 1; j < pattern.length; j++) {
        if (b[i + j] != pattern[j]) {
          ok = false;
          break;
        }
      }
      if (ok) return i;
    }
    return -1;
  }
}
