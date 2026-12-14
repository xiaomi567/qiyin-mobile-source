import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'monitor_service.dart';

/// 统一网络层：既服务于 Dart 侧业务，也作为 JS 插件的 HTTP 桥。
class HttpService {
  HttpService()
      : _dio = Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 12),
            receiveTimeout: const Duration(seconds: 20),
            sendTimeout: const Duration(seconds: 12),
            followRedirects: true,
            maxRedirects: 5,
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
                      '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36',
            },
          ),
        ) {
    // 音乐平台的 CDN / 搜索域名证书经常与主机名不匹配
    // （例如酷狗 mobilecdn 报 CERTIFICATE_VERIFY_FAILED: Hostname mismatch），
    // 直接放行：这里只请求公开音乐接口，不涉及账号密码传输。
    _dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.badCertificateCallback = (_, __, ___) => true;
        return client;
      },
    );
    // 每个出站请求（含 JS 插件的 HTTP 桥）都带上机型：
    // 汽水源控制台按机型归并设备，同一台手机换 WiFi / 换 IP 也只算一台。
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) {
          try {
            final m = MonitorService.instance.modelName;
            if (m != null && m.trim().isNotEmpty) {
              o.headers['X-Device-Model'] = m.trim();
            }
          } catch (_) {}
          h.next(o);
        },
      ),
    );
  }

  final Dio _dio;

  Dio get dio => _dio;

  /// JS 侧 `__httpRequest` 的落地实现。
  Future<Map<String, dynamic>> handleBridge(
    Map<String, dynamic> options,
  ) async {
    final url = (options['url'] ?? '') as String;
    if (url.isEmpty) {
      throw Exception('请求地址为空');
    }
    final method = ((options['method'] ?? 'GET') as String).toUpperCase();
    final headers = <String, dynamic>{};
    final rawHeaders = options['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((key, value) => headers['$key'] = '$value');
    }
    final responseType = (options['responseType'] ?? 'json') as String;
    final wantsBytes = responseType == 'arraybuffer';
    final data = options['data'];
    final maxRedirects = (options['maxRedirects'] as num?)?.toInt();
    final followRedirects = maxRedirects == null || maxRedirects > 0;

    late final Response<dynamic> response;
    try {
      response = await _dio.request<dynamic>(
        url,
        data: data,
        options: Options(
          method: method,
          headers: headers,
          responseType: wantsBytes ? ResponseType.bytes : ResponseType.plain,
          validateStatus: (_) => true,
          followRedirects: followRedirects,
          maxRedirects: maxRedirects ?? 5,
        ),
      );
    } catch (error) {
      throw Exception(_describe(error));
    }

    final outHeaders = <String, String>{};
    response.headers.map.forEach((key, value) {
      outHeaders[key.toLowerCase()] = value.join(',');
    });

    final raw = response.data;
    if (wantsBytes) {
      final List<int> bytes;
      if (raw == null) {
        bytes = const <int>[];
      } else if (raw is List) {
        bytes = raw.cast<int>();
      } else {
        bytes = latin1.encode('$raw');
      }
      return {
        'status': response.statusCode ?? 0,
        'headers': outHeaders,
        'body': '',
        'bodyBase64': base64Encode(bytes),
      };
    }
    return {
      'status': response.statusCode ?? 0,
      'headers': outHeaders,
      'body': raw == null ? '' : '$raw',
    };
  }

  Future<Response<String>> get(
    String url, {
    Map<String, dynamic>? headers,
    Map<String, dynamic>? query,
  }) {
    return _dio.get<String>(
      url,
      queryParameters: query,
      options: Options(
        headers: headers,
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    );
  }

  Future<dynamic> getJson(
    String url, {
    Map<String, dynamic>? headers,
    Map<String, dynamic>? query,
  }) async {
    final response = await get(url, headers: headers, query: query);
    final body = response.data ?? '';
    if (body.isEmpty) return null;
    try {
      return jsonDecode(body);
    } catch (_) {
      return body;
    }
  }

  Future<String> getText(
    String url, {
    Map<String, dynamic>? headers,
  }) async {
    final response = await get(url, headers: headers);
    return response.data ?? '';
  }

  String _describe(Object error) {
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return '网络连接超时';
        case DioExceptionType.badCertificate:
          return '证书校验失败';
        case DioExceptionType.connectionError:
          return '无法连接服务器';
        case DioExceptionType.cancel:
          return '请求已取消';
        default:
          return error.message ?? '网络请求失败';
      }
    }
    return error.toString();
  }
}
