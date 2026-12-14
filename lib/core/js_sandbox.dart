import 'dart:async';
import 'dart:convert';

import 'package:flutter_js/flutter_js.dart';

import 'bundled_js.dart';
import 'startup_trace.dart';

/// 插件沙箱异常（网络、JS 运行、超时等统一从这里抛出）。
class JsSandboxException implements Exception {
  JsSandboxException(this.message);

  final String message;

  @override
  String toString() => message;
}

typedef HttpBridgeHandler = Future<Map<String, dynamic>> Function(
  Map<String, dynamic> options,
);

/// 一个最小可用的 JS 沙箱。
///
/// QuickJS 的 `evaluate` 是同步的，不依赖 JS 事件循环，而是由 Dart 侧
/// 轮询 Promise 状态（见 [evalAsync]），期间网络请求通过
/// `sendMessage('http', ...)` 回到 Dart 执行。
///
/// **并发模型（v1.46.24 重写）**：QuickJS 运行时不是并发安全的，所以所有
/// 对运行时的访问都必须串行。但「串行」的正确粒度是**一次同步求值**，
/// 而不是「一整段 await 轮询」——
///
/// 旧实现把 [evalAsync] 的整个轮询循环塞进 [_locked] 长锁：一次插件调用
/// 只要卡住（http 桥没回来 / 插件脚本死循环），就会独占运行时 25~40 秒。
/// 搜索点歌、歌单点歌、后台预取全排在同一条锁上，表现就是
/// 「两个通道互相连累，一直转个不停，直接播放不了」。
///
/// 现在改为：所有求值经 [_queue] 排队，每次只占几毫秒；轮询循环本身
/// **不持锁**，多路调用可以交错推进。一路卡死不会再堵死另一路，
/// 配合 http 桥 8 秒硬超时 + 上层取流硬超时，UI 不会再无限转圈。
class JsSandbox {
  JsSandbox({required this.httpHandler, this.debugLabel = 'sandbox'});

  final HttpBridgeHandler httpHandler;
  final String debugLabel;

  late final JavascriptRuntime _runtime;
  bool _booted = false;
  bool _disposed = false;

  /// 运行时访问队列：一次同步求值 = 一个队列项，绝不长期占用。
  Future<void> _lock = Future<void>.value();

