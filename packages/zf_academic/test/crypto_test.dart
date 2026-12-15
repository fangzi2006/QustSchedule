import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:zf_academic/src/crypto.dart';
import 'package:zf_academic/zf_academic.dart';

// 来自 plugin-starter-v3/tests/protocol-auth.test.mjs 与主分支
// ZhengfangCasProtocolTest.kt 共用的对拍锚点：同一 modulus/exponent/明文必须得到同一密文。
// TS 参考实现（zf-academic-client/test/crypto.test.ts）用同一组常量。
const _casModulus =
    'b1d2af160ebaa47adfef6e4f98a6f1045bd6dc5bfba4bf427c9a653307424d955'
    'bf9bbe79a6f5444b7bb04dc8fd4d4c36063d67fbab5c6732b6a2ed6bbf6f45d';
const _casCipherTest1234 =
    '67c1c3ced32581ae2625105404296e398ce4c021eec4483f55ba63b7f4752c09'
    '70b92d0c17c50481346d8d2fc5d89ff906d35091a0792f74e0b0ff5ce977a370';

// 1024 位 RSA 测试密钥对（与 pointycastle PKCS1Encoding(RSAEngine()) 黄金向量交叉验证）。
const _testRsaModulusHex =
    '95fdbea239f02786dedbdd78cd432bc0b5fdb1d276f3f9c41e085be88e408233'
    'b61fb4ab7bcde090e951412cda1e9886898f8a9609789fb0f505c1d916e04a3b'
    '3e16e24fd884fba668f150d789bf0932f922c18d0c130225526e3ccc4afdebce'
    'a3220051b9f1fb8b070cd7bbb5176362392ad99df240fce5bd1e3993170c9c37';
const _testRsaExponentHex = '10001';
const _testRsaPrivateExponentHex =
    '4f2d020b9aaff5fd90f8d8e122e1596041f16883e3fd08148991fa0a39c53db5'
    'd466ca355786270bf7cdc7acc87b2c22a0ccdfe83199b61a704d18b5e30884c6'
    '0bc4315fc63756259611976af6cbcfda582f4c6b6b5de8ec72afb48ce6d769bc'
    '24db343f630dd3d9d6856bf9443d4de3d8e86fd80b646abcf7f25a1e2c51ca71';

// 与 pointycastle PKCS1Encoding(RSAEngine()) 对拍的确定性 PKCS#1 v1.5 黄金密文
// （PS 字节为 0x01, 0x02, ..., 0x75，明文 'Test1234'）。
const _goldenPkcs1CipherTest1234 =
    'HM5zJyPq2V4fExzbxIVRcpBXsnBqDyA4sl0sD1CL2lK89lOguh7w2eU2UdBRpKUz'
    'RUvIzX4NYF2vanGL+Z+OuZDkX3khOGllsd2r27BjJLMAts8AZwvo1lroznqCLJIc'
    'XFk+zz2k/LrVV7OxxwYZcLqwPNK+hy8PFaoWq22ahoE=';

final _testModulus = BigInt.parse(_testRsaModulusHex, radix: 16);
final _testExponent = BigInt.parse(_testRsaExponentHex, radix: 16);
final _testPrivateExponent =
    BigInt.parse(_testRsaPrivateExponentHex, radix: 16);
final _testPublicKey = RsaPublicKey(_testModulus, _testExponent);
final _testPrivateKey = RsaPrivateKey(_testModulus, _testPrivateExponent);

/// 确定性步进随机数源：依次返回 0, 1, 2, ...，配合 `1 + nextInt(255)` 生成 0x01..0xFF 填充。
final class _SequentialRandom implements Random {
  int _counter = 0;

  @override
  bool nextBool() => (_counter++ & 1) == 1;

  @override
  double nextDouble() => 0;

  @override
  int nextInt(int max) => (_counter++) % max;
}

