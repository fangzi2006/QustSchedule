/// 更新日志页面：展示根目录 CHANGELOG.md 中的版本历史与改进说明。
///
/// 零写死等待 + 零中途卡顿设计：
/// - `< 64KB` 资产直接解码解析（约 1ms），超大文档卸载到后台 Isolate；
/// - 点击入口 [ChangelogPage.open] 在推入路由前给予 24ms 极短竞速窗口，正常 1~2ms 即携数据
///   在 Frame 0 一次性构建并缓存进路由 RepaintBoundary，260ms 滑入全程 0 setState、0 骨架、0 写死等待；
/// - 若偶发超过 24ms 未就绪则立即推入，仅在加载期间以轻量骨架过渡，就绪后立即淡入展示，
///   由行级扁平化 `ListView.builder` 按视口懒构建。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../src/app_version.dart';
import '../src/formatted_text.dart';
import '../src/route_settled.dart';
import '../widgets/changelog_category_badge.dart';
import '../widgets/formatted_text_span.dart';
import '../widgets/page_skeleton.dart';
import '../widgets/tactile_button.dart';

/// 更新日志页面。
class ChangelogPage extends StatefulWidget {
  const ChangelogPage({
    super.key,
    this.initialReleases,
    this.initialErrorMessage,
    this.forceRefresh = false,
  });

  /// 可选的预加载更新日志列表（命中缓存或测试传入时无需再读资产）
  final List<ReleaseLog>? initialReleases;

  /// 可选的初始错误信息（经 [open] 快速竞速捕获异常时直出错误与重试，避免重复失败请求）
  final String? initialErrorMessage;

  /// 是否忽略内存缓存重新加载并解析
  final bool forceRefresh;

  /// 单例静态缓存：解析完成后保留，后续打开 0 I/O
  static List<ReleaseLog>? _cachedReleases;

  /// 并发去重中的在途加载任务
  static Future<List<ReleaseLog>>? _inFlightLoad;

  /// 测试清理静态缓存与在途状态
  @visibleForTesting
  static void resetCache() {
    _cachedReleases = null;
    _inFlightLoad = null;
  }

  /// 读取并解析 CHANGELOG.md（命中缓存直接返回，否则后台 Isolate 并行解码与解析）。
  static Future<List<ReleaseLog>> loadReleases({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _cachedReleases != null) {
      return _cachedReleases!;
    }
    if (!forceRefresh && _inFlightLoad != null) {
      return _inFlightLoad!;
    }

    late final Future<List<ReleaseLog>> future;
    future = _loadAndParseReleases().whenComplete(() {
      if (identical(_inFlightLoad, future)) {
        _inFlightLoad = null;
      }
    });
    _inFlightLoad = future;
    return future;
  }

  static const int _isolateThresholdBytes = 64 * 1024;
  static const Duration _openFastRaceTimeout = Duration(milliseconds: 24);
  static bool _isOpening = false;

  static Future<List<ReleaseLog>> _loadAndParseReleases() async {
    final data = await rootBundle.load('CHANGELOG.md');
    final bytes = Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    // 小于 64KB 直接解析（约 1ms），避免 Android Isolate.run 20~40ms 派生延迟；
    // 超大文档仍卸载后台 Isolate。
    final parsed = bytes.length >= _isolateThresholdBytes
        ? await runInBackground<List<ReleaseLog>>(
            () => parseChangelogBytes(bytes),
          )
        : parseChangelogBytes(bytes);
    final unmodifiable = List<ReleaseLog>.unmodifiable(parsed);
    _cachedReleases = unmodifiable;
    return unmodifiable;
  }

