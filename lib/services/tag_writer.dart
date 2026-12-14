import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 把歌词与封面写进音频文件本身（内嵌标签）。
///
/// 以前下载只会在旁边放一个同名 `.lrc` 和 `covers/*.jpg`：
/// 换设备、发微信、拷进车载 U 盘，歌词和封面全没了，还多两个零散文件。
///
/// 现在按**真实容器**分别写（扩展名靠不住：很多直链没有后缀，
/// 汽水 / Apple Music 的 m4a 还会被猜成 mp3）：
///   · mp3 / aac(ADTS) → ID3v2.3（TIT2 / TPE1 / TALB / USLT / APIC）
///   · flac            → VorbisComment（LYRICS / TITLE / ARTIST / ALBUM）+ PICTURE
///   · m4a / mp4 / m4b → iTunes ilst（©nam / ©ART / ©alb / ©lyr / covr）
///   · wav             → RIFF 里的 `id3 ` 块（内嵌标准 ID3v2.3）
///   · ogg / opus / ape / wv → 容器结构不支持安全追加，保留旁挂 .lrc
///
/// 全部走「临时文件 + rename」：中途失败原文件不会被破坏。
class TagWriter {
  const TagWriter._();

  /// 写入标签。返回 true 表示文件已被改写。
  static Future<bool> embed({
    required String path,
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) async {
    final kind = await _sniff(path);
    try {
      switch (kind) {
        case _Container.mp3:
        case _Container.aac:
          return await _embedId3(
            path: path,
            title: title,
            artist: artist,
            album: album,
            lyrics: lyrics,
            cover: cover,
          );
        case _Container.flac:
          return await _embedFlac(
            path: path,
            title: title,
            artist: artist,
            album: album,
            lyrics: lyrics,
            cover: cover,
          );
        case _Container.mp4:
          return await _embedMp4(
            path: path,
            title: title,
            artist: artist,
            album: album,
            lyrics: lyrics,
            cover: cover,
          );
        case _Container.wav:
          return await _embedWav(
            path: path,
            title: title,
            artist: artist,
            album: album,
            lyrics: lyrics,
            cover: cover,
          );
        case _Container.unknown:
          return false;
      }
    } catch (_) {
      // 任何异常都当作「本次没写成功」：旁挂的 .lrc / 封面还在，不影响播放。
      return false;
    }
  }

  /// 按文件头判断真实容器（读 16 字节，别信扩展名）。
  static Future<_Container> _sniff(String path) async {
    Uint8List head;
    try {
      final raf = await File(path).open(mode: FileMode.read);
      try {
        head = await raf.read(16);
      } finally {
        await raf.close();
      }
    } catch (_) {
      head = Uint8List(0);
    }
    if (head.length >= 3 &&
        head[0] == 0x49 &&
        head[1] == 0x44 &&
        head[2] == 0x33) {
      return _Container.mp3; // ID3 开头：mp3 或带 ID3 的 aac
    }
    if (head.length >= 4 &&
        head[0] == 0x66 &&
        head[1] == 0x4C &&
        head[2] == 0x61 &&
        head[3] == 0x43) {
      return _Container.flac;
    }
    if (head.length >= 12 &&
        head[4] == 0x66 &&
        head[5] == 0x74 &&
        head[6] == 0x79 &&
        head[7] == 0x70) {
      return _Container.mp4;
    }
    if (head.length >= 12 &&
        head[0] == 0x52 &&
        head[1] == 0x49 &&
        head[2] == 0x46 &&
        head[3] == 0x46 &&
        head[8] == 0x57 &&
        head[9] == 0x41 &&
        head[10] == 0x56 &&
        head[11] == 0x45) {
      return _Container.wav;
    }
    if (head.length >= 2 && head[0] == 0xFF && (head[1] & 0xF6) == 0xF0) {
      return _Container.aac; // ADTS
    }
    if (head.length >= 4 && head[0] == 0x4F && head[1] == 0x67 && head[2] == 0x67) {
      return _Container.unknown; // ogg / opus
    }
    // 头部读不到（加密 / 特殊容器）：按扩展名兜一层
    final lower = path.toLowerCase();
    if (lower.endsWith('.mp3')) return _Container.mp3;
    if (lower.endsWith('.flac')) return _Container.flac;
    if (lower.endsWith('.m4a') || lower.endsWith('.mp4')) {
      return _Container.mp4;
    }
    if (lower.endsWith('.wav')) return _Container.wav;
    if (lower.endsWith('.aac')) return _Container.aac;
    return _Container.unknown;
  }

  // ------------------------------------------------------- MP3 / AAC (ID3)

  static Future<bool> _embedId3({
    required String path,
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) async {
    final file = File(path);
    final raf = await file.open(mode: FileMode.read);
    late final int audioStart;
    try {
      final head = await raf.read(10);
      var start = 0;
      if (head.length >= 10 &&
          head[0] == 0x49 &&
          head[1] == 0x44 &&
          head[2] == 0x33) {
        final size = (head[6] & 0x7f) << 21 |
            (head[7] & 0x7f) << 14 |
            (head[8] & 0x7f) << 7 |
            (head[9] & 0x7f);
        start = 10 + size;
        // 带 footer 的 v2.4
        if ((head[5] & 0x10) != 0) start += 10;
      }
      audioStart = start;
    } catch (_) {
      await raf.close();
      rethrow;
    }

    final frames = <List<int>>[];
    void text(String id, String? value) {
      final v = (value ?? '').trim();
      if (v.isEmpty) return;
      frames.add(_id3Text(id, v));
    }

    text('TIT2', title);
    text('TPE1', artist);
    text('TALB', album);
    final lrc = (lyrics ?? '').trim();
    if (lrc.isNotEmpty) frames.add(_id3Uslt(lrc));
    if (cover != null && cover.length > 512) frames.add(_id3Apic(cover));

    if (frames.isEmpty) {
      await raf.close();
      return false;
    }

    final body = <int>[];
    for (final f in frames) {
      body.addAll(f);
    }
    final tag = <int>[
      0x49, 0x44, 0x33, // ID3
      3, 0, // v2.3
      0, // flags
      ..._syncSafe(body.length),
      ...body,
    ];

    // ADTS / 无 tag 的 mp3：新 tag 直接顶到文件最前面，音频原样后移。
    await _rewrite(file, raf, audioStart, tag);
    return true;
  }

  static List<int> _id3Text(String id, String value) {
    // encoding=1 → UTF-16 with BOM，兼容性最好（中文 / emoji 都不出错）
    final payload = <int>[1, 0xFF, 0xFE, ..._utf16le(value)];
    return _id3Frame(id, payload);
  }

  static List<int> _id3Uslt(String lyrics) {
    // encoding=1 / 语言 'chi' / 空描述 / 正文
    final payload = <int>[
      1,
      0x63, 0x68, 0x69, // 'chi'
      0xFF, 0xFE, 0x00, 0x00, // 空描述
      0xFF, 0xFE, ..._utf16le(lyrics),
    ];
    return _id3Frame('USLT', payload);
  }

  static List<int> _id3Apic(Uint8List cover) {
    // encoding=0（latin1）/ mime / type=3（front cover）/ 空描述 / 图片数据
    final isPng = cover.length > 8 &&
        cover[0] == 0x89 &&
        cover[1] == 0x50 &&
        cover[2] == 0x4E &&
        cover[3] == 0x47;
    final mime = isPng ? 'image/png' : 'image/jpeg';
    final payload = <int>[
      0,
      ...ascii.encode(mime),
      0,
      3,
      0, // 空描述
      ...cover,
    ];
    return _id3Frame('APIC', payload);
  }

  static List<int> _id3Frame(String id, List<int> payload) {
    final n = payload.length;
    return <int>[
      ...ascii.encode(id),
      (n >> 24) & 0xFF,
      (n >> 16) & 0xFF,
      (n >> 8) & 0xFF,
      n & 0xFF,
      0,
      0, // flags
      ...payload,
    ];
  }

  static List<int> _syncSafe(int n) => <int>[
        (n >> 21) & 0x7f,
        (n >> 14) & 0x7f,
        (n >> 7) & 0x7f,
        n & 0x7f,
      ];

  static List<int> _utf16le(String s) {
    final out = <int>[];
    for (final unit in s.codeUnits) {
      out.add(unit & 0xFF);
      out.add((unit >> 8) & 0xFF);
    }
    return out;
  }

  static List<int> _buildId3Tag({
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) {
    final frames = <List<int>>[];
    void text(String id, String? value) {
      final v = (value ?? '').trim();
      if (v.isEmpty) return;
      frames.add(_id3Text(id, v));
    }

    text('TIT2', title);
    text('TPE1', artist);
    text('TALB', album);
    final lrc = (lyrics ?? '').trim();
    if (lrc.isNotEmpty) frames.add(_id3Uslt(lrc));
    if (cover != null && cover.length > 512) frames.add(_id3Apic(cover));
    if (frames.isEmpty) return const <int>[];

    final body = <int>[];
    for (final f in frames) {
      body.addAll(f);
    }
    return <int>[
      0x49, 0x44, 0x33,
      3, 0,
      0,
      ..._syncSafe(body.length),
      ...body,
    ];
  }

  // --------------------------------------------------------------- FLAC

  static Future<bool> _embedFlac({
    required String path,
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) async {
    final file = File(path);
    final raf = await file.open(mode: FileMode.read);
    late final int audioStart;
    final blocks = <_FlacBlock>[];
    try {
      final magic = await raf.read(4);
      if (magic.length < 4 ||
          magic[0] != 0x66 ||
          magic[1] != 0x4C ||
          magic[2] != 0x61 ||
          magic[3] != 0x43) {
        await raf.close();
        return false;
      }
      while (true) {
        final h = await raf.read(4);
        if (h.length < 4) break;
        final type = h[0] & 0x7f;
        final last = (h[0] & 0x80) != 0;
        final len = (h[1] << 16) | (h[2] << 8) | h[3];
        final data = await raf.read(len);
        blocks.add(_FlacBlock(type, data));
        if (last) break;
      }
      audioStart = await raf.position();
    } catch (_) {
      await raf.close();
      return false;
    }

    if (blocks.isEmpty || blocks.first.type != 0) {
      await raf.close();
      return false;
    }

    // VorbisComment：保留原有未覆盖的字段，替换/追加我们这几个
    final oldVc = blocks.where((b) => b.type == 4).map((b) => b.data).firstOrNull;
    final comments = _parseVorbis(oldVc);
    const owned = {'TITLE', 'ARTIST', 'ALBUM', 'LYRICS', 'UNSYNCEDLYRICS'};
    comments.removeWhere((e) {
      final i = e.indexOf('=');
      return i > 0 && owned.contains(e.substring(0, i).toUpperCase());
    });
    void add(String key, String? value) {
      final v = (value ?? '').trim();
      if (v.isNotEmpty) comments.add('$key=$v');
    }

    add('TITLE', title);
    add('ARTIST', artist);
    add('ALBUM', album);
    add('LYRICS', lyrics);

    final rebuilt = <_FlacBlock>[blocks.first];
    rebuilt.add(_FlacBlock(4, _buildVorbis(comments)));
    if (cover != null && cover.length > 512) {
      rebuilt.add(_FlacBlock(6, _buildFlacPicture(cover)));
    }
    for (final b in blocks.skip(1)) {
      // 丢掉旧的 comment / picture，其余（seektable / cuesheet / padding）照原样保留
      if (b.type == 4 || b.type == 6) continue;
      rebuilt.add(b);
    }

    final head = <int>[0x66, 0x4C, 0x61, 0x43];
    for (var i = 0; i < rebuilt.length; i++) {
      final b = rebuilt[i];
      final last = i == rebuilt.length - 1;
      final len = b.data.length;
      head
        ..add((last ? 0x80 : 0) | b.type)
        ..add((len >> 16) & 0xFF)
        ..add((len >> 8) & 0xFF)
        ..add(len & 0xFF)
        ..addAll(b.data);
    }

    await _rewrite(file, raf, audioStart, head);
    return true;
  }

  static List<String> _parseVorbis(Uint8List? data) {
    if (data == null || data.length < 8) return <String>[];
    try {
      var p = 0;
      int readLe32() {
        final v =
            data[p] | data[p + 1] << 8 | data[p + 2] << 16 | data[p + 3] << 24;
        p += 4;
        return v;
      }

      final vendorLen = readLe32();
      p += vendorLen;
      if (p + 4 > data.length) return <String>[];
      final count = readLe32();
      final out = <String>[];
      for (var i = 0; i < count && p + 4 <= data.length; i++) {
        final len = readLe32();
        if (p + len > data.length) break;
        out.add(utf8.decode(data.sublist(p, p + len), allowMalformed: true));
        p += len;
      }
      return out;
    } catch (_) {
      return <String>[];
    }
  }

  static Uint8List _buildVorbis(List<String> comments) {
    const vendor = 'MiuMusic';
    final vendorBytes = utf8.encode(vendor);
    final out = BytesBuilder();
    void le32(int v) => out.add(<int>[
          v & 0xFF,
          (v >> 8) & 0xFF,
          (v >> 16) & 0xFF,
          (v >> 24) & 0xFF,
        ]);
    le32(vendorBytes.length);
    out.add(vendorBytes);
    le32(comments.length);
    for (final c in comments) {
      final b = utf8.encode(c);
      le32(b.length);
      out.add(b);
    }
    return out.toBytes();
  }

  static Uint8List _buildFlacPicture(Uint8List cover) {
    final isPng = cover.length > 4 && cover[0] == 0x89 && cover[1] == 0x50;
    final mime = utf8.encode(isPng ? 'image/png' : 'image/jpeg');
    final desc = utf8.encode('');
    final out = BytesBuilder();
    void be32(int v) => out.add(<int>[
          (v >> 24) & 0xFF,
          (v >> 16) & 0xFF,
          (v >> 8) & 0xFF,
          v & 0xFF,
        ]);
    be32(3); // front cover
    be32(mime.length);
    out.add(mime);
    be32(desc.length);
    out.add(desc);
    be32(0); // width（未知，多数播放器按 0 处理）
    be32(0); // height
    be32(0); // color depth
    be32(0); // indexed colors
    be32(cover.length);
    out.add(cover);
    return out.toBytes();
  }

  // ------------------------------------------------------- M4A / MP4 (ilst)

  static Future<bool> _embedMp4({
    required String path,
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) async {
    final file = File(path);
    final total = await file.length();
    final raf = await file.open(mode: FileMode.read);
    try {
      // 扫顶层 atom，找 moov / mdat
      var pos = 0;
      int? moovStart;
      int? moovEnd;
      int? mdatStart;
      while (pos + 8 <= total) {
        await raf.setPosition(pos);
        final h = await raf.read(16);
        if (h.length < 8) break;
        var size = _be32(h, 0);
        final type = String.fromCharCodes(h.sublist(4, 8));
        var header = 8;
        if (size == 1) {
          if (h.length < 16) break;
          size = _be64(h, 8);
          header = 16;
        } else if (size == 0) {
          size = total - pos;
        }
        if (size < header) break;
        if (type == 'moov') {
          moovStart = pos;
          moovEnd = pos + size;
        }
        if (type == 'mdat' && mdatStart == null) mdatStart = pos;
        pos += size;
      }
      if (moovStart == null || moovEnd == null) return false;

      await raf.setPosition(moovStart);
      final moov = await raf.read(moovEnd - moovStart);
      final built = _buildMoov(
        moov,
        title: title,
        artist: artist,
        album: album,
        lyrics: lyrics,
        cover: cover,
      );
      if (built == null) return false;

      final delta = built.length - moov.length;
      // moov 在 mdat 前面时，moov 变大会把后面的音频整体推后，
      // mdat 里每个 chunk 的绝对偏移都要跟着加 delta，否则整首歌全乱。
      if (delta != 0 &&
          mdatStart != null &&
          moovStart < mdatStart) {
        _patchChunkOffsets(built, 8, built.length - 8, delta);
      }

      await _replaceRange(file, raf, moovStart, moovEnd, built);
      return true;
    } finally {
      await raf.close();
    }
  }

  /// 重建 moov：在 udta 里写入 / 替换 meta（hdlr + ilst）。
  static Uint8List? _buildMoov(
    Uint8List moov, {
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) {
    final ilst = _buildIlst(
      title: title,
      artist: artist,
      album: album,
      lyrics: lyrics,
      cover: cover,
    );
    if (ilst.isEmpty) return null;

    // moov 子 atom
    final children = <_Atom>[];
    _scanAtoms(moov, 8, moov.length, children);
    if (children.isEmpty) return null;

    final meta = _atom('meta', <int>[
      0, 0, 0, 0, // FullBox version 0 / flags 0
      ..._atom('hdlr', <int>[
        0, 0, 0, 0, // version / flags
        0, 0, 0, 0, // pre_defined
        0x6D, 0x64, 0x69, 0x72, // 'mdir'
        0x61, 0x70, 0x70, 0x6C, // 'appl'
        0, 0, 0, 0, // reserved
        0, // 空名字
      ]),
      ..._atom('ilst', ilst),
    ]);

    final out = BytesBuilder();
    var wroteUdta = false;
    for (final a in children) {
      if (a.type == 'udta') {
        final kids = <_Atom>[];
        _scanAtoms(moov, a.start + 8, a.end, kids);
        final udtaBody = BytesBuilder();
        var wroteMeta = false;
        for (final k in kids) {
          if (k.type == 'meta') {
            udtaBody.add(meta);
            wroteMeta = true;
          } else {
            udtaBody.add(Uint8List.sublistView(moov, k.start, k.end));
          }
        }
        if (!wroteMeta) udtaBody.add(meta);
        out.add(_atom('udta', udtaBody.toBytes()));
        wroteUdta = true;
      } else {
        out.add(Uint8List.sublistView(moov, a.start, a.end));
      }
    }
    if (!wroteUdta) {
      out.add(_atom('udta', meta));
    }

    return _atom('moov', out.toBytes());
  }

  /// ilst：©nam / ©ART / ©alb / ©lyr / covr。
  static Uint8List _buildIlst({
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) {
    final out = BytesBuilder();
    var any = false;
    void text(List<int> name, String? value) {
      final v = (value ?? '').trim();
      if (v.isEmpty) return;
      any = true;
      out.add(_atomBytes(name, <int>[
        ..._atom('data', <int>[
          0, 0, 0, 1, // type = 1（UTF-8 文本）
          0, 0, 0, 0, // locale
          ...utf8.encode(v),
        ]),
      ]));
    }

    text(<int>[0xA9, 0x6E, 0x61, 0x6D], title); // ©nam
    text(<int>[0xA9, 0x41, 0x52, 0x54], artist); // ©ART
    text(<int>[0xA9, 0x61, 0x6C, 0x62], album); // ©alb
    text(<int>[0xA9, 0x6C, 0x79, 0x72], lyrics); // ©lyr（内嵌歌词，主流播放器都认）
    if (cover != null && cover.length > 512) {
      any = true;
      final isPng = cover.length > 4 && cover[0] == 0x89 && cover[1] == 0x50;
      out.add(_atomBytes(<int>[0x63, 0x6F, 0x76, 0x72], <int>[ // 'covr'
        ..._atom('data', <int>[
          0, 0, 0, isPng ? 14 : 13, // 13 = JPEG, 14 = PNG
          0, 0, 0, 0,
          ...cover,
        ]),
      ]));
    }
    return any ? out.toBytes() : Uint8List(0);
  }

  /// moov 变大后修正 stco / co64 里的 chunk 绝对偏移。
  static void _patchChunkOffsets(
    Uint8List data,
    int start,
    int end,
    int delta,
  ) {
    if (delta == 0 || end > data.length) return;
    for (var i = start; i + 8 <= end - 4; i++) {
      // 'stco' / 'co64'
      final isStco = data[i] == 0x73 &&
          data[i + 1] == 0x74 &&
          data[i + 2] == 0x63 &&
          data[i + 3] == 0x6F;
      final isCo64 = data[i] == 0x63 &&
          data[i + 1] == 0x6F &&
          data[i + 2] == 0x36 &&
          data[i + 3] == 0x34;
      if (!isStco && !isCo64) continue;
      // 结构：size(4) type(4) version+flags(4) count(4) entries...
      final boxSize = _be32(data, i - 4);
      if (boxSize <= 0 || i + boxSize > end) continue;
      final countPos = i + 8;
      if (countPos + 4 > end) continue;
      final count = _be32(data, countPos);
      var p = countPos + 4;
      final stride = isStco ? 4 : 8;
      if (p + count * stride > i + boxSize) continue;
      for (var k = 0; k < count; k++) {
        if (isStco) {
          final v = _be32(data, p) + delta;
          data[p] = (v >> 24) & 0xFF;
          data[p + 1] = (v >> 16) & 0xFF;
          data[p + 2] = (v >> 8) & 0xFF;
          data[p + 3] = v & 0xFF;
        } else {
          final v = _be64(data, p) + delta;
          for (var b = 0; b < 8; b++) {
            data[p + b] = (v >> (8 * (7 - b))) & 0xFF;
          }
        }
        p += stride;
      }
    }
  }

  // ------------------------------------------------------------------ WAV

  static Future<bool> _embedWav({
    required String path,
    String? title,
    String? artist,
    String? album,
    String? lyrics,
    Uint8List? cover,
  }) async {
    final tag = _buildId3Tag(
      title: title,
      artist: artist,
      album: album,
      lyrics: lyrics,
      cover: cover,
    );
    if (tag.isEmpty) return false;
    final file = File(path);
    final total = await file.length();
    final raf = await file.open(mode: FileMode.read);
    RandomAccessFile? w;
    final tmp = File('$path.tagtmp');
    try {
      final head = await raf.read(12);
      if (head.length < 12) return false;
      var pad = 0;
      if (tag.length.isOdd) pad = 1;
      final chunkSize = tag.length + pad;
      final chunk = BytesBuilder()
        ..add(ascii.encode('id3 '))
        ..add(<int>[
          chunkSize & 0xFF,
          (chunkSize >> 8) & 0xFF,
          (chunkSize >> 16) & 0xFF,
          (chunkSize >> 24) & 0xFF,
        ])
        ..add(tag);
      if (pad == 1) chunk.add(<int>[0]);

      // RIFF 头里的总长度（除前 8 字节外的全部）
      final riffSize = total + chunkSize - 8;
      final patched = Uint8List.fromList(<int>[
        ...head.sublist(0, 4),
        riffSize & 0xFF,
        (riffSize >> 8) & 0xFF,
        (riffSize >> 16) & 0xFF,
        (riffSize >> 24) & 0xFF,
        ...head.sublist(8, 12),
      ]);

      if (await tmp.exists()) await tmp.delete();
      w = await tmp.open(mode: FileMode.write);
      await w.writeFrom(patched);
      final buf = Uint8List(1 << 20);
      while (true) {
        final n = await raf.readInto(buf);
        if (n <= 0) break;
        await w.writeFrom(buf, 0, n);
      }
      await w.writeFrom(chunk.toBytes());
      await w.flush();
      await w.close();
      w = null;
      await raf.close();
      await tmp.rename(path);
      return true;
    } catch (_) {
      try {
        await w?.close();
      } catch (_) {}
      try {
        await raf.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }

  // -------------------------------------------------------------- 公共

  /// 先把新头部写进临时文件，再把原音频流原样搬过去，最后原子替换。
  static Future<void> _rewrite(
    File target,
    RandomAccessFile raf,
    int audioStart,
    List<int> header,
  ) async {
    final tmp = File('${target.path}.tagtmp');
    RandomAccessFile? w;
    try {
      if (await tmp.exists()) await tmp.delete();
      w = await tmp.open(mode: FileMode.write);
      await w.writeFrom(header);
      await raf.setPosition(audioStart);
      final buf = Uint8List(1 << 20);
      while (true) {
        final n = await raf.readInto(buf);
        if (n <= 0) break;
        await w.writeFrom(buf, 0, n);
      }
      await w.flush();
      await w.close();
      w = null;
      await raf.close();
      await tmp.rename(target.path);
    } catch (e) {
      try {
        await w?.close();
      } catch (_) {}
      try {
        await raf.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// 用新的字节区间替换文件里的 [start, end)，其余原样拷贝。
  static Future<void> _replaceRange(
    File target,
    RandomAccessFile raf,
    int start,
    int end,
    Uint8List replacement,
  ) async {
    final tmp = File('${target.path}.tagtmp');
    RandomAccessFile? w;
    try {
      if (await tmp.exists()) await tmp.delete();
      w = await tmp.open(mode: FileMode.write);
      await raf.setPosition(0);
      final buf = Uint8List(1 << 20);
      var copied = 0;
      while (copied < start) {
        final want = (start - copied) < buf.length ? start - copied : buf.length;
        final n = await raf.readInto(buf, 0, want);
        if (n <= 0) break;
        await w.writeFrom(buf, 0, n);
        copied += n;
      }
      await w.writeFrom(replacement);
      await raf.setPosition(end);
      while (true) {
        final n = await raf.readInto(buf);
        if (n <= 0) break;
        await w.writeFrom(buf, 0, n);
      }
      await w.flush();
      await w.close();
      w = null;
      await tmp.rename(target.path);
    } catch (_) {
      try {
        await w?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  static int _be32(Uint8List d, int i) =>
      (d[i] << 24) | (d[i + 1] << 16) | (d[i + 2] << 8) | d[i + 3];

  static int _be64(Uint8List d, int i) =>
      (_be32(d, i) << 32) | _be32(d, i + 4);

  static void _scanAtoms(Uint8List d, int start, int end, List<_Atom> out) {
    var p = start;
    while (p + 8 <= end) {
      var size = _be32(d, p);
      final type = String.fromCharCodes(d.sublist(p + 4, p + 8));
      var header = 8;
      if (size == 1) {
        if (p + 16 > end) break;
        size = _be64(d, p + 8);
        header = 16;
      } else if (size == 0) {
        size = end - p;
      }
      if (size < header || p + size > end) break;
      out.add(_Atom(type, p, p + size, header));
      p += size;
    }
  }

  static Uint8List _atom(String type, List<int> body) =>
      _atomBytes(ascii.encode(type), body);

  static Uint8List _atomBytes(List<int> type, List<int> body) {
    final size = 8 + body.length;
    return Uint8List.fromList(<int>[
      (size >> 24) & 0xFF,
      (size >> 16) & 0xFF,
      (size >> 8) & 0xFF,
      size & 0xFF,
      ...type,
      ...body,
    ]);
  }
}

enum _Container { mp3, aac, flac, mp4, wav, unknown }

class _Atom {
  _Atom(this.type, this.start, this.end, this.header);
  final String type;
  final int start;
  final int end;
  final int header;
}

class _FlacBlock {
  _FlacBlock(this.type, this.data);
  final int type;
  final Uint8List data;
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
