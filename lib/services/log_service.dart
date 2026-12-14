import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/app_config.dart';
import 'monitor_service.dart';

/// 本地日志：崩溃 / 闪退 / 运行异常自动落盘，方便维护排查。
///
/// - 每次启动生成一个日志文件（miu_log_YYYYMMDD_HHmmss.log），上限 1MB；
/// - 最多保留 5 个文件，更早的自动清理；
/// - 发生未捕获异常时先写「崩溃标记」，下次启动读取后提示用户。
class LogService {
  LogService._();

  static final LogService instance = LogService._();

  static const int _maxFileBytes = 1024 * 1024;
  static const int _keepFiles = 5;

  Directory? _dir;
  File? _current;
  bool _ready = false;

  /// 上次崩溃摘要（启动时读取一次，读取后清除标记）。
  String? lastCrash;
  DateTime? lastCrashAt;

  bool get ready => _ready;

  Future<void> init() async {
    if (_ready) return;
    try {
      final base = await getApplicationSupportDirectory();
      _dir = Directory('${base.path}/logs');
      if (!await _dir!.exists()) {
        await _dir!.create(recursive: true);
      }
      _ready = true;
      _readCrashFlag();
      await _cleanOld();
    } catch (e) {
      debugPrint('LogService init failed: $e');
    }
  }

  /// 接管全局错误出口：Flutter 框架错误 + 异步/平台错误。
  void installGlobalHandlers() {
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      write('FlutterError', details.exceptionAsString(), details.stack);
      // 同步上报到在线监测页（失败静默）
      MonitorService.instance
          .error(details.exceptionAsString(), stack: '${details.stack}');
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      write('PlatformError', '$error', stack);
      MonitorService.instance.error('$error', stack: '$stack');
      return false;
    };
  }

  void _readCrashFlag() {
    try {
      final flag = File('${_dir!.path}/.crash');
      if (!flag.existsSync()) return;
      final text = flag.readAsStringSync();
      flag.deleteSync();
      final lines = text.split('\n');
      // 第一行：崩溃时间；其余：异常与堆栈
      if (lines.isNotEmpty) {
        lastCrashAt = DateTime.tryParse(lines.first.trim());
        lastCrash = lines.skip(1).join('\n').trim();
        if (lastCrash != null && lastCrash!.isEmpty) lastCrash = '未知异常';
      }
    } catch (e) {
      debugPrint('读取崩溃标记失败：$e');
    }
  }

  Future<void> _cleanOld() async {
    try {
      final files = await _logFiles();
      for (final f in files.skip(_keepFiles)) {
        await f.delete();
      }
    } catch (_) {}
  }

  Future<List<File>> _logFiles() async {
    final dir = _dir;
    if (dir == null || !await dir.exists()) return const [];
    final files = await dir
        .list()
        .where((e) => e is File && e.path.endsWith('.log'))
        .cast<File>()
        .toList();
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  Future<File?> _fileForWrite() async {
    if (!_ready || _dir == null) return null;
    try {
      final now = DateTime.now();
      final name =
          'miu_log_${now.year}${_pad(now.month)}${_pad(now.day)}_'
          '${_pad(now.hour)}${_pad(now.minute)}${_pad(now.second)}.log';
      if (_current != null &&
          await _current!.exists() &&
          await _current!.length() < _maxFileBytes) {
        return _current;
      }
      _current = File('${_dir!.path}/$name');
      await _current!.writeAsString(
        '=== 栖音音乐日志  v${AppConfig.versionName}+${AppConfig.versionCode}  '
        '平台 ${defaultTargetPlatform.name} ===\n',
        flush: true,
      );
      // 长时间运行会不断轮转，这里顺手清理，避免文件无限堆积
      unawaited(_cleanOld());
      return _current;
    } catch (e) {
      debugPrint('创建日志文件失败：$e');
      return null;
    }
  }

  String _pad(int n) => n.toString().padLeft(2, '0');

  /// 写一条普通日志。
  Future<void> write(String level, String message, [StackTrace? stack]) async {
    final file = await _fileForWrite();
    if (file == null) return;
    try {
      final now = DateTime.now();
      final ts = '${_pad(now.hour)}:${_pad(now.minute)}:${_pad(now.second)}.'
          '${now.millisecond.toString().padLeft(3, '0')}';
      final buf = StringBuffer()
        ..writeln('[$ts][$level] $message')
        ..writeln('设备 ${defaultTargetPlatform.name}');
      if (stack != null) {
        buf.writeln(stack.toString().split('\n').take(12).join('\n'));
      }
      await file.writeAsString('$buf\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  /// 未捕获异常：写日志 + 写崩溃标记（下次启动提示）。
  Future<void> writeCrash(Object error, StackTrace stack) async {
    await write('CRASH', '$error', stack);
    try {
      final flag = File('${_dir!.path}/.crash');
      final now = DateTime.now().toIso8601String();
      await flag.writeAsString('$now\n$error\n$stack', flush: true);
    } catch (e) {
      debugPrint('写崩溃标记失败：$e');
    }
  }

  /// 全部日志文件（新的在前）。
  Future<List<File>> logFiles() async {
    await init();
    return _logFiles();
  }

  /// 把合并后的日志上传到服务端（导出时自动调用，失败静默）。
  Future<void> upload() async {
    try {
      var content = await mergedContent();
      if (content.trim().isEmpty) {
        content = '（日志为空）v${AppConfig.versionName}+${AppConfig.versionCode}';
      }
      // 只上传最近 200KB，太大的 JSON 走隧道容易超时
      if (content.length > 200000) {
        content = content.substring(content.length - 200000);
      }
      // 必须用 JSON 体带 sharecode：公网隧道会丢弃 POST 的 query/自定义头
      await Dio()
          .post<String>(
            AppConfig.logUploadUrl,
            data: <String, dynamic>{
              'sharecode': AppConfig.shareCode,
              'text': content,
            },
            options: Options(contentType: 'application/json'),
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  /// 合并全部日志内容（导出用）。
  Future<String> mergedContent() async {
    final files = await logFiles();
    final buf = StringBuffer();
    for (final f in files.reversed) {
      buf.writeln('---- ${f.path.split('/').last} ----');
      try {
        buf.writeln(await f.readAsString());
      } catch (e) {
        buf.writeln('读取失败：$e');
      }
    }
    return buf.toString();
  }

  /// 合并日志写入一个可分享的文件。
  Future<File?> exportFile() async {
    final content = await mergedContent();
    final base = await getApplicationSupportDirectory();
    final now = DateTime.now();
    final name = 'miu_log_export_${now.year}${_pad(now.month)}${_pad(now.day)}_'
        '${_pad(now.hour)}${_pad(now.minute)}${_pad(now.second)}.log';
    final file = File('${base.path}/$name');
    await file.writeAsString(content);
    return file;
  }

  Future<void> clear() async {
    try {
      final files = await _logFiles();
      for (final f in files) {
        await f.delete();
      }
      _current = null;
    } catch (_) {}
  }
}