  /// 点击「更新日志」的即时导航入口：
  /// 推入路由前给予极短 24ms 竞速窗口（21KB 资产约 1~2ms 即就绪），
  /// 命中时直接携数据在 Frame 0 一次性构建并缓存进路由 RepaintBoundary，
  /// 260ms 滑入全程 0 setState、0 骨架、0 写死等待；若偶发超过 24ms 则立即推入并在加载期间以骨架过渡。
  static Future<void> open(
    BuildContext context, {
    bool forceRefresh = false,
  }) async {
    if (_isOpening) return;
    _isOpening = true;
    List<ReleaseLog>? preloaded = !forceRefresh ? _cachedReleases : null;
    String? initialError;
    try {
      if (preloaded == null) {
        final future = loadReleases(forceRefresh: forceRefresh);
        try {
          preloaded = await future.timeout(_openFastRaceTimeout);
        } on TimeoutException {
          // 超过 24ms 仍未就绪：不阻塞点击，立即推入并复用同一在途 _inFlightLoad。
        } catch (e) {
          // 捕获竞速期异常并传递给页面直出错误与重试按钮，避免首帧重复失败请求。
          initialError = '无法加载更新日志: $e';
        }
      }
    } finally {
      _isOpening = false;
    }
    if (!context.mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ChangelogPage(
          initialReleases: preloaded,
          initialErrorMessage: initialError,
          forceRefresh: forceRefresh && preloaded == null,
        ),
      ),
    );
  }

  @override
  State<ChangelogPage> createState() => _ChangelogPageState();
}

