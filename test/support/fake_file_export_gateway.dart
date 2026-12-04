/// `FileExportGateway` 测试替身：确定性模拟系统「另存为」的成功、取消与异常。
library;

import 'package:qustschedule/src/diagnostics/file_export_gateway.dart';

class FakeFileExportGateway implements FileExportGateway {
  FakeFileExportGateway({
    this.nextLocation,
    this.cancelled = false,
    this.error,
  });

  String? nextLocation;
  bool cancelled;
  Object? error;

  String? lastFileName;
  String? lastMimeType;
  String? lastContent;
  int callCount = 0;

  @override
  Future<FileExportResult> saveTextFile({
    required String fileName,
    required String mimeType,
    required String content,
  }) async {
    callCount++;
    lastFileName = fileName;
    lastMimeType = mimeType;
    lastContent = content;
    if (error != null) throw error!;
    if (cancelled) return const FileExportResult.cancelled();
    return FileExportResult.saved(nextLocation ?? fileName);
  }
}
