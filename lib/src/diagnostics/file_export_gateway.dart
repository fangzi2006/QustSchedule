/// Android SAF（`ACTION_CREATE_DOCUMENT`）系统保存文件通道抽象。
///
/// 隔离 `qustschedule/file_export` `MethodChannel`，使 Android 诊断导出在无存储权限下
/// 让用户自选保存位置，同时允许单测通过 `test/support/fake_file_export_gateway.dart` 覆盖保存/取消/失败路径。
library;

import 'package:flutter/services.dart';

class FileExportResult {
  const FileExportResult.saved(this.location) : cancelled = false;

  const FileExportResult.cancelled() : cancelled = true, location = null;

  final bool cancelled;

  /// 保存完成后的可读位置（Windows 为完整路径，Android 为展示文件名或文档 URI）。
  final String? location;
}

abstract class FileExportGateway {
  const FileExportGateway();

  /// 打开系统「另存为」界面并将 UTF-8 文本写入用户选定位置。
  ///
  /// 用户主动取消时返回 [FileExportResult.cancelled]；写入失败时抛出异常。
  Future<FileExportResult> saveTextFile({
    required String fileName,
    required String mimeType,
    required String content,
  });
}

class MethodChannelFileExportGateway implements FileExportGateway {
  const MethodChannelFileExportGateway([this.channel = defaultChannel]);

  static const MethodChannel defaultChannel = MethodChannel(
    'qustschedule/file_export',
  );

  final MethodChannel channel;

  @override
  Future<FileExportResult> saveTextFile({
    required String fileName,
    required String mimeType,
    required String content,
  }) async {
    final location = await channel.invokeMethod<String>(
      'saveTextFile',
      <String, Object>{
        'fileName': fileName,
        'mimeType': mimeType,
        'content': content,
      },
    );
    if (location == null) {
      return const FileExportResult.cancelled();
    }
    return FileExportResult.saved(location);
  }
}