class _ChangelogPageState extends State<ChangelogPage> {
  List<ReleaseLog>? _releases;
  List<_ChangelogRow> _rows = const <_ChangelogRow>[];
  String? _errorMessage;
  bool _hadInitialData = false;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    final preloaded =
        widget.initialReleases ??
        (!widget.forceRefresh ? ChangelogPage._cachedReleases : null);
    if (preloaded != null) {
      _setReleases(preloaded);
      _hadInitialData = true;
    } else if (widget.initialErrorMessage != null) {
      _errorMessage = widget.initialErrorMessage;
      _hadInitialData = true;
    } else {
      _loadChangelog(forceRefresh: widget.forceRefresh);
    }
  }

  void _setReleases(List<ReleaseLog> releases) {
    _releases = releases;
    _rows = _flattenReleases(releases);
  }

  Future<void> _loadChangelog({required bool forceRefresh}) async {
    final generation = ++_loadGeneration;
    try {
      final parsed = await ChangelogPage.loadReleases(
        forceRefresh: forceRefresh,
      );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _setReleases(parsed);
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _errorMessage = '无法加载更新日志: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Widget body = _buildBody(theme);

    return Scaffold(
      appBar: TactileAppBar(
        leading: const TactileBackButton(),
        title: const Text('更新日志'),
      ),
      body: SafeArea(
        child: _hadInitialData
            ? body
            : AnimatedSwitcher(
                duration: const Duration(milliseconds: 140),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                child: body,
              ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_errorMessage != null) {
      return KeyedSubtree(
        key: const ValueKey<String>('changelog-error'),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 48,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  style: TextStyle(color: theme.colorScheme.error),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                TactileActionButton(
                  variant: TactileActionVariant.tonal,
                  onPressed: () {
                    setState(() {
                      _errorMessage = null;
                      _releases = null;
                      _rows = const <_ChangelogRow>[];
                    });
                    _loadChangelog(forceRefresh: true);
                  },
                  label: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final releases = _releases;
    if (releases == null) {
      return const KeyedSubtree(
        key: ValueKey<String>('changelog-skeleton'),
        child: CardListTransitionPlaceholder(cardCount: 2),
      );
    }

    if (releases.isEmpty) {
      return const KeyedSubtree(
        key: ValueKey<String>('changelog-empty'),
        child: Center(child: Text('暂无更新日志记录')),
      );
    }

    final cardColor =
        theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLowest;
    final currentSide = BorderSide(
      color: theme.colorScheme.primary,
      width: 1.5,
    );
    final normalSide = BorderSide(
      color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
      width: 1.0,
    );
    final descBaseStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.5,
    );
    final itemBaseStyle = theme.textTheme.bodyMedium?.copyWith(height: 1.45);
    final bulletDotColor = theme.colorScheme.primary.withValues(alpha: 0.7);

    // 行级懒构建：将每个版本卡拆分为标题/亮点/分类/单条条目等轻量切片，
    // 首帧仅构建与排版视口内可见的 6~8 行，彻底消除单个超长版本卡一次性建树卡顿。
    return KeyedSubtree(
      key: const ValueKey<String>('changelog-content'),
      child: SelectionArea(
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          itemCount: _rows.length,
          itemBuilder: (context, index) => _buildRow(
            context,
            theme,
            _rows[index],
            cardColor: cardColor,
            currentSide: currentSide,
            normalSide: normalSide,
            descBaseStyle: descBaseStyle,
            itemBaseStyle: itemBaseStyle,
            bulletDotColor: bulletDotColor,
          ),
        ),
      ),
    );
  }

  Widget _buildRow(
    BuildContext context,
    ThemeData theme,
    _ChangelogRow row, {
    required Color cardColor,
    required BorderSide currentSide,
    required BorderSide normalSide,
    required TextStyle? descBaseStyle,
    required TextStyle? itemBaseStyle,
    required Color bulletDotColor,
  }) {
    if (row is _ChangelogGapRow) {
      return const SizedBox(height: 12);
    }

    final isCurrent = appVersion != '-' && row.version == appVersion;
    final side = isCurrent ? currentSide : normalSide;
    final EdgeInsets padding = EdgeInsets.fromLTRB(
      16,
      row.isFirst ? 16 : row.topSpacing,
      16,
      row.isLast ? 16 : row.bottomSpacing,
    );

    final Widget content = switch (row) {
      _ChangelogHeaderRow() => Row(
        children: <Widget>[
          Text(
            'v${row.version}',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: isCurrent
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurface,
            ),
          ),
          if (isCurrent) ...<Widget>[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '当前版本',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onPrimary,
                ),
              ),
            ),
          ],
          const Spacer(),
          if (row.date.isNotEmpty)
            Text(
              row.date,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.hintColor,
              ),
            ),
        ],
      ),
      _ChangelogDescriptionRow() => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isCurrent
              ? theme.colorScheme.primary.withValues(alpha: 0.05)
              : theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.35,
                ),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isCurrent
                ? theme.colorScheme.primary.withValues(alpha: 0.2)
                : theme.colorScheme.outlineVariant.withValues(alpha: 0.3),
          ),
        ),
        child: Text.rich(
          row.segments != null
              ? buildTextSpanFromSegments(
                  row.segments!,
                  baseStyle: descBaseStyle,
                )
              : buildFormattedTextSpan(
                  context,
                  row.description,
                  baseStyle: descBaseStyle,
                ),
        ),
      ),
      _ChangelogSectionRow() => Align(
        alignment: Alignment.centerLeft,
        child: ChangelogCategoryBadge(title: row.title, backgroundAlpha: 0.1),
      ),
      _ChangelogBulletRow() => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 7, right: 8, left: 2),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: bulletDotColor,
              ),
              child: const SizedBox(width: 5, height: 5),
            ),
          ),
          Expanded(
            child: Text.rich(
              row.segments != null
                  ? buildTextSpanFromSegments(
                      row.segments!,
                      baseStyle: itemBaseStyle,
                    )
                  : buildFormattedTextSpan(
                      context,
                      row.text,
                      baseStyle: itemBaseStyle,
                    ),
            ),
          ),
        ],
      ),
      _ChangelogGapRow() => const SizedBox.shrink(),
    };

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: cardColor,
        shape: _ChangelogSliceShape(
          isFirst: row.isFirst,
          isLast: row.isLast,
          radius: 20,
          side: side,
        ),
      ),
      child: Padding(padding: padding, child: content),
    );
  }
}

