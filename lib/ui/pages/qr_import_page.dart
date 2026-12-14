import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:image/image.dart' as img;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:zxing2/zxing2.dart';
import 'package:zxing2/src/qrcode/qrcode_reader.dart' show QRCodeReader;

import '../../core/app_config.dart';
import '../../core/script_text.dart';

/// 扫码导入音源。
///
/// 生成：把音源链接变成二维码，另一台设备扫一下就导入（不用手打长链接）。
/// 手机端仍可用系统相机 / 微信扫码打开短链，App 内不再内置相机取景页。
class QrImportPage extends StatefulWidget {
  const QrImportPage({super.key, this.initialText});

  final String? initialText;

  @override
  State<QrImportPage> createState() => _QrImportPageState();
}

class _QrImportPageState extends State<QrImportPage> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialText ?? '',
  );
  String _qrText = '';
  bool _uploading = false;
  String? _fromFile;

  /// 相册选图识别出来的二维码内容（识别成功才显示导入按钮）。
  String _scanText = '';
  bool _scanning = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// 二维码载荷解析。
  ///
  /// 生成的二维码里放的不是链接，而是 `qiyin://qr/<id>`：
  /// 只有栖音认得，微信 / 系统相机 / 其它软件扫到都是一段打不开的字符。
  /// 真身（脚本或链接）留在服务端，这里带 `X-Qiyin-App` 头换回来。
  Future<String?> _resolvePayload(String code) async {
    // 新码是 http 短链（/api/qr/view?id=…）：直接交给导入流程拉脚本，
    // 不用再换一次，旧的自定义 scheme 仍然兼容。
    if (code.startsWith('http://') || code.startsWith('https://')) {
      return code;
    }
    const prefix = 'qiyin://qr/';
    if (!code.startsWith(prefix)) return code;
    final id = code.substring(prefix.length).trim();
    if (id.isEmpty) {
      _toast('这个二维码不是栖音的音源码');
      return null;
    }
    try {
      final r = await Dio().get<Map<String, dynamic>>(
        '${AppConfig.serverBase}/api/qr/resolve',
        queryParameters: {'id': id},
        options: Options(
          headers: {'X-Qiyin-App': '1'},
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final d = r.data ?? const <String, dynamic>{};
      final v = (d['value'] as String?) ?? '';
      if (d['ok'] == true && v.isNotEmpty) return v;
      _toast((d['err'] as String?) ?? '二维码已失效，请让分享的人重新生成');
    } on DioException catch (e) {
      _toast('二维码解析失败：${e.message ?? '网络异常'}');
    } catch (e) {
      _toast('二维码解析失败：$e');
    }
    return null;
  }

  /// 选一个本地音源脚本（.js），上传后换一条短链再生成二维码。
  ///
  /// 为什么不把脚本直接塞进二维码：脚本动辄几百 KB，二维码最大也就 2KB 左右，
  /// 塞进去要么报错，要么扫出来是一堆乱码方块（用户反馈的就是这个）。
  Future<void> _qrFromJsFile() async {
    if (_uploading) return;
    final picked = await FilePicker.pickFile(
      dialogTitle: '选择音源脚本（.js）',
      type: FileType.any,
    );
    final path = picked?.path ?? '';
    if (path.isEmpty) return;
    if (!path.toLowerCase().endsWith('.js') &&
        !path.toLowerCase().endsWith('.txt')) {
      _toast('请选择 .js 音源脚本文件');
      return;
    }
    String code;
    try {
      final f = File(path);
      final size = await f.length();
      if (size > 6 * 1024 * 1024) {
        _toast('脚本太大（上限 6MB）');
        return;
      }
      code = decodeScriptBytes(await f.readAsBytes());
    } catch (e) {
      _toast('读取文件失败：$e');
      return;
    }
    if (code.trim().length < 16) {
      _toast('这个文件看起来不是音源脚本');
      return;
    }
    setState(() => _uploading = true);
    try {
      final name = path.split('/').last;
      final r = await Dio().post<Map<String, dynamic>>(
        '${AppConfig.serverBase}/api/qr/upload?sharecode=${AppConfig.shareCode}',
        data: {'name': name, 'code': code},
        options: Options(
          contentType: 'application/json',
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final d = r.data ?? const <String, dynamic>{};
      final payload = ((d['url'] as String?) ?? '').trim().isNotEmpty
          ? (d['url'] as String).trim()
          : ((d['payload'] as String?) ?? '');
      if (d['ok'] != true || payload.isEmpty) {
        _toast((d['err'] as String?) ?? '上传失败，请稍后重试');
        return;
      }
      if (!mounted) return;
      setState(() {
        _fromFile = d['name'] as String? ?? name;
        _qrText = payload;
      });
    } on DioException catch (e) {
      _toast('上传失败：${e.message ?? '网络异常'}');
    } catch (e) {
      _toast('上传失败：$e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// 从相册选一张二维码截图，本地解码（不联网、不上传原图）。
  ///
  /// 以前只有「生成二维码」，对方发来的码得用系统相机 / 微信扫；
  /// 这里把「相册选图识别」补回来：解出来的链接直接走导入流程。
  Future<void> _qrFromGallery() async {
    if (_scanning) return;
    final picked = await FilePicker.pickFile(
      dialogTitle: '选择二维码图片',
      type: FileType.image,
    );
    final path = picked?.path ?? '';
    if (path.isEmpty) return;
    setState(() => _scanning = true);
    try {
      final bytes = await File(path).readAsBytes();
      final decoded = _decodeQrImage(bytes);
      if (!mounted) return;
      if (decoded == null || decoded.trim().isEmpty) {
        _toast('没识别到二维码，换一张清晰、完整的图再试');
        return;
      }
      // 兼容旧版 `qiyin://qr/...` 专用码：先换回真身再导入
      final text = await _resolvePayload(decoded) ?? decoded;
      if (!mounted) return;
      final payload = normalizePayload(text);
      setState(() {
        _scanText = payload.isEmpty ? text.trim() : payload;
        _ctrl.text = _scanText;
        _qrText = '';
        _fromFile = null;
      });
    } catch (e) {
      _toast('识别失败：$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  /// 纯 Dart 解码二维码：image 解出像素 → zxing2 找码。
  static String? _decodeQrImage(Uint8List bytes) {
    var image = img.decodeImage(bytes);
    if (image == null) return null;
    // 统一转成 8 位 RGB：截图常是 1 位 / 带透明通道的 PNG，
    // 直接取通道值会全是 0 或 1，二值化后整张图变成一片黑，识别必失败。
    image = image.convert(numChannels: 3);
    // 手机原图动辄 4000px，缩到长边 1400 足够识别，速度快好几倍
    if (image.width > 1400 || image.height > 1400) {
      image = img.copyResize(
        image,
        width: image.width >= image.height ? 1400 : null,
        height: image.height > image.width ? 1400 : null,
        interpolation: img.Interpolation.average,
      );
    }
    final w = image.width;
    final h = image.height;
    final pixels = Int32List(w * h);
    var i = 0;
    for (final p in image) {
      pixels[i++] =
          (p.a.toInt() << 24) |
          (p.r.toInt() << 16) |
          (p.g.toInt() << 8) |
          p.b.toInt();
    }
    final source = RGBLuminanceSource(w, h, pixels);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    try {
      return QRCodeReader().decode(bitmap).text;
    } on NotFoundException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 生成二维码：先把内容交给服务端换一张「栖音专用」载荷，再画二维码。
  ///
  /// 二维码里**不再是 http 链接**：别的软件扫出来只是一段 `qiyin://qr/...`，
  /// 打不开、也不能当链接复制出去用；只有栖音扫码时会带 App 头去换真身。
  Future<void> _makeQr() async {
    if (_uploading) return;
    final t = normalizePayload(_ctrl.text);
    if (t.isEmpty) {
      _toast('先粘贴音源链接');
      return;
    }
    final isLink = t.startsWith('http://') || t.startsWith('https://');
    if (!isLink && t.length < 16) {
      _toast('内容太短，不像音源脚本');
      return;
    }
    setState(() => _uploading = true);
    try {
      final r = await Dio().post<Map<String, dynamic>>(
        '${AppConfig.serverBase}/api/qr/upload?sharecode=${AppConfig.shareCode}',
        data: isLink
            ? {'name': 'link', 'url': t}
            : {'name': 'plugin.js', 'code': t},
        options: Options(
          contentType: 'application/json',
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 20),
        ),
      );
      final d = r.data ?? const <String, dynamic>{};
      // 二维码里放**标准 https 短链**：任何扫码器（微信 / 相机 / 栖音）
      // 都能正常识别。之前放 `qiyin://qr/...` 自定义 scheme，微信和系统
      // 相机会直接报「二维码错误」，用户以为码坏了。
      final payload = ((d['url'] as String?) ?? '').trim().isNotEmpty
          ? (d['url'] as String).trim()
          : ((d['payload'] as String?) ?? '');
      if (d['ok'] != true || payload.isEmpty) {
        _toast((d['err'] as String?) ?? '生成失败，请稍后重试');
        return;
      }
      if (!mounted) return;
      setState(() {
        _fromFile = null;
        _qrText = payload;
      });
    } on DioException catch (e) {
      _toast('生成失败：${e.message ?? '网络异常'}');
    } catch (e) {
      _toast('生成失败：$e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// 二维码载荷清洗：去掉复制时混进来的换行 / 首尾空白，
  /// 还原 HTML 转义（很多网页复制出来是 `&amp;`），中文全角符号也顺手纠正。
  static String normalizePayload(String raw) {
    var t = raw
        .replaceAll('\r', '')
        .replaceAll('\n', '')
        .replaceAll('\t', '')
        .replaceAll('\u3000', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('％', '%')
        .trim();
    // 只保留第一个连续的非空片段（复制多行时不会把说明文字带进二维码）
    final m = RegExp(r'https?://\S+').firstMatch(t);
    if (m != null) t = m.group(0)!;
    // 只粘了域名 / 路径时补上协议，否则浏览器扫码出来是一段纯文本，
    // 用户看到的就是「扫了打不开」。
    if (t.isNotEmpty &&
        !t.startsWith('http://') &&
        !t.startsWith('https://') &&
        RegExp(r'^[\w-]+(\.[\w-]+)+').hasMatch(t)) {
      t = 'https://$t';
    }
    return t;
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: const Text('扫码导入'),
        backgroundColor: colors.background,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _card(
            colors,
            icon: Icons.photo_library_rounded,
            title: '从相册识别二维码',
            desc: '对方发来的音源二维码，截图存相册后选图识别；识别结果可直接导入，'
                '不用再手打一长串带 key 的链接',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _scanning ? null : _qrFromGallery,
                  icon: _scanning
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.image_search_rounded, size: 18),
                  label: Text(_scanning ? '识别中…' : '从相册选图识别'),
                ),
                if (_scanText.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.check_circle_rounded,
                                size: 15, color: Color(0xFF1F9D55)),
                            const SizedBox(width: 5),
                            Text(
                              '已识别',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: colors.onSurface,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _scanText,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.45,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () =>
                                Navigator.of(context).pop(_scanText),
                            child: const Text('立即导入这个音源'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          _card(
            colors,
            icon: Icons.qr_code_rounded,
            title: '把音源链接 / 脚本变成二维码',
            desc: '粘贴音源链接，或直接选一个 .js 音源脚本 —— 生成短链二维码，'
                '另一台设备扫码即可导入（脚本不会塞进二维码里，所以不会乱码）',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _ctrl,
                  minLines: 1,
                  maxLines: 3,
                  keyboardType: TextInputType.url,
                  style: TextStyle(color: colors.onSurface, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'https://example.com/lx/script?key=...',
                    hintStyle: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 12.5,
                    ),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: _uploading ? null : _makeQr,
                        child: const Text('生成二维码'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonal(
                        onPressed: _uploading ? null : _qrFromJsFile,
                        child: _uploading
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('选 JS 文件'),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton.filledTonal(
                      tooltip: '粘贴',
                      onPressed: () async {
                        final data = await Clipboard.getData(
                          Clipboard.kTextPlain,
                        );
                        final t = data?.text?.trim() ?? '';
                        if (t.isEmpty) return;
                        _ctrl.text = t;
                        setState(() {
                          _qrText = '';
                          _fromFile = null;
                        });
                      },
                      icon: const Icon(Icons.content_paste_rounded, size: 18),
                    ),
                  ],
                ),
                if (_fromFile != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.check_circle_rounded,
                          size: 15, color: const Color(0xFF1F9D55)),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          '已上传：$_fromFile',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (_qrText.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: QrImageView(
                        data: _qrText,
                        size: 268,
                        // 内容异常（超长 / 非法字符）时给中文提示，而不是
                        // 甩一段英文 Error 出来（用户看到的就是「二维码错误」）。
                        errorStateBuilder: (context, error) => const SizedBox(
                          width: 268,
                          height: 268,
                          child: Center(
                            child: Padding(
                              padding: EdgeInsets.all(18),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.error_outline_rounded,
                                      color: Color(0xFFC0392B), size: 26),
                                  SizedBox(height: 8),
                                  Text(
                                    '内容太长或格式不对，生成二维码失败。\n'
                                    '请改用链接，或换一个体积更小的脚本。',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: Color(0xFF7A7A85),
                                      fontSize: 12,
                                      height: 1.6,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // 纠错等级 M：贴图 / 屏幕反光 / 打印偏色时仍能扫出。
                        // 以前用默认 L，长链接（带 sharecode）在另一台设备上
                        // 经常识别失败。
                        errorCorrectionLevel: QrErrorCorrectLevel.M,
                        gapless: true,
                        backgroundColor: Colors.white,
                        eyeStyle: const QrEyeStyle(
                          eyeShape: QrEyeShape.square,
                          color: Color(0xFF14161C),
                        ),
                        dataModuleStyle: const QrDataModuleStyle(
                          dataModuleShape: QrDataModuleShape.square,
                          color: Color(0xFF14161C),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Center(
                    child: Text(
                      '让另一台设备打开「扫描二维码导入」扫这张图',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  // 二维码里放的是站内短链：栖音扫到直接导入，
                  // 其它软件扫到只会打开一张说明页，拿不到脚本内容。
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(
    dynamic colors, {
    required IconData icon,
    required String title,
    required String desc,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: colors.primary),
              const SizedBox(width: 8),
              Text(
                title,
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            desc,
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 12,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}