void main() {
  group('正方定制 CAS 加密（无填充裸 RSA + 自定义分块）', () {
    test('CAS 加密的确定性向量（已知答案对拍）', () {
      expect(
        zfCasEncryptPassword('Test1234', _casModulus, '10001'),
        _casCipherTest1234,
      );
    });

    test('分块长度随模数变化：512 位模数块长 62 码元，多块空格连接且都落在模数内', () {
      final modulus = bigIntFromBytes(hexToBytes(_casModulus));
      expect(
        zfCasEncryptPassword('a', _casModulus, '10001').contains(' '),
        isFalse,
      );
      final blocks =
          zfCasEncryptPassword('a' * 64, _casModulus, '10001').split(' ');
      expect(blocks.length, 2, reason: '64 个字符应分成两块');
      for (final block in blocks) {
        expect(RegExp(r'^[0-9a-f]{1,128}$').hasMatch(block), isTrue);
        expect(bigIntFromBytes(hexToBytes(block)) < modulus, isTrue);
      }
      // 确定性：同样输入必须得到同样输出。
      expect(
        zfCasEncryptPassword('a' * 64, _casModulus, '10001'),
        blocks.join(' '),
      );
    });

    test('UTF-16 码元语义：中文密码可用且格式正确', () {
      final cipher = zfCasEncryptPassword('密码', _casModulus, '10001');
      expect(cipher.contains(' '), isFalse);
      expect(RegExp(r'^[0-9a-f]+$').hasMatch(cipher), isTrue);
    });

    test('会拒绝畸形公钥，而不是发出可疑请求', () {
      expect(
        () => zfCasEncryptPassword('x', 'zz', '10001'),
        throwsA(
          isA<AcademicError>().having(
            (error) => error.code,
            'code',
            ErrorCode.pageChanged,
          ),
        ),
      );
      expect(
        () => zfCasEncryptPassword('x', _casModulus, ''),
        throwsA(isA<AcademicError>()),
      );
    });
  });

  group('表单登录 PKCS#1 v1.5 加密（纯 Dart BigInt.modPow）', () {
    test('确定性黄金向量与 PointyCastle PKCS1Encoding 100% 字节一致', () {
      final cipher = rsaEncryptPkcs1(
        _testPublicKey,
        'Test1234',
        random: _SequentialRandom(),
      );
      expect(cipher, _goldenPkcs1CipherTest1234);
      expect(rsaDecryptPkcs1(_testPrivateKey, cipher), 'Test1234');
    });

    test('加密结果能被私钥解回明文；两次加密不同（Random.secure 随机填充）', () {
      final cipher = rsaEncryptPkcs1(_testPublicKey, 'Test1234');
      expect(rsaDecryptPkcs1(_testPrivateKey, cipher), 'Test1234');
      expect(rsaEncryptPkcs1(_testPublicKey, 'Test1234'), isNot(cipher));
    });

    test('学校给 base64 modulus/exponent：产出可解密密文，长度与 1024 位密钥匹配', () {
      final modulus = base64.encode(bigIntToBytes(_testPublicKey.modulus));
      final exponent = base64.encode(bigIntToBytes(_testPublicKey.exponent));
      const password = 'p@ssw0rd-Synthetic123';
      final cipher = zfFormEncryptPassword(modulus, exponent, password);
      expect(
        cipher.length,
        172,
        reason: '1024 位密钥 → 128 字节密文 → 172 个 base64 字符'
            '（青岛科技大学实测同值）',
      );
      expect(rsaDecryptPkcs1(_testPrivateKey, cipher), password);
    });

    test('支持 UTF-8 非 ASCII 密码往返，超长明文拒绝而非静默截断', () {
      const password = '青科密码#2026!';
      final cipher = rsaEncryptPkcs1(_testPublicKey, password);
      expect(rsaDecryptPkcs1(_testPrivateKey, cipher), password);
      expect(
        () => rsaEncryptPkcs1(_testPublicKey, 'a' * 118),
        throwsA(
          isA<AcademicError>().having(
            (error) => error.code,
            'code',
            ErrorCode.validationFailed,
          ),
        ),
      );
    });

    test('畸形 modulus 直接报错，不带着垃圾数据继续', () {
      expect(
        () => zfFormEncryptPassword('not base64!!', 'AQAB', 'x'),
        throwsA(isA<AcademicError>()),
      );
    });

    test('编码助手：base64 / hex / BigInt 往返', () {
      final bytes = Uint8List.fromList([0, 1, 127, 128, 255, 0x0a]);
      expect(base64FromBytes(bytes), base64.encode(bytes));
      expect(hexToBytes('0a0bff'), Uint8List.fromList([0x0a, 0x0b, 0xff]));
      expect(bytesToHex(Uint8List.fromList([0x0a, 0x0b, 0xff])), '0a0bff');
      expect(bigIntFromBytes(hexToBytes('0100')), BigInt.from(256));
      expect(bigIntToBytes(BigInt.from(256)), Uint8List.fromList([1, 0]));
      expect(hexToBytes('a'), Uint8List.fromList([0x0a]), reason: '奇数长度补零');
    });
  });
}