sealed class _ChangelogRow {
  const _ChangelogRow({
    required this.version,
    required this.isFirst,
    required this.isLast,
    this.topSpacing = 0,
    this.bottomSpacing = 0,
  });

  final String version;
  final bool isFirst;
  final bool isLast;
  final double topSpacing;
  final double bottomSpacing;
}

final class _ChangelogGapRow extends _ChangelogRow {
  const _ChangelogGapRow() : super(version: '', isFirst: false, isLast: false);
}

final class _ChangelogHeaderRow extends _ChangelogRow {
  const _ChangelogHeaderRow({
    required super.version,
    required this.date,
    required super.isLast,
  }) : super(isFirst: true);

  final String date;
}

final class _ChangelogDescriptionRow extends _ChangelogRow {
  const _ChangelogDescriptionRow({
    required super.version,
    required this.description,
    required this.segments,
    required super.isLast,
  }) : super(isFirst: false, topSpacing: 10);

  final String description;
  final List<FormattedSegment>? segments;
}

final class _ChangelogSectionRow extends _ChangelogRow {
  const _ChangelogSectionRow({
    required super.version,
    required this.title,
    required super.isLast,
  }) : super(isFirst: false, topSpacing: 14, bottomSpacing: 8);

  final String title;
}

final class _ChangelogBulletRow extends _ChangelogRow {
  const _ChangelogBulletRow({
    required super.version,
    required this.text,
    required this.segments,
    required super.isLast,
    super.topSpacing = 0,
    super.bottomSpacing = 6,
  }) : super(isFirst: false);

  final String text;
  final List<FormattedSegment>? segments;
}

List<_ChangelogRow> _flattenReleases(List<ReleaseLog> releases) {
  final rows = <_ChangelogRow>[];
  for (var r = 0; r < releases.length; r++) {
    if (r > 0) rows.add(const _ChangelogGapRow());
    final release = releases[r];
    final cardRows = <_ChangelogRow>[];

    final hasDesc = release.description.isNotEmpty;
    final hasSections = release.sections.any(
      (s) => s.title.isNotEmpty || s.items.isNotEmpty,
    );
    cardRows.add(
      _ChangelogHeaderRow(
        version: release.version,
        date: release.date,
        isLast: !hasDesc && !hasSections,
      ),
    );
    if (hasDesc) {
      cardRows.add(
        _ChangelogDescriptionRow(
          version: release.version,
          description: release.description,
          segments: release.descriptionSegments,
          isLast: !hasSections,
        ),
      );
    }
    for (final section in release.sections) {
      final hasTitle = section.title.isNotEmpty;
      if (hasTitle) {
        cardRows.add(
          _ChangelogSectionRow(
            version: release.version,
            title: section.title,
            isLast: false,
          ),
        );
      }
      for (var i = 0; i < section.items.length; i++) {
        final segs =
            section.itemSegments != null && i < section.itemSegments!.length
            ? section.itemSegments![i]
            : null;
        cardRows.add(
          _ChangelogBulletRow(
            version: release.version,
            text: section.items[i],
            segments: segs,
            isLast: false,
            topSpacing: !hasTitle && i == 0 ? 14 : 0,
            bottomSpacing: 6,
          ),
        );
      }
    }

    // 修正末行 isLast 标记（供底部圆角与底边框绘制）。
    if (cardRows.length > 1) {
      final last = cardRows.removeLast();
      cardRows.add(switch (last) {
        _ChangelogHeaderRow() => _ChangelogHeaderRow(
          version: last.version,
          date: last.date,
          isLast: true,
        ),
        _ChangelogDescriptionRow() => _ChangelogDescriptionRow(
          version: last.version,
          description: last.description,
          segments: last.segments,
          isLast: true,
        ),
        _ChangelogSectionRow() => _ChangelogSectionRow(
          version: last.version,
          title: last.title,
          isLast: true,
        ),
        _ChangelogBulletRow() => _ChangelogBulletRow(
          version: last.version,
          text: last.text,
          segments: last.segments,
          isLast: true,
          topSpacing: last.topSpacing,
          bottomSpacing: 0,
        ),
        _ChangelogGapRow() => last,
      });
    }
    rows.addAll(cardRows);
  }
  return rows;
}

