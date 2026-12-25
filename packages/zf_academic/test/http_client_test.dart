import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zf_academic/src/http_client.dart';
import 'package:zf_academic/src/respond.dart';
import 'package:zf_academic/src/urls.dart' show resolveUrl;
import 'package:zf_academic/zf_academic_io.dart';

const _origin = 'https://jw.example.edu.cn';
const _root = '$_origin/jwglxt';

/// 按脚本回放的假传输：不发任何套接字，专门测重定向/白名单/重试逻辑。
class FakeTransport {
  final List<RawHttpResponse> script;
  final List<RawHttpRequest> seen = <RawHttpRequest>[];
  int _index = 0;

  /// 前 N 次调用抛网络错误（模拟连接中断）。
  int failuresBeforeSuccess = 0;

  FakeTransport(this.script);

  Future<RawHttpResponse> call(RawHttpRequest request) async {
    seen.add(request);
    if (failuresBeforeSuccess > 0) {
      failuresBeforeSuccess -= 1;
      throw Exception('connection reset');
    }
    final response = script[_index.clamp(0, script.length - 1)];
    _index += 1;
    return response;
  }
}

RawHttpResponse _response(
  int status, {
  String body = '',
  String? location,
  List<String> setCookie = const <String>[],
  String contentType = 'text/html; charset=utf-8',
  String url = '$_root/xtgl/login_slogin.html',
}) {
  return RawHttpResponse(
    status: status,
    url: url,
    bytes: Uint8List.fromList(utf8.encode(body)),
    headers: <String, List<String>>{
      'content-type': <String>[contentType],
      if (location != null) 'location': <String>[location],
      if (setCookie.isNotEmpty) 'set-cookie': setCookie,
    },
  );
}

AcademicHttpClient _client(
  FakeTransport fake, {
  CookieStore? cookies,
  SchoolProtocol protocol = SchoolProtocol.https,
  List<String> allowedHosts = const <String>['jw.example.edu.cn'],
  int? maxBodyBytes,
  void Function(RequestLog info)? onRequest,
}) {
  return AcademicHttpClient(AcademicHttpOptions(
    cookies: cookies ?? CookieStore(baseUrl: _root),
    allowedHosts: allowedHosts,
    protocol: protocol,
    transport: fake.call,
    maxBodyBytes: maxBodyBytes,
    onRequest: onRequest,
  ));
}

