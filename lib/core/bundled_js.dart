import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// 内置 JS 脚本的安全加载器。
///
/// 之前 `assets/js/*.js` 是明文打进包里的：用 MT 管理器 / 解包工具
/// 打开 APK，进 assets 就能直接看到全部内置音源脚本（接口、签名、
/// 平台适配全部暴露）。现在构建前用 `tools/pack_js.py` 把它们异或
/// 混淆成 `assets/jsx/*.bin`，包里只有二进制，翻不出明文。
///
/// 改动脚本时：编辑 `tools/js_src/*.js`，执行
/// `python3 tools/pack_js.py` 重新生成。
class BundledJs {
  BundledJs._();

  static const List<int> _key = [
    0x5A, 0x91, 0x37, 0xC4, 0x1D, 0xE2, 0x6F, 0x88,
    0x2B, 0xF3, 0x74, 0xA9, 0x0C, 0xD5, 0x63, 0x1E,
  ];

  static final Map<String, String> _cache = <String, String>{};

  /// [name] 不带扩展名，例如 `huibi` / `prelude` / `lx_runtime`。
  static Future<String> load(String name) async {
    final hit = _cache[name];
    if (hit != null) return hit;
    final data = await rootBundle.load('assets/jsx/$name.bin');
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final out = Uint8List(bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      out[i] = bytes[i] ^ _key[i % _key.length] ^ ((i * 31) & 0xFF);
    }
    final code = utf8.decode(out, allowMalformed: true);
    _cache[name] = code;
    return code;
  }
}
