/// dart:io 传输层实现（VM / Flutter 移动与桌面可用，Web 不可用）。
///
/// 从 `zf_academic_io.dart` 入口导出；核心包（`zf_academic.dart`）只依赖
/// `ZfHttpTransport` 函数类型，测试里可注入假传输。
///
/// 说明：
///  - `followRedirects = false`：重定向由 `AcademicHttpClient` 手动跟随并逐跳做白名单校验；
///  - 每个实例持有自己的 `HttpClient`（连接池复用），用完后调用 `close()`；
///  - 连接超时与单次读写超时统一对齐 `requestTimeoutMs`（默认 10s），超时立即 `abort()`；
///  - 响应体在流式读取时限流（默认 5 MB），超限抛 PAGE_CHANGED，避免无限缓冲；
///  - 请求体统一按 UTF-8 字节编码写入；
///  - dart:io 不会自动管理 Cookie（`HttpClient` 没有 cookieJar），Cookie 头完全由
///    调用方的 `CookieStore` 负责，不存在双边种 Cookie 的问题。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'errors.dart';
import 'types.dart' show RawHttpRequest, RawHttpResponse;

const int _defaultMaxBodyBytes = 5 * 1024 * 1024;
const int _defaultTimeoutMs = 10000;

class DartIoTransport {
  final HttpClient client;
  final int maxBodyBytes;
  final int requestTimeoutMs;

  DartIoTransport({
    HttpClient? client,
    int? connectionTimeoutMs,
    int? requestTimeoutMs,
    this.maxBodyBytes = _defaultMaxBodyBytes,
  })  : requestTimeoutMs =
            requestTimeoutMs ?? connectionTimeoutMs ?? _defaultTimeoutMs,
        client = client ??
            (HttpClient()
              ..connectionTimeout = Duration(
                milliseconds: connectionTimeoutMs ??
                    requestTimeoutMs ??
                    _defaultTimeoutMs,
              ));

  Future<RawHttpResponse> call(RawHttpRequest request) async {
    HttpClientRequest? httpRequest;
    HttpClientResponse? response;
    final timeout = Duration(milliseconds: requestTimeoutMs);

    Future<RawHttpResponse> execute() async {
      httpRequest = await client.openUrl(request.method, request.url);
      final req = httpRequest!;
      req.followRedirects = false;
      request.headers.forEach(req.headers.set);
      if (request.body != null) {
        req.add(utf8.encode(request.body!));
      }

      response = await req.close();
      final res = response!;
      final headers = <String, List<String>>{};
      res.headers.forEach((name, values) {
        headers[name.toLowerCase()] = List<String>.of(values);
      });

      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in res) {
        total += chunk.length;
        if (total > maxBodyBytes) {
          // 立刻断开连接，避免 drain() 把超大响应体完整读完浪费带宽与时间。
          try {
            final socket = await res.detachSocket();
            socket.destroy();
          } catch (_) {}
          throw AcademicError(ErrorCode.pageChanged, '教务响应过大，已中止');
        }
        builder.add(chunk);
      }

      return RawHttpResponse(
        status: res.statusCode,
        url: request.url.toString(),
        bytes: builder.takeBytes(),
        headers: headers,
      );
    }

    try {
      return await execute().timeout(timeout);
    } on TimeoutException {
      try {
        httpRequest?.abort();
      } catch (_) {}
      final res = response;
      if (res != null) {
        try {
          final socket = await res.detachSocket();
          socket.destroy();
        } catch (_) {}
      }
      rethrow;
    }
  }

  void close() {
    client.close(force: true);
  }
}