void main() {
  group('Cookie 与会话', () {
    test('GET 发送 Cookie 并收集 Set-Cookie', () async {
      final cookies = CookieStore(baseUrl: _root);
      final fake = FakeTransport(<RawHttpResponse>[
        _response(200,
            setCookie: const <String>['JSESSIONID=abc; Path=/'], body: 'ok'),
        _response(200, body: 'again'),
      ]);
      final client = _client(fake, cookies: cookies);

      final first = await client.get('$_root/xtgl/index_initMenu.html');
      expect(first.body, 'ok');
      expect(cookies.cookieHeaderFor(Uri.parse(_root)), 'JSESSIONID=abc');

      await client.get('$_root/xtgl/index_initMenu.html');
      expect(fake.seen[1].headers['Cookie'], 'JSESSIONID=abc');
    });

    test('多条 Set-Cookie 逐条收集（逗号不被拆开）', () async {
      final cookies = CookieStore(baseUrl: _root);
      final fake = FakeTransport(<RawHttpResponse>[
        _response(
          200,
          setCookie: const <String>[
            'a=1; Path=/; Expires=Wed, 21 Oct 2099 07:28:00 GMT',
            'b=2; Path=/',
          ],
        ),
      ]);
      final client = _client(fake, cookies: cookies);
      await client.get('$_root/xtgl/index_initMenu.html');
      expect(cookies.cookieHeaderFor(Uri.parse(_root)), 'a=1; b=2');
    });

    test('会话 invalidate 后，已在途旧请求的 Set-Cookie 与 302 不污染新会话', () async {
      final cookies = CookieStore(baseUrl: _root);
      cookies.setCookie(Uri.parse(_root), 'JSESSIONID=old; Path=/');

      final gate = Completer<RawHttpResponse>();
      var calls = 0;
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: cookies,
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        transport: (_) {
          calls += 1;
          return gate.future;
        },
      ));

      final staleRequest = client.get('$_root/kwgl/kscx_cxXsksxxIndex.html');
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);

      // 模拟并发重登：作废旧会话并写入新登录会话的 JSESSIONID
      cookies.invalidate();
      cookies.setCookie(Uri.parse(_root), 'JSESSIONID=fresh_login; Path=/');

      // 旧请求此时才收到 302 + Set-Cookie，既不能覆盖新 Cookie，也不能继续跟随重定向
      gate.complete(_response(
        302,
        location: '/jwglxt/xtgl/login_slogin.html',
        setCookie: const <String>['JSESSIONID=stale_poison; Path=/'],
        url: '$_root/kwgl/kscx_cxXsksxxIndex.html',
      ));

      await expectLater(
        staleRequest,
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.sessionExpired)),
      );
      expect(
        cookies.cookieHeaderFor(Uri.parse(_root)),
        'JSESSIONID=fresh_login',
      );
      expect(calls, 1, reason: '过期世代的旧请求不得继续跟随重定向');
    });

    test('业务查询遇 302 跳 CAS/登录页、401/403/5xx 或 200 登录页时不吸收匿名 Set-Cookie 污染有效会话',
        () async {
      final cookies = CookieStore(baseUrl: _root);
      cookies.setCookie(Uri.parse(_root), 'JSESSIONID=auth_valid; Path=/');

      // 1. 业务查询收到 302 跳外域 CAS 并携带匿名 JSESSIONID
      final casFake = FakeTransport(<RawHttpResponse>[
        _response(
          302,
          location:
              'http://ydxg.example.edu.cn/cas/login?service=https%3A%2F%2Fjw.example.edu.cn%2Fjwglxt',
          setCookie: const <String>['JSESSIONID=anon_cas; Path=/'],
          url: '$_root/kwgl/kscx_cxXsksxxIndex.html',
        ),
      ]);
      final casClient = _client(casFake, cookies: cookies);
      await expectLater(
        casClient.postPairs(
          '$_root/kwgl/kscx_cxXsksxxIndex.html?doType=query',
          const <(String, String)>[('xnm', '2026')],
        ),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.sessionExpired)),
      );
      expect(
        cookies.cookieHeaderFor(Uri.parse(_root)),
        'JSESSIONID=auth_valid',
      );

      // 2. 业务查询收到同域 302 跳 login_slogin.html → 200 登录页，两跳均不得覆盖有效 Cookie
      final loginRedirectFake = FakeTransport(<RawHttpResponse>[
        _response(
          302,
          location: '/jwglxt/xtgl/login_slogin.html',
          setCookie: const <String>['JSESSIONID=anon_hop1; Path=/'],
          url: '$_root/kbcx/xskbcx_cxXsgrkb.html',
        ),
        _response(
          200,
          body:
              '<form><input type="password" name="mm"><input type="hidden" name="csrftoken" value="t"></form>',
          setCookie: const <String>['JSESSIONID=anon_hop2; Path=/'],
          url: '$_root/xtgl/login_slogin.html',
        ),
      ]);
      final loginRedirectClient = _client(loginRedirectFake, cookies: cookies);
      await loginRedirectClient.get('$_root/kbcx/xskbcx_cxXsgrkb.html');
      expect(
        cookies.cookieHeaderFor(Uri.parse(_root)),
        'JSESSIONID=auth_valid',
      );

      // 3. 401 / 403 / 502 错误响应携带 Set-Cookie 亦不得污染会话
      for (final code in const <int>[401, 403, 502]) {
        final errFake = FakeTransport(<RawHttpResponse>[
          _response(
            code,
            body: 'err',
            setCookie: <String>['JSESSIONID=anon_$code; Path=/'],
            url: '$_root/cjcx/cjcx_cxDgXscj.html',
          ),
        ]);
        final errClient = _client(errFake, cookies: cookies);
        await expectLater(
          errClient.get('$_root/cjcx/cjcx_cxDgXscj.html'),
          throwsA(isA<AcademicError>()),
        );
        expect(
          cookies.cookieHeaderFor(Uri.parse(_root)),
          'JSESSIONID=auth_valid',
        );
      }

      // 4. RequestPurpose.auth 认证流程中的登录页与 302 Set-Cookie 仍正常写入
      final authFake = FakeTransport(<RawHttpResponse>[
        _response(
          302,
          location: '/jwglxt/xtgl/index_initMenu.html',
          setCookie: const <String>['JSESSIONID=auth_rotated; Path=/'],
          url: '$_root/xtgl/login_slogin.html',
        ),
        _response(
          200,
          body: '<html><body>已登录首页</body></html>',
          url: '$_root/xtgl/index_initMenu.html',
        ),
      ]);
      final authClient = _client(authFake, cookies: cookies);
      await authClient.postPairs(
        '$_root/xtgl/login_slogin.html',
        const <(String, String)>[('yhm', '20240001')],
        const HttpRequestOptions(purpose: RequestPurpose.auth),
      );
      expect(
        cookies.cookieHeaderFor(Uri.parse(_root)),
        'JSESSIONID=auth_rotated',
      );
    });

    test('同主机并发请求严格串行复用最新 Cookie，排队期不计入单跳超时且 close 立即唤醒排队请求', () async {
      final cookies = CookieStore(baseUrl: _root);
      cookies.setCookie(Uri.parse(_root), 'JSESSIONID=init; Path=/');

      var inFlight = 0;
      var maxConcurrent = 0;
      final seenCookies = <String?>[];
      final firstEntered = Completer<void>();
      final releaseFirst = Completer<void>();

      final serialClient = AcademicHttpClient(AcademicHttpOptions(
        cookies: cookies,
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        timeoutMs: 80,
        transport: (RawHttpRequest req) async {
          inFlight += 1;
          if (inFlight > maxConcurrent) maxConcurrent = inFlight;
          seenCookies.add(req.headers['Cookie']);
          try {
            if (seenCookies.length == 1) {
              firstEntered.complete();
              await releaseFirst.future;
              return _response(
                200,
                body: '{"items":[]}',
                contentType: 'application/json',
                setCookie: const <String>['JSESSIONID=upgraded; Path=/'],
                url: req.url.toString(),
              );
            }
            return _response(
              200,
              body: '{"items":[]}',
              contentType: 'application/json',
              url: req.url.toString(),
            );
          } finally {
            inFlight -= 1;
          }
        },
      ));

      final f1 = serialClient.get('$_root/a');
      await firstEntered.future;
      // 第 2 个请求在队列中等待超过 60ms，但单跳自身很快完成，不应因排队等待误触发 80ms 超时
      final f2 = serialClient.get('$_root/b');
      await Future<void>.delayed(const Duration(milliseconds: 65));
      expect(maxConcurrent, 1);
      releaseFirst.complete();

      final results = await Future.wait<HttpResponse>(<Future<HttpResponse>>[
        f1,
        f2,
      ]);
      expect(results, hasLength(2));
      expect(maxConcurrent, 1);
      expect(seenCookies, <String?>['JSESSIONID=init', 'JSESSIONID=upgraded']);

      // DartIoTransport 默认锁定单主机最大连接数为 1，防多节点无粘性负载均衡切裂会话
      final ioTransport = DartIoTransport();
      addTearDown(ioTransport.close);
      expect(ioTransport.client.maxConnectionsPerHost, 1);

      // 排队期间 close() 立即解除排队并报 cancelled
      final holdFirst = Completer<RawHttpResponse>();
      final holdEntered = Completer<void>();
      final closingClient = AcademicHttpClient(AcademicHttpOptions(
        cookies: cookies,
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        transport: (RawHttpRequest req) {
          if (!holdEntered.isCompleted) holdEntered.complete();
          return holdFirst.future;
        },
      ));
      final activeReq = closingClient.get('$_root/hold1');
      await holdEntered.future;
      final queuedReq = closingClient.get('$_root/hold2');
      closingClient.close();
      await expectLater(
        queuedReq,
        throwsA(
          isA<AcademicError>()
              .having((e) => e.code, 'code', ErrorCode.cancelled),
        ),
      );
      holdFirst.complete(_response(200, body: 'done'));
      await expectLater(
        activeReq,
        throwsA(
          isA<AcademicError>()
              .having((e) => e.code, 'code', ErrorCode.cancelled),
        ),
      );
    });
  });

  group('表单提交', () {
    test('POST 显式声明 Content-Type 并保真编码表单体', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(200, body: 'ok')]);
      final client = _client(fake);

      await client.postForm('$_root/xtgl/login_slogin.html', <String, String>{
        'yhm': '20240001',
        'mm': 'CIPHER',
        'csrftoken': 'uuid-1,uuid2',
      });

      final request = fake.seen.single;
      expect(request.method, 'POST');
      expect(request.headers['Content-Type'],
          'application/x-www-form-urlencoded; charset=utf-8');
      expect(request.body, 'yhm=20240001&mm=CIPHER&csrftoken=uuid-1%2Cuuid2');
    });

    test('表单值里的空格编码为 +（与浏览器 URLSearchParams 一致）', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(200)]);
      final client = _client(fake);
      await client.postForm('$_root/x', <String, String>{'kcmc': '高等 数学'});
      expect(
          fake.seen.single.body, 'kcmc=%E9%AB%98%E7%AD%89+%E6%95%B0%E5%AD%A6');
    });

    test('重复键表单：登录页两个 name=mm 都能提交', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(200)]);
      final client = _client(fake);
      await client
          .postPairs('$_root/xtgl/login_slogin.html', <(String, String)>[
        ('csrftoken', 't'),
        ('mm', 'CIPHER'),
        ('mm', 'CIPHER'),
      ]);
      expect(fake.seen.single.body, 'csrftoken=t&mm=CIPHER&mm=CIPHER');
    });

    test('请求头：同源 POST 带 Origin，ajax 带 X-Requested-With，referer 透传', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(200)]);
      final client = _client(fake);
      await client.postForm(
        '$_root/xtgl/login_slogin.html',
        <String, String>{'a': '1'},
        const HttpRequestOptions(
          referer: '$_root/xtgl/login_slogin.html?time=1',
          ajax: true,
        ),
      );
      final headers = fake.seen.single.headers;
      expect(headers['Origin'], _origin);
      expect(headers['Referer'], '$_root/xtgl/login_slogin.html?time=1');
      expect(headers['X-Requested-With'], 'XMLHttpRequest');
      expect(headers['Accept'], contains('text/html'));
      expect(headers['User-Agent'], contains('Chrome'));
    });
  });

  group('重定向', () {
    test('302 自动跟随；GET 请求正常跟随跳转', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302, location: '/jwglxt/xtgl/index_initMenu.html'),
        _response(200, body: 'menu'),
      ]);
      final client = _client(fake);

      final result = await client.get('$_root/xtgl/login_slogin.html');
      expect(result.body, 'menu');
      expect(fake.seen.length, 2);
      expect(fake.seen[1].method, 'GET');
      expect(fake.seen[1].body, isNull);
    });

    test('POST 302 也转为 GET（学校登录失败的典型路径）', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302, location: '/jwglxt/xtgl/login_slogin.html'),
        _response(200, body: 'back'),
      ]);
      final client = _client(fake);
      await client.postForm(
          '$_root/xtgl/login_slogin.html', <String, String>{'yhm': 'u'});
      expect(fake.seen[1].method, 'GET');
      expect(fake.seen[1].body, isNull);
    });

    test('POST 307/308 报 PAGE_CHANGED（意味着需要重新登录）', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(307, location: '/jwglxt/xtgl/login_slogin.html'),
      ]);
      final client = _client(fake);
      await expectLater(
        client.postForm(
            '$_root/xtgl/login_slogin.html', <String, String>{'a': '1'}),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.pageChanged)),
      );
    });

    test('写请求被重定向报 RESULT_UNKNOWN，绝不跨重定向重放', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302, location: '/jwglxt/xsxk/xsxk_cxXsxkList.html'),
      ]);
      final client = _client(fake);
      await expectLater(
        client.postForm('$_root/xsxk/xsxk_xsxkList.html',
            <String, String>{'a': '1'}, const HttpRequestOptions(write: true)),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.resultUnknown)),
      );
      expect(fake.seen.length, 1, reason: '写请求不得重放');
    });

    test('followRedirects:false 时把 302 原样交还给调用方（CAS 探测用）', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302,
            location: 'https://cas.example.edu.cn/cas/login?service=x'),
      ]);
      final client = _client(fake);
      final result = await client.get(
        '$_root/sso/zfiotlogin',
        const HttpRequestOptions(
            followRedirects: false, purpose: RequestPurpose.auth),
      );
      expect(result.status, 302);
      expect(result.headers['location']!.single,
          contains('cas.example.edu.cn/cas/login'));
    });

    test('跳到未声明主机报 UNTRUSTED_URL', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302, location: 'https://evil.test/steal?cookie=1'),
      ]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/xtgl/login_slogin.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.untrustedUrl)),
      );
    });

    test('跳到统一认证域按会话失效处理，而不是"不受信任"', () async {
      // 会话过期时学校会把请求 302 到 CAS 域：这是"该重新登录了"，
      // 不是可疑跳转。报 UNTRUSTED_URL 会让刷新直接失败、也不触发自动重登。
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302,
            location:
                'https://cas.example.edu.cn/cas/login?service=https%3A%2F%2Fjw.example.edu.cn%2Fjwglxt'),
      ]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.sessionExpired)),
      );
    });

    test('跳到别的主机但带 service= 回跳参数，同样按会话失效处理', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302,
            location:
                'https://auth.example.edu.cn/login?service=https%3A%2F%2Fjw.example.edu.cn'),
      ]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.sessionExpired)),
      );
    });

    test('校园网 Wi-Fi 强制门户跳转到私网 IP 或 /portal/auth 不误判为 SESSION_EXPIRED',
        () async {
      final fakePrivate = FakeTransport(<RawHttpResponse>[
        _response(302, location: 'http://10.0.0.1/auth?wlanuserip=10.1.2.3'),
        _response(200, body: '<html><title>校园网认证</title></html>'),
      ]);
      await expectLater(
        _client(fakePrivate).get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.untrustedUrl)),
      );

      final fakePortal = FakeTransport(<RawHttpResponse>[
        _response(302, location: 'https://wifi.example.edu/portal/auth'),
        _response(200, body: '<html><title>Wi-Fi Portal</title></html>'),
      ]);
      await expectLater(
        _client(fakePortal).get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.untrustedUrl)),
      );
    });

    test('同主机 http 降级跳转升级回 https（实测青岛科技大学）', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302,
            location: 'http://jw.example.edu.cn/jwglxt/xtgl/login_slogin.html'),
        _response(200, body: 'upgraded'),
      ]);
      final client = _client(fake);
      final result = await client.get('$_root/xtgl/login_slogin.html');
      expect(result.body, 'upgraded');
      expect(fake.seen[1].url.toString(), '$_root/xtgl/login_slogin.html');
    });

    test('非标准端口的 http 跳转一律拒绝（升级会连不上）', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302, location: 'http://jw.example.edu.cn:8080/jwglxt/x'),
      ]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/xtgl/login_slogin.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.untrustedUrl)),
      );
    });

    test('运行时 allowHost 后可以跟随到 CAS 域', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302,
            location: 'https://cas.example.edu.cn/cas/login?service=x'),
        _response(200, body: 'cas page'),
      ]);
      final client = _client(fake);
      client.allowHost('cas.example.edu.cn');
      final result = await client.get('$_root/sso/zfiotlogin');
      expect(result.body, 'cas page');
      expect(fake.seen[1].url.host, 'cas.example.edu.cn');
    });
  });

  group('后端崩溃的识别', () {
    test('网关的 502 页面（HTTP 200）→ SERVER_ERROR，不是 PAGE_CHANGED', () {
      const body = '<html><head><title>502 Bad Gateway</title></head>'
          '<body><center>nginx</center></body></html>';
      expect(looksLikeServerError(body), isTrue);
      expect(
        () => listRows(body, const <String>['kbList']),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.serverError)),
      );
    });

    test('运维的"系统维护"页（HTTP 200）→ SERVER_ERROR', () {
      const body = '<html><body><h1>系统维护中</h1><p>预计 20:00 恢复</p></body></html>';
      expect(
        () => listRows(body, const <String>['kbList']),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.serverError)),
      );
    });

    test('真的改版（JSON 结构变了，但页面本身是正常的）→ 仍是 PAGE_CHANGED', () {
      expect(looksLikeServerError('{"code":"0","data":{"unexpected":1}}'),
          isFalse);
      expect(
        () => listRows(
            '<html><body>没有权限看这个页面</body></html>', const <String>['kbList']),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.pageChanged)),
      );
    });

    test('请求记录里，200 的错误页不会被打成"正常"', () async {
      const body =
          '<html><head><title>500 Internal Server Error</title></head></html>';
      final logs = <RequestLog>[];
      final fake = FakeTransport(<RawHttpResponse>[_response(200, body: body)]);
      final client = _client(fake, onRequest: logs.add);
      await client.get('$_root/kbcx/xskbcx_cxXsKb.html');

      expect(logs.single.status, 200);
      expect(logs.single.issue, '返回错误页', reason: '状态码正常也要标出正文是错误页');
    });

    test('请求记录里，正常页面不带 issue', () async {
      final logs = <RequestLog>[];
      final fake = FakeTransport(<RawHttpResponse>[
        _response(200,
            body: '{"code":"0","kbList":[]}',
            contentType: 'application/json; charset=utf-8'),
      ]);
      final client = _client(fake, onRequest: logs.add);
      await client.get('$_root/kbcx/xskbcx_cxXsKb.html');
      expect(logs.single.issue, isNull);
    });

    test('外网被拦截的「访问出错-403」页（HTTP 200）→ ACCESS_FORBIDDEN', () {
      const body = '<html><head><title>访问出错-403</title></head>'
          '<body><p>访问策略禁止您访问该网站</p><small>错误代码：403</small></body></html>';
      expect(looksLikeAccessForbidden(body), isTrue);
      expect(looksLikeServerError(body), isFalse);
      expect(
        () => listRows(body, const <String>['kbList']),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.accessForbidden)),
      );
    });

    test('正方系统异常页（标题为「访问出错」，HTTP 200）→ SERVER_ERROR，不误判为 ACCESS_FORBIDDEN', () {
      const body = '<html><head><title>访问出错</title></head>'
          '<body><div class="error_text">系统忙，请稍候重试！</div></body></html>';
      expect(looksLikeServerError(body), isTrue);
      expect(looksLikeAccessForbidden(body), isFalse);
      expect(
        () => listRows(body, const <String>['kbList']),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.serverError)),
      );
    });

    test('统一分类器 inspectResponse 正确区分 403 拦截、500 服务端故障与合法响应', () {
      // 5xx 状态码
      expect(
        inspectResponse(statusCode: 502, body: '').isServerError,
        isTrue,
      );

      // 正方 500 页面（HTTP 200）
      const zf500 =
          '<html><head><title>访问出错</title></head><body>维护中</body></html>';
      final d500 = inspectResponse(statusCode: 200, body: zf500);
      expect(d500.isServerError, isTrue);
      expect(d500.isAccessForbidden, isFalse);
      expect(d500.detail, contains('访问出错'));

      // 防火墙 403 页面（HTTP 200）
      const waf403 =
          '<html><head><title>访问出错-403</title></head><body>访问策略禁止访问</body></html>';
      final d403 = inspectResponse(statusCode: 200, body: waf403);
      expect(d403.isAccessForbidden, isTrue);
      expect(d403.isServerError, isFalse);
      expect(d403.detail, contains('访问出错-403'));

      // 校园网限制纯文本
      const campusOnly = '<html><body>仅限校园网内访问</body></html>';
      final dCampus = inspectResponse(statusCode: 200, body: campusOnly);
      expect(dCampus.isAccessForbidden, isTrue);

      // 正常 JSON 响应
      expect(
        inspectResponse(statusCode: 200, body: '{"code":"0","kbList":[]}').isOk,
        isTrue,
      );
    });

    test('listRows 正确处理 null 与空数组而无需魔法字符串特判', () {
      expect(listRows('null', const <String>['kbList']), isEmpty);
      expect(listRows('[]', const <String>['kbList']), isEmpty);
      expect(listRows('{"kbList": null}', const <String>['kbList']), isEmpty);
      expect(listRows('{"kbList":[]}', const <String>['kbList']), isEmpty);
    });

    test('302 跳转到外部拦截页「访问出错-403」→ ACCESS_FORBIDDEN', () async {
      const blockHtml = '<html><head><title>访问出错-403</title></head>'
          '<body>访问策略禁止您访问该网站（错误代码：403）</body></html>';
      final fake = FakeTransport(<RawHttpResponse>[
        _response(302, location: 'http://jw.example.edu.cn:8080/block.html'),
        _response(
          200,
          url: 'http://jw.example.edu.cn:8080/block.html',
          body: blockHtml,
        ),
      ]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.accessForbidden)),
      );
    });

    test('HTTP 403 访问策略拦截页 → ACCESS_FORBIDDEN', () async {
      const blockHtml = '<html><head><title>访问出错-403</title></head>'
          '<body>访问策略禁止您访问该网站</body></html>';
      final fake = FakeTransport(<RawHttpResponse>[
        _response(403, body: blockHtml),
      ]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.accessForbidden)),
      );
    });

    test('正方 ZFSOFT-SERVER 404/405 等通用错误页 → SERVER_ERROR 并保留真实状态码', () async {
      const zf404Html = '<!doctype html><html lang="zh"><head>'
          '<title>HTTP Status 404 – 未找到</title></head>'
          '<body><h1>HTTP Status 404 – 未找到</h1><hr class="line" />'
          '<p><b>Type</b> Status Report</p>'
          '<p><b>消息</b> /jwglxt/kbcx/xskbcx_cxXskbcxIndex.html</p>'
          '<p><b>描述</b> 源服务器未能找到目标资源的表示或者是不愿公开一个已经存在的资源表示。</p>'
          '<hr class="line" /><h3>ZFSOFT-SERVER</h3></body></html>';
      const zf405Html = '<!doctype html><html lang="zh"><head>'
          '<title>HTTP Status 405 – 方法不允许</title></head>'
          '<body><h1>HTTP Status 405 – 方法不允许</h1>'
          '<p><b>Type</b> Status Report</p><h3>ZFSOFT-SERVER</h3></body></html>';

      expect(looksLikeServerError(zf404Html), isTrue);
      expect(looksLikeServerError(zf405Html), isTrue);
      expect(looksLikeAccessForbidden(zf404Html), isFalse);

      final d404 = inspectResponse(statusCode: 404, body: zf404Html);
      expect(d404.isServerError, isTrue);
      expect(d404.httpStatus, 404);
      expect(d404.detail, contains('HTTP Status 404 – 未找到'));

      // 即使网关包装成 HTTP 200，也能从 Tomcat/ZFSOFT-SERVER 模板提取真实状态码。
      final d200 = inspectResponse(statusCode: 200, body: zf404Html);
      expect(d200.isServerError, isTrue);
      expect(d200.httpStatus, 404);

      final d405 = inspectResponse(statusCode: 200, body: zf405Html);
      expect(d405.isServerError, isTrue);
      expect(d405.httpStatus, 405);

      // 空响应体的非 2xx（除 401/403）同样归为 serverError 并保留状态码。
      final empty404 = inspectResponse(statusCode: 404, body: '');
      expect(empty404.isServerError, isTrue);
      expect(empty404.httpStatus, 404);
      final empty400 = inspectResponse(statusCode: 400, body: '');
      expect(empty400.isServerError, isTrue);
      expect(empty400.httpStatus, 400);

      // listRows 与 requireQueryPage 均抛出 serverError 并透传真实 httpStatus。
      expect(
        () => listRows(zf404Html, const <String>['kbList'], statusCode: 404),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.serverError)
            .having((e) => e.httpStatus, 'httpStatus', 404)),
      );
      expect(
        () => listRows(zf404Html, const <String>['kbList'], statusCode: 200),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.serverError)
            .having((e) => e.httpStatus, 'httpStatus', 404)),
      );
      expect(
        () => listRows(zf405Html, const <String>['kbList'], statusCode: 200),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.serverError)
            .having((e) => e.httpStatus, 'httpStatus', 405)),
      );
      expect(
        () => requireQueryPage(zf404Html, 404),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.serverError)
            .having((e) => e.httpStatus, 'httpStatus', 404)),
      );

      // RequestLog 标记明确的 HTTP 404 issue。
      final logs = <RequestLog>[];
      final fake = FakeTransport(<RawHttpResponse>[
        _response(404, body: zf404Html),
      ]);
      final client = _client(fake, onRequest: logs.add);
      await client.get('$_root/kbcx/xskbcx_cxXskbcxIndex.html');
      expect(logs.single.status, 404);
      expect(logs.single.issue, 'HTTP 404');
    });

    test('fetchTerms 遇到源服务器 404 页直接抛出 SERVER_ERROR (404) 而不是 PAGE_CHANGED',
        () async {
      const zf404Html = '<!doctype html><html lang="zh"><head>'
          '<title>HTTP Status 404 – 未找到</title></head>'
          '<body><h1>HTTP Status 404 – 未找到</h1>'
          '<p><b>Type</b> Status Report</p>'
          '<p><b>消息</b> /jwglxt/kbcx/xskbcx_cxXskbcxIndex.html</p>'
          '<p><b>描述</b> 源服务器未能找到目标资源的表示或者是不愿公开一个已经存在的资源表示。</p>'
          '<h3>ZFSOFT-SERVER</h3></body></html>';

      final fake = FakeTransport(<RawHttpResponse>[
        _response(
          404,
          url: '$_root/kbcx/xskbcx_cxXskbcxIndex.html?gnmkdm=N2151',
          body: zf404Html,
        ),
      ]);
      final client = ZhengfangClient(ZfClientConfig(
        baseUrl: _root,
        endpoints: qustZfEndpoints,
        transport: fake.call,
      ));
      addTearDown(client.dispose);

      await expectLater(
        client.fetchTerms(),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.serverError)
            .having((e) => e.httpStatus, 'httpStatus', 404)),
      );
      expect(fake.seen.length, 1, reason: '识别到源服务器 404 后立即报错，不盲目继续回退');
    });

    test('getImage 遇到 404 或 200 包装错误页报 SERVER_ERROR，而非 PAGE_CHANGED', () async {
      const zf404Html =
          '<html><head><title>HTTP Status 404 – 未找到</title></head>'
          '<body><h1>HTTP Status 404 – 未找到</h1><h3>ZFSOFT-SERVER</h3></body></html>';
      final fake404 = FakeTransport(<RawHttpResponse>[
        _response(404, url: '$_root/kaptcha', body: zf404Html),
      ]);
      final client404 = _client(fake404);
      await expectLater(
        client404.getImage('$_root/kaptcha'),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.serverError)
            .having((e) => e.httpStatus, 'httpStatus', 404)),
      );

      final fake200 = FakeTransport(<RawHttpResponse>[
        _response(200, url: '$_root/kaptcha', body: zf404Html),
      ]);
      final client200 = _client(fake200);
      await expectLater(
        client200.getImage('$_root/kaptcha'),
        throwsA(isA<AcademicError>()
            .having((e) => e.code, 'code', ErrorCode.serverError)
            .having((e) => e.httpStatus, 'httpStatus', 404)),
      );
    });
  });

  group('状态码映射与重试', () {
    test('401 → SESSION_EXPIRED，403（即使无特定拦截正文）→ ACCESS_FORBIDDEN', () async {
      final fake401 = FakeTransport(<RawHttpResponse>[_response(401)]);
      final client401 = _client(fake401);
      await expectLater(
        client401.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.sessionExpired)),
      );

      final fake403 =
          FakeTransport(<RawHttpResponse>[_response(403, body: '')]);
      final client403 = _client(fake403);
      await expectLater(
        client403.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.accessForbidden)
            .having((error) => error.httpStatus, 'httpStatus', 403)),
      );
    });

    test('读请求 5xx → SERVER_ERROR（与"网络断了"分开）', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(503)]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(
          isA<AcademicError>()
              .having((error) => error.code, 'code', ErrorCode.serverError)
              .having((error) => error.httpStatus, 'httpStatus', 503),
        ),
      );
    });

    test('429 → SERVER_ERROR（限流也属于服务端拒绝服务）', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(429)]);
      final client = _client(fake);
      await expectLater(
        client.get('$_root/kbcx/xskbcx_cxXsKb.html'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.serverError)),
      );
    });

    test('读请求网络中断自动重试一次后成功', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(200, body: 'ok')]);
      fake.failuresBeforeSuccess = 1;
      final client = _client(fake);
      final result = await client.get('$_root/xtgl/index_initMenu.html');
      expect(result.body, 'ok');
      expect(fake.seen.length, 2);
    });

    test('写请求网络中断不重试，报 RESULT_UNKNOWN', () async {
      final fake = FakeTransport(<RawHttpResponse>[_response(200)]);
      fake.failuresBeforeSuccess = 1;
      final client = _client(fake);
      await expectLater(
        client.postForm('$_root/xsxk/xsxk_xsxkList.html',
            <String, String>{'a': '1'}, const HttpRequestOptions(write: true)),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.resultUnknown)),
      );
      expect(fake.seen.length, 1);
    });

    test('响应体超限报 PAGE_CHANGED', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        RawHttpResponse(
          status: 200,
          url: '$_root/x',
          bytes: Uint8List(64),
          headers: const <String, List<String>>{
            'content-type': <String>['text/html'],
          },
        ),
      ]);
      final client = _client(fake, maxBodyBytes: 16);
      await expectLater(
        client.get('$_root/x'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.pageChanged)),
      );
    });
  });

  group('字符集与图片', () {
    test('latin1 页面按声明解码，并记住页面字符集', () async {
      final latin1 = Encoding.getByName('latin1')!;
      final fake = FakeTransport(<RawHttpResponse>[
        RawHttpResponse(
          status: 200,
          url: '$_root/x',
          bytes: Uint8List.fromList(latin1.encode('caf\u00e9')),
          headers: const <String, List<String>>{
            'content-type': <String>['text/html; charset=iso-8859-1'],
          },
        ),
      ]);
      final client = _client(fake);
      final result = await client.get('$_root/x');
      expect(result.body, 'café');
      expect(client.charset, 'iso-8859-1');
    });

    test('GBK 等 Dart 原生不支持的字符集按 utf-8 容错兜底，不抛异常', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        RawHttpResponse(
          status: 200,
          url: '$_root/x',
          bytes: Uint8List.fromList(utf8.encode('教学管理信息服务平台')),
          headers: const <String, List<String>>{
            'content-type': <String>['text/html; charset=gbk'],
          },
        ),
      ]);
      final client = _client(fake);
      final result = await client.get('$_root/x');
      expect(result.body, '教学管理信息服务平台');
    });

    test('getImage：PNG 魔数通过，登录页内容报 PAGE_CHANGED', () async {
      final png = Uint8List.fromList(<int>[
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
        0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
      ]);
      final fake = FakeTransport(<RawHttpResponse>[
        RawHttpResponse(
          status: 200,
          url: '$_root/kaptcha',
          bytes: png,
          headers: const <String, List<String>>{
            'content-type': <String>['image/png'],
          },
        ),
      ]);
      final client = _client(fake);
      final image = await client.getImage('$_root/kaptcha');
      expect(image.mimeType, 'image/png');

      final loginPage = FakeTransport(<RawHttpResponse>[
        _response(200, body: '<html><title>用户登录</title></html>'),
      ]);
      final client2 = _client(loginPage);
      await expectLater(
        client2.getImage('$_root/kaptcha'),
        throwsA(isA<AcademicError>()
            .having((error) => error.code, 'code', ErrorCode.pageChanged)),
      );
    });

    test('sniffMimeType 覆盖常见图片格式', () {
      expect(
          sniffMimeType(Uint8List.fromList(
              <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])),
          'image/png');
      expect(
          sniffMimeType(
              Uint8List.fromList(<int>[0x47, 0x49, 0x46, 0x38, 0x39, 0x61])),
          'image/gif');
      expect(sniffMimeType(Uint8List.fromList(<int>[0xff, 0xd8, 0xff, 0xe0])),
          'image/jpeg');
      expect(sniffMimeType(Uint8List.fromList(<int>[0x42, 0x4d, 0x00])),
          'image/bmp');
      expect(sniffMimeType(Uint8List.fromList(utf8.encode('<html>'))),
          'application/octet-stream');
    });
  });

  group('dart:io 真实传输', () {
    test('套接字下 Set-Cookie 收集、Cookie 回发、表单体保真、重定向跟随', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final received = <String>[];
      server.listen((HttpRequest request) async {
        final body = await utf8.decodeStream(request);
        final cookie = request.cookies.isEmpty
            ? '-'
            : request.cookies
                .map((item) => '${item.name}=${item.value}')
                .join('; ');
        received.add(
            '${request.method} ${request.uri.path} cookie=[$cookie] body=[$body]');
        request.response.headers
            .add('set-cookie', 'JSESSIONID=socket-1; Path=/');
        if (request.uri.path == '/jwglxt/redir') {
          request.response.statusCode = 302;
          request.response.headers
              .set(HttpHeaders.locationHeader, '/jwglxt/echo');
        }
        request.response.write('ok:${request.uri.path}');
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));

      final base = 'http://127.0.0.1:${server.port}/jwglxt';
      final cookies = CookieStore(baseUrl: base);
      final transport = DartIoTransport();
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: cookies,
        allowedHosts: <String>['127.0.0.1:${server.port}'],
        protocol: SchoolProtocol.http,
        transport: transport.call,
        onDispose: transport.close,
      ));

      try {
        // 第一次请求：服务端种下 JSESSIONID，此时请求头里还没有 Cookie。
        final echo = await client.get('$base/echo');
        expect(echo.body, 'ok:/jwglxt/echo');
        expect(received.last, contains('cookie=[-]'));

        // 第二次请求：CookieStore 把 JSESSIONID 带上。
        await client.get('$base/echo');
        expect(received.last, contains('cookie=[JSESSIONID=socket-1]'));

        final form = await client.postForm('$base/form', <String, String>{
          'yhm': '20240001',
          'mm': 'CIPHER',
        });
        expect(form.body, 'ok:/jwglxt/form');
        expect(received.last,
            'POST /jwglxt/form cookie=[JSESSIONID=socket-1] body=[yhm=20240001&mm=CIPHER]');

        final redirected = await client.get('$base/redir');
        expect(redirected.body, 'ok:/jwglxt/echo');
        expect(received.last, contains('cookie=[JSESSIONID=socket-1]'));
      } finally {
        client.close();
      }
    });
  });

  group('主机限速 (paceHosts)', () {
    test('默认 AcademicHttpOptions 不硬编码 jw.cqiivc.com 限速', () async {
      const cqRoot = 'https://jw.cqiivc.com/jwglxt';
      final fake = FakeTransport(<RawHttpResponse>[
        _response(200, body: 'ok1', url: '$cqRoot/a'),
        _response(200, body: 'ok2', url: '$cqRoot/b'),
      ]);
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: cqRoot),
        allowedHosts: const <String>['jw.cqiivc.com'],
        protocol: SchoolProtocol.https,
        transport: fake.call,
      ));

      final sw = Stopwatch()..start();
      await client.get('$cqRoot/a');
      await client.get('$cqRoot/b');
      sw.stop();

      expect(fake.seen, hasLength(2));
      expect(sw.elapsedMilliseconds, lessThan(400));
    });

    test('显式配置 paceHosts 生效且按主机大小写规范化', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(200, body: 'ok1'),
        _response(200, body: 'ok2'),
      ]);
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: _root),
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        paceHosts: const <String, int>{'JW.Example.EDU.CN': 60},
        transport: fake.call,
      ));

      final sw = Stopwatch()..start();
      await client.get('$_root/a');
      await client.get('$_root/b');
      sw.stop();

      expect(fake.seen, hasLength(2));
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(45));
    });

    test('非正数 paceHosts 间隔会被忽略', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(200, body: 'ok1'),
        _response(200, body: 'ok2'),
      ]);
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: _root),
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        paceHosts: const <String, int>{'jw.example.edu.cn': 0},
        transport: fake.call,
      ));

      final sw = Stopwatch()..start();
      await client.get('$_root/a');
      await client.get('$_root/b');
      sw.stop();

      expect(fake.seen, hasLength(2));
      expect(sw.elapsedMilliseconds, lessThan(200));
    });

    test('带端口与路径的 paceHosts 键（如 host:443、https://host:8443/jwglxt）仍触发限速',
        () async {
      const cq443Root = 'https://jw.cqiivc.com/jwglxt';
      final fake443 = FakeTransport(<RawHttpResponse>[
        _response(200, body: 'ok1', url: '$cq443Root/a'),
        _response(200, body: 'ok2', url: '$cq443Root/b'),
      ]);
      final client443 = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: cq443Root),
        allowedHosts: const <String>['jw.cqiivc.com'],
        protocol: SchoolProtocol.https,
        paceHosts: const <String, int>{'JW.CQIIVC.COM:443': 60},
        transport: fake443.call,
      ));

      final sw443 = Stopwatch()..start();
      await client443.get('$cq443Root/a');
      await client443.get('$cq443Root/b');
      sw443.stop();

      expect(fake443.seen, hasLength(2));
      expect(sw443.elapsedMilliseconds, greaterThanOrEqualTo(45));

      const cq8443Root = 'https://jw.cqiivc.com:8443/jwglxt';
      final fake8443 = FakeTransport(<RawHttpResponse>[
        _response(200, body: 'ok1', url: '$cq8443Root/a'),
        _response(200, body: 'ok2', url: '$cq8443Root/b'),
      ]);
      final client8443 = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: cq8443Root),
        allowedHosts: const <String>['jw.cqiivc.com:8443'],
        protocol: SchoolProtocol.https,
        paceHosts: const <String, int>{'https://jw.cqiivc.com:8443/jwglxt': 60},
        transport: fake8443.call,
      ));

      final sw8443 = Stopwatch()..start();
      await client8443.get('$cq8443Root/a');
      await client8443.get('$cq8443Root/b');
      sw8443.stop();

      expect(fake8443.seen, hasLength(2));
      expect(sw8443.elapsedMilliseconds, greaterThanOrEqualTo(45));
    });

    test('同主机后置 0 覆盖可关闭限速', () async {
      final fake = FakeTransport(<RawHttpResponse>[
        _response(200, body: 'ok1'),
        _response(200, body: 'ok2'),
      ]);
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: _root),
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        paceHosts: const <String, int>{
          'jw.example.edu.cn': 80,
          'JW.EXAMPLE.EDU.CN:443': 0,
        },
        transport: fake.call,
      ));

      final sw = Stopwatch()..start();
      await client.get('$_root/a');
      await client.get('$_root/b');
      sw.stop();

      expect(fake.seen, hasLength(2));
      expect(sw.elapsedMilliseconds, lessThan(40));
    });
  });

  group('生命周期与释放 (close)', () {
    test('close() 幂等仅调用一次 onDispose，且释放后请求报 cancelled', () async {
      var disposeCalls = 0;
      final fake = FakeTransport(<RawHttpResponse>[
        _response(200, body: 'ok'),
      ]);
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: _root),
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        transport: fake.call,
        onDispose: () => disposeCalls += 1,
      ));

      client.close();
      client.close();
      expect(disposeCalls, 1);

      await expectLater(
        client.get('$_root/a'),
        throwsA(
          isA<AcademicError>().having(
            (e) => e.code,
            'code',
            ErrorCode.cancelled,
          ),
        ),
      );
      expect(fake.seen, isEmpty);
      expect(
        () => client.allowHost('extra.example.edu.cn'),
        throwsA(
          isA<AcademicError>().having(
            (e) => e.code,
            'code',
            ErrorCode.cancelled,
          ),
        ),
      );
      expect(client.allowedHosts, const <String>['jw.example.edu.cn']);
    });

    test('请求在途期间 close() 会立即中止并抛 cancelled', () async {
      final entered = Completer<void>();
      final gate = Completer<RawHttpResponse>();
      final client = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: _root),
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        transport: (RawHttpRequest req) {
          entered.complete();
          return gate.future;
        },
      ));

      final future = client.get('$_root/a');
      await entered.future;
      client.close();
      gate.complete(_response(200, body: 'late'));

      await expectLater(
        future,
        throwsA(
          isA<AcademicError>().having(
            (e) => e.code,
            'code',
            ErrorCode.cancelled,
          ),
        ),
      );
    });

    test('inspectResponse 按状态码识别 403 与 502', () {
      expect(
        inspectResponse(statusCode: 403, body: '', isAuth: true)
            .isAccessForbidden,
        isTrue,
      );
      expect(
        inspectResponse(statusCode: 502, body: '').isServerError,
        isTrue,
      );
    });

    test('RequestLog 记录耗时/重定向/大小并在超时或断网时记录 status=0', () async {
      final logs = <RequestLog>[];
      final fake = FakeTransport(<RawHttpResponse>[
        _response(
          302,
          location: '/jwglxt/xtgl/index_initMenu.html',
          url: '$_root/xtgl/login_slogin.html',
        ),
        _response(200, body: 'ok', url: '$_root/xtgl/index_initMenu.html'),
      ]);
      final client = _client(fake, onRequest: logs.add);
      await client.get('$_root/xtgl/login_slogin.html');

      expect(logs.length, 2);
      expect(logs[0].status, 302);
      expect(logs[0].redirectTo, '$_root/xtgl/index_initMenu.html');
      expect(logs[0].durationMs, isNotNull);
      expect(logs[1].responseBytes, 2);
      expect(logs[1].bodyPreview, 'ok');

      final netLogs = <RequestLog>[];
      final failing = AcademicHttpClient(AcademicHttpOptions(
        cookies: CookieStore(baseUrl: _root),
        allowedHosts: const <String>['jw.example.edu.cn'],
        protocol: SchoolProtocol.https,
        transport: (_) => Future<RawHttpResponse>.error(Exception('down')),
        onRequest: netLogs.add,
      ));
      await expectLater(
        failing.get('$_root/a'),
        throwsA(isA<AcademicError>()),
      );
      expect(netLogs.length, 1);
      expect(netLogs.last.status, 0);
      expect(netLogs.last.errorCode, ErrorCode.networkRetryable.wire);
    });

    test('resolveUrl 保留目录尾部斜杠，302 /jwglxt -> /jwglxt/ 不死循环', () async {
      expect(
        resolveUrl('https://jw.example.edu.cn/jwglxt', '/jwglxt/'),
        'https://jw.example.edu.cn/jwglxt/',
      );
      expect(
        resolveUrl('https://jw.example.edu.cn/jwglxt/xtgl/', 'kaptcha'),
        'https://jw.example.edu.cn/jwglxt/xtgl/kaptcha',
      );
      expect(
        resolveUrl('https://jw.example.edu.cn/jwglxt/a/b', '..'),
        'https://jw.example.edu.cn/jwglxt/',
      );
      expect(
        resolveUrl('https://jw.example.edu.cn/jwglxt', '/jwglxt/?a=1'),
        'https://jw.example.edu.cn/jwglxt/?a=1',
      );

      final fake = FakeTransport(<RawHttpResponse>[
        _response(302, location: '/jwglxt/', url: _root),
        _response(200, body: 'ok', url: '$_root/'),
      ]);
      final client = _client(fake);
      final resp = await client.get(_root);
      expect(resp.status, 200);
      expect(resp.url, '$_root/');
      expect(
        fake.seen.map((r) => r.url.toString()).toList(),
        <String>[_root, '$_root/'],
      );
    });
  });
}