  /// 短锁：排队执行**一次同步**的运行时操作。
  /// 链上单独吞掉错误，单个操作失败不会堵死后续操作。
  Future<T> _queue<T>(T Function() op) {
    final result = _lock.then((_) {
      if (_disposed) throw JsSandboxException('插件沙箱已销毁');
      return op();
    });
    _lock = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// 长锁：仅用于 boot / 装配脚本这类必须连续持有运行时的初始化操作。
  Future<T> _locked<T>(Future<T> Function() op) {
    final result = _lock.then((_) => op());
    _lock = result.then((_) {}, onError: (_) {});
    return result;
  }

  bool get isBooted => _booted;

  Future<void> boot() async {
    if (_booted || _disposed) return;
    await _locked(() async {
      if (_booted || _disposed) return;
      StartupTrace.instance.mark('sandbox.$debugLabel.boot.start');
      try {
        _runtime = getJavascriptRuntime(xhr: false);
      } catch (e, st) {
        StartupTrace.instance.fail('sandbox.$debugLabel.runtime', e, st);
        rethrow;
      }
      StartupTrace.instance.mark('sandbox.$debugLabel.runtime');
      _runtime.onMessage('http', _handleHttpMessage);
      StartupTrace.instance.mark('sandbox.$debugLabel.bridge');
      final prelude = await BundledJs.load('prelude');
      StartupTrace.instance.mark('sandbox.$debugLabel.prelude.loaded');
      _evaluateSync(prelude);
      StartupTrace.instance.mark('sandbox.$debugLabel.prelude.eval');
      _booted = true;
      StartupTrace.instance.mark('sandbox.$debugLabel.boot.done');
    });
  }

  dynamic _handleHttpMessage(dynamic args) {
    final map = (args as Map).cast<String, dynamic>();
    final id = map['id'];
    final options = (map['options'] as Map?)?.cast<String, dynamic>() ?? {};
    // 运行时还没 boot（prelude 未执行）时，全局根本没有 __httpDone。
    // 这类消息多半来自别的沙箱（flutter_js 的消息通道按名字广播），
    // 直接在 JS 里求值就是 ReferenceError。
    if (!_booted || _disposed) return null;
    // 放到微任务里执行，避免在 JS 求值栈内重入 evaluate。
    // 注意：这里**不能**再走长锁——它正是在补完当前持锁者的请求，
    // 抢锁会死锁；现在 _completeHttp 走短锁队列，天然安全。
    Future(() async {
      Object? payload;
      var ok = true;
      try {
        // 桥级硬超时：一次插件 HTTP 请求最多等 8 秒。以前只靠 Dio 的
        // 12/20 秒超时，接口挂起时 JS 侧 Promise 一直 pending，
        // evalAsync 就一直轮询（插件层甚至给了 40 秒）→ 界面无限转圈。
        payload = await httpHandler(options)
            .timeout(const Duration(seconds: 8));
      } catch (e) {
        ok = false;
        payload = {'message': '插件网络请求超时或失败'};
      }
      _completeHttp(id, ok, payload);
    });
    return null;
  }

  /// 把 HTTP 结果交回 JS 侧。
  ///
  /// 三重保护，保证这里**永远不会**抛到上层：
  ///   1. 沙箱可能在等待期间被 dispose（切插件 / 重载音源）；
  ///   2. 这条消息不一定属于本运行时（id 在本运行时不存在就跳过）；
  ///   3. 任何 JS 异常都吞掉。
  void _completeHttp(Object? id, bool ok, Object? payload) {
    if (!_booted || _disposed) return;
    unawaited(_queue<void>(() {
      try {
        _evaluateSync(
          '(function(){'
          'if (typeof __httpDone !== "function") return;'
          'if (typeof __httpPending === "undefined" || !__httpPending[$id]) return;'
          '__httpDone($id, $ok, ${jsonEncode(payload)});'
          '})()',
        );
      } catch (_) {}
    }).catchError((Object _) {}));
  }

  /// 同步求值，出错抛异常。**仅限持锁调用**（长锁内部 / [_queue] 内部）。
  void _evaluateSync(String code) {
    final result = _runtime.evaluate(code, sourceUrl: '$debugLabel.js');
    if (result.isError) {
      throw JsSandboxException('JS 执行错误：${result.stringResult}');
    }
  }

  /// 同步求值并返回字符串结果（仅限持锁调用）。
  String evaluateString(String code) {
    final result = _runtime.evaluate(code, sourceUrl: '$debugLabel.js');
    if (result.isError) {
      throw JsSandboxException('JS 执行错误：${result.stringResult}');
    }
    return result.stringResult;
  }

  /// 装载一段插件脚本（LX 脚本或 MusicFree 插件）。仅限持锁调用。
  void loadScript(String source) => _evaluateSync(source);

  // ---- 加锁的异步包装（锁外调用方一律用这些）----

  Future<String> evaluateStringAsync(String code) => _queue(
    () => evaluateString(code),
  );

  Future<void> loadScriptAsync(String source) => _queue(() {
    loadScript(source);
  });

  /// 推进一次 JS 微任务队列（用于「脚本里 inited 是异步发出来的」场景）。
  Future<void> pumpAsync() => _queue(() {
    for (var i = 0; i < 200; i++) {
      if (_runtime.executePendingJob() <= 0) break;
    }
  });

  Future<dynamic> callSyncAsync(String expression) => _queue(
    () => callSync(expression),
  );

  /// 求值一个返回 Promise 的 JS 表达式，并等待其完成。
  ///
  /// 轮询循环**不持锁**：每次求值 / 清微任务队列各排一次短锁，
  /// 多个插件调用（搜索、取流、预取）可以交错推进，互不阻塞。
  Future<dynamic> evalAsync(
    String expression, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final idText = await _queue(
      () => evaluateString(
        '__registerPromise((async () => { return ($expression); })())',
      ),
    );
    final id = int.tryParse(idText.trim());
    if (id == null) {
      throw JsSandboxException('无法注册 Promise：$idText');
    }

    final stopwatch = Stopwatch()..start();
    while (stopwatch.elapsed < timeout) {
      // 沙箱在等待期间被重建 / 换源：立刻退出轮询，别再往队列里塞
      // 微任务。旧实现要等满 25 秒超时，期间这一路持续占用运行时队列，
      // 新的搜索点歌全部排在后面 —— 就是「听久了搜索页点歌没反应」。
      if (_disposed) {
        throw JsSandboxException('插件沙箱已销毁');
      }
      await _queue(() {
        // 每轮清空微任务队列给一个「硬上限」：某些插件脚本会持续自产
        // Promise 微任务（如递归 setTimeout(0)/重复 resolve），旧代码这里
        // 是 while(pending>0) 无限循环，会**永久占住运行时队列**，之后
        // 所有搜索/取流/预取全部排队等死 —— 进程级污染，只能重启应用。
        // 达上限就跳出本轮，交给下面的 Promise 状态检查 / 总超时收口。
        var jobs = 0;
        while (_runtime.executePendingJob() > 0) {
          if (++jobs >= 2000) break;
        }
      });
      final stateText = await _queue(
        () => evaluateString('__promiseState($id)'),
      );
      final state = int.tryParse(stateText.trim());
      if (state == 1) {
        final raw = await _queue(() => evaluateString('__promiseValue($id)'));
        return raw.isEmpty ? null : jsonDecode(raw);
      }
      if (state == 2) {
        final err = await _queue(() => evaluateString('__promiseError($id)'));
        throw JsSandboxException(err);
      }
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    throw JsSandboxException('插件执行超时（${timeout.inSeconds}s）');
  }

  /// 调用 MusicFree 插件导出的方法。
  Future<dynamic> callPlugin(
    String method,
    List<dynamic> args, {
    Duration timeout = const Duration(seconds: 25),
  }) {
    return evalAsync(
      '__mfCall(${jsonEncode(method)}, ${jsonEncode(args)})',
      timeout: timeout,
    );
  }

  /// 同步调用（用于取插件元信息这类同步操作，仅限持锁调用）。
  dynamic callSync(String expression) {
    final raw = evaluateString(expression);
    return raw.isEmpty ? null : jsonDecode(raw);
  }

  /// 销毁沙箱：**不排队**，立即生效。
  ///
  /// 旧实现把释放排到 [_queue] 队尾，等当前这一次求值结束后才执行。但
  /// [evalAsync] 的轮询会持续往队列里塞微任务，一旦某路卡住，队列永远排不空，
  /// dispose 就永远不返回 —— 而 [LxPlugin.initialize] 又 `await` 它，于是
  /// `_initFuture` 永久挂起，这个插件此后所有取流都卡死，只能重启 App。
  ///
  /// Dart 是单线程：一次同步求值期间不会有别的求值交错，所以在任意时刻
  /// 直接释放运行时都是安全的，不必排队。先把 `_disposed` 置位，让所有
  /// 还在排队的求值 / 轮询下一轮立即退出，队列随即自然排空。
  Future<void> dispose() {
    if (_disposed) return Future<void>.value();
    final wasBooted = _booted;
    _disposed = true;
    _booted = false;
    if (wasBooted) {
      StartupTrace.instance.mark('sandbox.$debugLabel.dispose.start');
      try {
        _runtime.dispose();
      } catch (_) {}
      StartupTrace.instance.mark('sandbox.$debugLabel.dispose.done');
    }
    return Future<void>.value();
  }
}
