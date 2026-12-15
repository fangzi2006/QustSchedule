/// 语义化版本号比对工具（遵循 SemVer 2.0 排序规则，兼顾 Flutter `+build` 构建号）。
///
/// 支持常见的版本格式：
/// - `1.2.3`
/// - `v1.2.3` / `V1.2.3`
/// - `1.2.2+31`（带构建号）
/// - `1.2.3-beta.1` / `1.2.3-rc.2+45`（预发布标签）
library;

final RegExp _digitsOnlyRe = RegExp(r'^\d+$');

/// 比对两个版本号 [v1] 与 [v2]。
///
/// 排序优先级：主版本段 (`major.minor.patch`) → 预发布标识（正式版 > 预发布版；
/// 预发布段逐段比对：纯数字按数值、数字 < 非数字、文本按字典序、短序列 < 长序列）
/// → 构建号（`+build`，仅当主版本与预发布完全相同时作为决胜项）。
///
/// 若 [v1] > [v2] 返回正数；
/// 若 [v1] == [v2] 返回 0；
/// 若 [v1] < [v2] 返回负数。
int compareSemanticVersions(String v1, String v2) {
  final clean1 = _cleanVersion(v1);
  final clean2 = _cleanVersion(v2);

  final parts1 = clean1.coreParts;
  final parts2 = clean2.coreParts;

  final maxLen = parts1.length > parts2.length ? parts1.length : parts2.length;
  for (var i = 0; i < maxLen; i++) {
    final p1 = i < parts1.length ? parts1[i] : 0;
    final p2 = i < parts2.length ? parts2[i] : 0;
    if (p1 != p2) {
      return p1.compareTo(p2);
    }
  }

  // 主版本段一致时，先比较预发布标识（正式版 > 预发布版），再比较构建号。
  final pre1 = clean1.preReleaseParts;
  final pre2 = clean2.preReleaseParts;
  if (pre1.isEmpty && pre2.isNotEmpty) return 1;
  if (pre1.isNotEmpty && pre2.isEmpty) return -1;
  if (pre1.isNotEmpty && pre2.isNotEmpty) {
    final preCmp = _comparePreRelease(pre1, pre2);
    if (preCmp != 0) return preCmp;
  }

  // 主版本与预发布段完全一致时，比较构建号（如果有）。
  if (clean1.buildNumber != null && clean2.buildNumber != null) {
    if (clean1.buildNumber != clean2.buildNumber) {
      return clean1.buildNumber!.compareTo(clean2.buildNumber!);
    }
  }

  return 0;
}

int _comparePreRelease(List<String> a, List<String> b) {
  final minLen = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < minLen; i++) {
    final segA = a[i];
    final segB = b[i];
    if (segA == segB) continue;
    final numA = _digitsOnlyRe.hasMatch(segA) ? int.tryParse(segA) : null;
    final numB = _digitsOnlyRe.hasMatch(segB) ? int.tryParse(segB) : null;
    if (numA != null && numB != null) {
      return numA.compareTo(numB);
    }
    if (numA != null) return -1;
    if (numB != null) return 1;
    return segA.compareTo(segB);
  }
  return a.length.compareTo(b.length);
}

/// 检查 [remoteVersion] 是否严格高于 [currentVersion]。
bool isVersionNewer(String remoteVersion, String currentVersion) {
  return compareSemanticVersions(remoteVersion, currentVersion) > 0;
}

/// 解析与清洗版本号。
_ParsedVersion _cleanVersion(String input) {
  var s = input.trim();
  if (s.startsWith('v') || s.startsWith('V')) {
    s = s.substring(1).trim();
  }

  int? buildNum;
  if (s.contains('+')) {
    final plusIndex = s.indexOf('+');
    final buildStr = s.substring(plusIndex + 1).trim();
    buildNum = int.tryParse(buildStr);
    s = s.substring(0, plusIndex);
  }

  var preReleaseParts = const <String>[];
  if (s.contains('-')) {
    final dashIndex = s.indexOf('-');
    final rawPre = s.substring(dashIndex + 1).trim();
    s = s.substring(0, dashIndex);
    if (rawPre.isNotEmpty) {
      preReleaseParts = rawPre
          .split('.')
          .map((seg) => seg.trim())
          .where((seg) => seg.isNotEmpty)
          .toList(growable: false);
    }
  }

  final core = <int>[];
  for (final seg in s.split('.')) {
    core.add(int.tryParse(seg.trim()) ?? 0);
  }
  if (core.isEmpty) {
    core.add(0);
  }

  return _ParsedVersion(
    coreParts: core,
    preReleaseParts: preReleaseParts,
    buildNumber: buildNum,
  );
}

class _ParsedVersion {
  const _ParsedVersion({
    required this.coreParts,
    required this.preReleaseParts,
    required this.buildNumber,
  });

  final List<int> coreParts;
  final List<String> preReleaseParts;
  final int? buildNumber;
}
