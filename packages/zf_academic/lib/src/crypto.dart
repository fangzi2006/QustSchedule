/// 密码加密（纯 Dart 实现，零第三方加密库依赖）。
///
/// 新正方有两种密码提交方式：
///
///  1. **表单登录**：`xtgl/login_getPublicKey.html` 返回 base64 的 modulus / exponent
///     → RSA/ECB/PKCS1Padding（RFC 8017 §7.2.1，PKCS#1 v1.5 随机填充）→ base64。
///  2. **统一认证（CAS）**：`v2/getPubKey` 返回 hex 公钥 → 无填充裸 RSA + 自定义分块。
///
/// 两条链路的数学结果均由黄金向量单测锁定。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'errors.dart';

final RegExp _hexOnlyRe = RegExp(r'^[0-9a-fA-F]+$');
final RegExp _casModulusRe = RegExp(r'^[0-9a-fA-F]{128,1024}$');
final RegExp _casExponentRe = RegExp(r'^[0-9a-fA-F]{1,8}$');
final Random _secureRandom = Random.secure();

/// 纯 Dart RSA 公钥。
final class RsaPublicKey {
  final BigInt modulus;
  final BigInt exponent;

  const RsaPublicKey(this.modulus, this.exponent);
}

/// 纯 Dart RSA 私钥（测试 / 排障解密验证用）。
final class RsaPrivateKey {
  final BigInt modulus;
  final BigInt privateExponent;

  const RsaPrivateKey(this.modulus, this.privateExponent);
}

// ---------------------------------------------------------------------------
// 编码助手
// ---------------------------------------------------------------------------

/// base64 解码。学校公钥格式非法时抛 PAGE_CHANGED，而不是带着垃圾数据继续走。
Uint8List bytesFromBase64(String value) {
  try {
    return base64.decode(value);
  } on FormatException catch (error) {
    throw AcademicError(ErrorCode.pageChanged, '学校公钥格式无效', cause: error);
  }
}

String base64FromBytes(Uint8List bytes) => base64.encode(bytes);