class _ChangelogSliceShape extends OutlinedBorder {
  const _ChangelogSliceShape({
    required this.isFirst,
    required this.isLast,
    required this.radius,
    super.side,
  });

  final bool isFirst;
  final bool isLast;
  final double radius;

  @override
  OutlinedBorder copyWith({BorderSide? side}) => _ChangelogSliceShape(
    isFirst: isFirst,
    isLast: isLast,
    radius: radius,
    side: side ?? this.side,
  );

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final r = Radius.circular(radius);
    if (isFirst && isLast) {
      return Path()..addRRect(RRect.fromRectAndRadius(rect, r));
    }
    if (isFirst) {
      return Path()
        ..addRRect(RRect.fromRectAndCorners(rect, topLeft: r, topRight: r));
    }
    if (isLast) {
      return Path()..addRRect(
        RRect.fromRectAndCorners(rect, bottomLeft: r, bottomRight: r),
      );
    }
    return Path()..addRect(rect);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none || side.width <= 0) return;
    final paint = side.toPaint();
    final half = side.width / 2;
    final left = rect.left + half;
    final top = rect.top + half;
    final right = rect.right - half;
    final bottom = rect.bottom - half;
    final rVal = (radius - half) > 0 ? radius - half : 0.0;
    final r = Radius.circular(rVal);

    if (isFirst && isLast) {
      canvas.drawRRect(
        RRect.fromLTRBAndCorners(
          left,
          top,
          right,
          bottom,
          topLeft: r,
          topRight: r,
          bottomLeft: r,
          bottomRight: r,
        ),
        paint,
      );
      return;
    }
    if (isFirst) {
      final path = Path()
        ..moveTo(left, rect.bottom)
        ..lineTo(left, top + rVal)
        ..arcToPoint(Offset(left + rVal, top), radius: r, clockwise: true)
        ..lineTo(right - rVal, top)
        ..arcToPoint(Offset(right, top + rVal), radius: r, clockwise: true)
        ..lineTo(right, rect.bottom);
      canvas.drawPath(path, paint);
      return;
    }
    if (isLast) {
      final path = Path()
        ..moveTo(left, rect.top)
        ..lineTo(left, bottom - rVal)
        ..arcToPoint(Offset(left + rVal, bottom), radius: r, clockwise: false)
        ..lineTo(right - rVal, bottom)
        ..arcToPoint(Offset(right, bottom - rVal), radius: r, clockwise: false)
        ..lineTo(right, rect.top);
      canvas.drawPath(path, paint);
      return;
    }
    canvas.drawLine(Offset(left, rect.top), Offset(left, rect.bottom), paint);
    canvas.drawLine(Offset(right, rect.top), Offset(right, rect.bottom), paint);
  }

  @override
  ShapeBorder scale(double t) => _ChangelogSliceShape(
    isFirst: isFirst,
    isLast: isLast,
    radius: radius * t,
    side: side.scale(t),
  );
}

class ReleaseLog {
  const ReleaseLog({
    required this.version,
    required this.date,
    required this.description,
    required this.sections,
    this.descriptionSegments,
  });

  final String version;
  final String date;
  final String description;
  final List<LogSection> sections;

  /// 后台预解析好的亮点描述行内分词（为空时回退按需解析，兼容测试直接构造）。
  final List<FormattedSegment>? descriptionSegments;
}

class LogSection {
  const LogSection({
    required this.title,
    required this.items,
    this.itemSegments,
  });

