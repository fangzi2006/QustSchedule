/// dart:io 传输层实现（VM / Flutter 移动与桌面可用，Web 不可用）。
///
/// 从 `zf_academic_io.dart` 入口导出；核心包（`zf_academic.dart`）只依赖
/// `ZfHttpTransport` 函数类型，测试里可注入假传输。
///
/// 说明：
///  - `followRedirects = false`：重定向由 `AcademicHttpClient` 手动跟随并逐跳做白名单校验；
///  - 每个实例持有自己的 `HttpClient`（`maxConnectionsPerHost = 1` 单连接复用，防多节点无粘性负载均衡切裂 `JSESSIONID`），用完后调用 `close()`；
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
              ..maxConnectionsPerHost = 1
              ..connectionTimeout = Duration(
                milliseconds: connectionTimeoutMs ??
                    requestTimeoutMs ??
                    _defaultTimeoutMs,
              ));

  Future<RawHttpResponse> call(RawHttpRequest request) async {
    HttpClientRequest? httpRequest;
    StreamSubscription<List<int>>? responseSub;
    var timedOut = false;
    final timeout = Duration(milliseconds: requestTimeoutMs);

    Future<RawHttpResponse> execute() async {
      final req = await client.openUrl(request.method, request.url);
      if (timedOut) {
        try {
          req.abort();
        } catch (_) {}
        throw TimeoutException('教务请求已超时', timeout);
      }
      httpRequest = req;
      req.followRedirects = false;
      request.headers.forEach(req.headers.set);
      if (request.body != null) {
        req.add(utf8.encode(request.body!));
      }

      final res = await req.close();
      if (timedOut) {
        try {
          unawaited(res.drain<void>().catchError((Object _) {}));
        } catch (_) {}
        throw TimeoutException('教务请求已超时', timeout);
      }
      final headers = <String, List<String>>{};
      res.headers.forEach((name, values) {
        headers[name.toLowerCase()] = List<String>.of(values);
      });

      final builder = BytesBuilder(copy: false);
      var total = 0;
      final completer = Completer<Uint8List>();
      late StreamSubscription<List<int>> sub;
      sub = res.listen(
        (chunk) {
          if (completer.isCompleted) return;
          total += chunk.length;
          if (total > maxBodyBytes) {
            // 立刻取消流订阅，避免继续读取超大响应体浪费带宽与内存。
            unawaited(sub.cancel().catchError((Object _) {}));
            completer.completeError(
              const AcademicError(ErrorCode.pageChanged, '教务响应过大，已中止'),
            );
            return;
          }
          builder.add(chunk);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.complete(builder.takeBytes());
          }
        },
        cancelOnError: true,
      );
      responseSub = sub;
      final bytes = await completer.future;

      return RawHttpResponse(
        status: res.statusCode,
        url: request.url.toString(),
        bytes: bytes,
        headers: headers,
      );
    }

    try {
      return await execute().timeout(timeout);
    } on TimeoutException {
      timedOut = true;
      try {
        httpRequest?.abort();
      } catch (_) {}
      final sub = responseSub;
      if (sub != null) {
        unawaited(sub.cancel().catchError((Object _) {}));
      }
      rethrow;
    }
  }

  void close() {
    client.close(force: true);
  }
}
