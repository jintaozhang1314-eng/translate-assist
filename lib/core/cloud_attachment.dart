import 'dart:io';

import 'package:dio/dio.dart';

final _identityLink = RegExp(
  r'https?://edisk\.qiye\.163\.com/api/biz/attachment/download\?identity=([0-9a-f]{32})(?![0-9a-f])',
  caseSensitive: false,
);
const _maxBytes = 180 * 1024 * 1024;

class CloudAttachmentException implements Exception {
  const CloudAttachmentException(this.message);
  final String message;
  @override
  String toString() => message;
}

Set<String> findCloudIdentities(String html) => _identityLink
    .allMatches(html)
    .map((m) => m.group(1)!.toLowerCase())
    .toSet();

class CloudWorkbookDownloader {
  CloudWorkbookDownloader()
    : _dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 30),
          followRedirects: false,
          validateStatus: (_) => true,
          responseType: ResponseType.stream,
        ),
      );

  final Dio _dio;
  void cancel() => _dio.close(force: true);

  Future<bool> download(Set<String> identities, int week, File target) async {
    final partial = File('${target.path}.part');
    try {
      final candidates = <(String, Uri)>[];
      for (final identity in identities) {
        if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(identity)) continue;
        final uri = await _redirect(identity);
        if (uri.path.toLowerCase().endsWith('.xlsx')) {
          candidates.add((identity, uri));
        }
      }
      if (candidates.isEmpty) return false;
      final named = candidates
          .where(
            (item) =>
                RegExp('第?\\s*$week\\s*周').hasMatch(item.$2.pathSegments.last),
          )
          .toList();
      if (named.length > 1 || (named.isEmpty && candidates.length != 1)) {
        throw const CloudAttachmentException('多份云附件无法唯一匹配本周，请手动导入');
      }
      final selected = named.singleOrNull ?? candidates.single;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final uri = attempt == 0 ? selected.$2 : await _redirect(selected.$1);
          await _fetch(uri, partial);
          await requireWorkbookMagic(partial);
          await partial.rename(target.path);
          return true;
        } on Exception {
          if (attempt == 1) rethrow;
        }
      }
      return false;
    } on CloudAttachmentException {
      rethrow;
    } on Exception {
      throw const CloudAttachmentException('云附件下载失败，请重新同步或手动导入');
    } finally {
      if (await partial.exists()) await partial.delete();
      _dio.close();
    }
  }

  Future<Uri> _redirect(String identity) async {
    final entry = Uri.https(
      'edisk.qiye.163.com',
      '/api/biz/attachment/download',
      {'identity': identity},
    );
    final response = await _dio.getUri<ResponseBody>(entry);
    final location = response.headers.value('location');
    await _discard(response);
    final uri = location == null ? null : Uri.tryParse(location);
    if (response.statusCode != 302 ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'edisk-cdn.office.163.com' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443) {
      throw const CloudAttachmentException('云附件链接不可用，请重新同步或手动导入');
    }
    return uri;
  }

  Future<void> _fetch(Uri uri, File partial) async {
    final offset = await partial.exists() ? await partial.length() : 0;
    final response = await _dio.getUri<ResponseBody>(
      uri,
      options: Options(headers: {if (offset > 0) 'Range': 'bytes=$offset-'}),
    );
    final status = response.statusCode;
    if (status != 200 && status != 206) {
      await _discard(response);
      throw const CloudAttachmentException('云附件链接已过期或服务器拒绝下载');
    }
    final range = RegExp(
      r'^bytes (\d+)-(\d+)/(\d+)$',
    ).firstMatch(response.headers.value('content-range') ?? '');
    final append = status == 206;
    final expected = append
        ? int.tryParse(range?.group(3) ?? '')
        : int.tryParse(response.headers.value('content-length') ?? '');
    if (append &&
        (offset == 0 ||
            int.tryParse(range?.group(1) ?? '') != offset ||
            int.tryParse(range?.group(2) ?? '') != (expected ?? 0) - 1)) {
      await _discard(response);
      throw const CloudAttachmentException('云附件续传位置无效');
    }
    if (expected != null && expected > _maxBytes) {
      await _discard(response);
      throw const CloudAttachmentException('云附件超出本地处理上限');
    }
    var total = append ? offset : 0;
    final output = await partial.open(
      mode: append ? FileMode.append : FileMode.write,
    );
    try {
      await for (final chunk in response.data!.stream) {
        total += chunk.length;
        if (total > _maxBytes) {
          throw const CloudAttachmentException('云附件超出本地处理上限');
        }
        await output.writeFrom(chunk);
      }
    } finally {
      await output.close();
    }
    if (expected != null && total != expected) {
      throw const CloudAttachmentException('云附件下载不完整');
    }
  }

  Future<void> _discard(Response<ResponseBody> response) async {
    await response.data?.stream.listen((_) {}).cancel();
  }
}

Future<void> requireWorkbookMagic(File file) async {
  final input = await file.open();
  try {
    final bytes = await input.read(4);
    if (bytes.length != 4 ||
        bytes[0] != 0x50 ||
        bytes[1] != 0x4b ||
        bytes[2] != 3 ||
        bytes[3] != 4) {
      throw const FormatException('附件不是有效的 xlsx 文件');
    }
  } finally {
    await input.close();
  }
}