  final String title;
  final List<String> items;

  /// 后台预解析好的各条目行内分词（与 [items] 一一对应，为空时回退按需解析）。
  final List<List<FormattedSegment>>? itemSegments;
}

final RegExp _changelogVersionRegex = RegExp(
  r'^##\s*\[(.*?)\](?:\s*-\s*(\d{4}-\d{2}-\d{2}))?',
);
final RegExp _changelogSectionRegex = RegExp(r'^###\s*(.*)');

List<List<String>> _splitReleaseLineGroups(String markdown) {
  final groups = <List<String>>[];
  List<String>? currentGroup;
  for (final rawLine in LineSplitter.split(markdown)) {
    final trimmed = rawLine.trim();
    if (_changelogVersionRegex.hasMatch(trimmed)) {
      currentGroup = <String>[trimmed];
      groups.add(currentGroup);
    } else if (currentGroup != null && trimmed.isNotEmpty) {
      currentGroup.add(trimmed);
    }
  }
  return groups;
}

ReleaseLog _parseReleaseGroup(List<String> lines) {
  final headerMatch = _changelogVersionRegex.firstMatch(lines.first);
  final version = headerMatch?.group(1)?.trim() ?? '';
  final date = headerMatch?.group(2)?.trim() ?? '';
  final descBuffer = StringBuffer();
  String? currentSectionTitle;
  final currentSectionItems = <String>[];
  final currentSections = <LogSection>[];

  void commitCurrentSection() {
    if (currentSectionItems.isNotEmpty || currentSectionTitle != null) {
      final items = List<String>.unmodifiable(currentSectionItems);
      final itemSegments = List<List<FormattedSegment>>.unmodifiable(
        <List<FormattedSegment>>[
          for (final item in items) parseFormattedSegments(item),
        ],
      );
      currentSections.add(
        LogSection(
          title: currentSectionTitle ?? '',
          items: items,
          itemSegments: itemSegments,
        ),
      );
      currentSectionItems.clear();
    }
    currentSectionTitle = null;
  }

  for (var i = 1; i < lines.length; i++) {
    final line = lines[i];
    final sMatch = _changelogSectionRegex.firstMatch(line);
    if (sMatch != null) {
      commitCurrentSection();
      currentSectionTitle = sMatch.group(1)?.trim() ?? '';
      continue;
    }

    if (line.startsWith('- ') ||
        line.startsWith('* ') ||
        line.startsWith('+ ')) {
      final itemText = line.substring(2).trim();
      if (itemText.isNotEmpty) {
        currentSectionItems.add(itemText);
      }
    } else if (!line.startsWith('#')) {
      if (currentSectionTitle == null) {
        if (descBuffer.isNotEmpty) descBuffer.write('\n');
        descBuffer.write(line);
      } else if (currentSectionItems.isNotEmpty) {
        // 多行条目追加
        final last = currentSectionItems.removeLast();
        currentSectionItems.add('$last $line');
      }
    }
  }

  commitCurrentSection();
  final description = descBuffer.toString().trim();
  return ReleaseLog(
    version: version,
    date: date,
    description: description,
    descriptionSegments: description.isEmpty
        ? const <FormattedSegment>[]
        : parseFormattedSegments(description),
    sections: List<LogSection>.unmodifiable(currentSections),
  );
}

/// 从 UTF-8 字节直接解码并解析 CHANGELOG.md（纯 Dart 顶层函数，可直接在后台 Isolate 执行）。
List<ReleaseLog> parseChangelogBytes(Uint8List bytes) {
  return parseChangelog(utf8.decode(bytes));
}

/// 解析 CHANGELOG.md 为结构化数据（并预拆行内加粗/代码分词）。
List<ReleaseLog> parseChangelog(String markdown) {
  return <ReleaseLog>[
    for (final group in _splitReleaseLineGroups(markdown))
      _parseReleaseGroup(group),
  ];
}