/// hex 解码。奇数长度自动前面补零；非 hex 字符抛 PAGE_CHANGED。
Uint8List hexToBytes(String value) {
  if (!_hexOnlyRe.hasMatch(value)) {
    throw AcademicError(ErrorCode.pageChanged, '学校公钥格式无效');
  }
  final padded = value.length.isOdd ? '0$value' : value;
  final out = Uint8List(padded.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(padded.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String bytesToHex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// 大端字节 → BigInt（前导零不影响取值）。
BigInt bigIntFromBytes(Uint8List bytes) {
  var result = BigInt.zero;
  for (final byte in bytes) {
    result = (result << 8) | BigInt.from(byte);
  }
  return result;
}

/// BigInt → 最小大端字节表示。
Uint8List bigIntToBytes(BigInt value) {
  if (value == BigInt.zero) return Uint8List(1);
  final bytes = <int>[];
  var rest = value;
  while (rest > BigInt.zero) {
    bytes.insert(0, (rest & BigInt.from(0xff)).toInt());
    rest >>= 8;
  }
  return Uint8List.fromList(bytes);
}

/// BigInt → 固定 [length] 字节的大端表示（不足高位补 0，对齐 RSAES-PKCS1-v1_5 定长密文）。
Uint8List _bigIntToFixedBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var rest = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (rest & BigInt.from(0xff)).toInt();
    rest >>= 8;
  }
  return out;
}

// ---------------------------------------------------------------------------
// RSA
// ---------------------------------------------------------------------------

/// 学校表单登录公钥：base64 的 modulus / exponent。
RsaPublicKey rsaPublicKeyFromBase64(String modulus, String exponent) {
  final n = bigIntFromBytes(bytesFromBase64(modulus));
  final e = bigIntFromBytes(bytesFromBase64(exponent));
  if (n <= BigInt.one || e <= BigInt.zero) {
    throw const AcademicError(ErrorCode.pageChanged, '学校公钥格式无效');
  }
  return RsaPublicKey(n, e);
}

/// RSA/ECB/PKCS1Padding 加密（RFC 8017 §7.2.1，PKCS#1 v1.5 随机填充），输出 base64。
/// 对应 Java 的 `Cipher.getInstance("RSA/ECB/PKCS1Padding")`。
String rsaEncryptPkcs1(
  RsaPublicKey publicKey,
  String text, {
  Random? random,
}) {
  final n = publicKey.modulus;
  final e = publicKey.exponent;
  final k = (n.bitLength + 7) ~/ 8;
  final message = utf8.encode(text);
  if (n <= BigInt.one || e <= BigInt.zero || k < 11) {
    throw const AcademicError(ErrorCode.pageChanged, '学校公钥模数长度无效');
  }
  if (message.length > k - 11) {
    throw const AcademicError(ErrorCode.validationFailed, '密码长度超出公钥加密上限');
  }

  // EM = 0x00 || 0x02 || PS (k - mLen - 3 个非零随机字节) || 0x00 || M
  final psLen = k - message.length - 3;
  final em = Uint8List(k);
  em[0] = 0x00;
  em[1] = 0x02;
  final rng = random ?? _secureRandom;
  for (var i = 0; i < psLen; i++) {
    em[2 + i] = 1 + rng.nextInt(255);
  }
  em[2 + psLen] = 0x00;
  em.setRange(3 + psLen, k, message);

  final encrypted = bigIntFromBytes(em).modPow(e, n);
  return base64.encode(_bigIntToFixedBytes(encrypted, k));
}

/// 校验 / 排障用：用私钥解回 PKCS#1 v1.5 密文。
String rsaDecryptPkcs1(RsaPrivateKey privateKey, String cipherBase64) {
  final n = privateKey.modulus;
  final k = (n.bitLength + 7) ~/ 8;
  final cipherBytes = bytesFromBase64(cipherBase64);
  if (cipherBytes.isEmpty || cipherBytes.length > k) {
    throw const FormatException('PKCS#1 密文长度无效');
  }
  final m = bigIntFromBytes(cipherBytes).modPow(privateKey.privateExponent, n);
  final em = _bigIntToFixedBytes(m, k);
  if (em.length < 11 || em[0] != 0x00 || em[1] != 0x02) {
    throw const FormatException('PKCS#1 填充头校验失败');
  }
  var sep = -1;
  for (var i = 2; i < em.length; i++) {
    if (em[i] == 0x00) {
      sep = i;
      break;
    }
  }
  if (sep < 10) {
    throw const FormatException('PKCS#1 填充长度不足');
  }
  return utf8.decode(em.sublist(sep + 1));
}

/// 新正方表单登录：学校直接给 base64 的 modulus / exponent。
String zfFormEncryptPassword(
        String modulus, String exponent, String password) =>
    rsaEncryptPkcs1(rsaPublicKeyFromBase64(modulus, exponent), password);

/// 正方定制 CAS 的密码加密（无填充裸 RSA + 自定义分块）。
///
/// 规格（与 `ZhengfangRsaCrypto.encryptPassword` 一致）：
/// 反转 UTF-16 码元序列 → 按 chunk 分块 → 块内每两个码元组成小端 16 位数字、
/// 按 2^16 进位拼成大整数 → m^e mod n → 每块输出 16 进制，块间以空格连接。
/// chunk = 2 ×（模数的 16 位数字个数 - 1），与密钥长度联动，必须动态计算。
String zfCasEncryptPassword(
    String password, String modulusHex, String exponentHex) {
  if (!_casModulusRe.hasMatch(modulusHex) ||
      !_casExponentRe.hasMatch(exponentHex) ||
      password.length > 512) {
    throw AcademicError(ErrorCode.pageChanged, '统一认证公钥或密码长度无效');
  }
  final n = bigIntFromBytes(hexToBytes(modulusHex));
  final exponent = bigIntFromBytes(hexToBytes(exponentHex));

  // 块长（码元数）= 2 × (ceil(模数位数 / 16) - 1)。512 位模数 → 62。
  final chunk = 2 * ((n.bitLength + 15) ~/ 16 - 1);
  if (chunk <= 0) throw AcademicError(ErrorCode.pageChanged, '统一认证模数过小');

  // UTF-16 码元序列反转（与主分支 Kotlin `toCharArray().reversed()` 同语义；
  // TS 参考实现对 BMP 密码完全等价）。末尾补 0 到块长的整数倍。
  final units = password.codeUnits.reversed.toList();
  while (units.length % chunk != 0) {
    units.add(0);
  }

  final blocks = <String>[];
  for (var i = 0; i < units.length; i += chunk) {
    var value = BigInt.zero;
    var multiplier = BigInt.one;
    for (var j = 0; j < chunk ~/ 2; j++) {
      final word = units[i + 2 * j] + (units[i + 2 * j + 1] << 8);
      value += BigInt.from(word) * multiplier;
      multiplier <<= 16;
    }
    blocks.add(value.modPow(exponent, n).toRadixString(16));
  }
  return blocks.join(' ');
}
