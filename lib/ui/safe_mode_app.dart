import 'package:flutter/material.dart';

import '../core/app_config.dart';
import '../services/cache_service.dart';
import '../services/song_cache.dart';

/// 安全模式界面：上一次启动死在首帧之前时使用。
///
/// 刻意做得极简——不建 Provider、不初始化音源、不创建播放器、不加载 JS，
/// 只有文字和两个按钮，保证在任何机型上都能画出来。
class SafeModeApp extends StatefulWidget {
  const SafeModeApp({super.key, required this.onEnter});

  /// 用户确认后重新走正常启动流程。
  final Future<void> Function() onEnter;

  @override
  State<SafeModeApp> createState() => _SafeModeAppState();
}

class _SafeModeAppState extends State<SafeModeApp> {
  bool _busy = false;

  Future<void> _clearThenEnter() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await SongCache.instance.clear();
      await CacheService.clearAll();
    } catch (_) {}
    if (!mounted) return;
    await widget.onEnter();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        backgroundColor: const Color(0xFF121215),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(
                    Icons.health_and_safety_outlined,
                    size: 46,
                    color: Color(0xFF9E9EA7),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    '上次启动没有完成',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '已自动进入安全模式：本次不加载音源、不初始化播放器。\n'
                    '可以先清一次缓存再进入，大多数情况下就能恢复正常。\n\n'
                    '版本 ${AppConfig.versionName}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFF8E8E96),
                      fontSize: 13,
                      height: 1.7,
                    ),
                  ),
                  const SizedBox(height: 26),
                  _button(
                    label: _busy ? '处理中…' : '清除缓存并进入',
                    primary: true,
                    onTap: _busy ? null : _clearThenEnter,
                  ),
                  const SizedBox(height: 12),
                  _button(
                    label: '直接进入',
                    primary: false,
                    onTap: _busy ? null : () => widget.onEnter(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _button({
    required String label,
    required bool primary,
    required VoidCallback? onTap,
  }) {
    return Material(
      color: primary ? const Color(0xFF3482FF) : const Color(0xFF26262C),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 15),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: primary ? Colors.white : const Color(0xFFD8D8DE),
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
