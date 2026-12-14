import 'dart:convert';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';

/// 读取音源脚本（.js）时的文本解码。
///
/// 第三方脚本并不都是 UTF-8：不少作者在 Windows 下用记事本保存成 GBK，
/// 直接 `readAsString()` 会抛异常或把中文变成「锟斤拷」式乱码，表现就是
/// 导入后音源名字 / 作者 / 描述全是乱码，甚至整个文件读不出来。
/// 这里按 UTF-8（严格）→ GBK → UTF-8（容错）的顺序兜底。
String decodeScriptBytes(Uint8List bytes) {
  if (bytes.isEmpty) return '';
  var data = bytes;
  // Windows 记事本存「Unicode」= UTF-16 LE/BE + BOM。不先认这个，
  // 后面按 UTF-8 读会得到一堆 \u0000 与问号，元信息就全废了。
  if (data.length >= 2 && data[0] == 0xFF && data[1] == 0xFE) {
    return _decodeUtf16(data.sublist(2), littleEndian: true);
  }
  if (data.length >= 2 && data[0] == 0xFE && data[1] == 0xFF) {
    return _decodeUtf16(data.sublist(2), littleEndian: false);
  }
  // 去掉 UTF-8 BOM：不去掉的话第一行 `/*! @name` 会识别不到
  if (data.length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) {
    data = data.sublist(3);
  }
  try {
    return utf8.decode(data);
  } catch (_) {}
  try {
    final text = gbk.decode(data);
    if (text.trim().isNotEmpty) return text;
  } catch (_) {}
  return utf8.decode(data, allowMalformed: true);
}

/// UTF-16 解码（Windows 记事本 / 部分编辑器导出）。
String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
  final units = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    units.add(
      littleEndian
          ? (bytes[i] | (bytes[i + 1] << 8))
          : ((bytes[i] << 8) | bytes[i + 1]),
    );
  }
  return String.fromCharCodes(units);
}
