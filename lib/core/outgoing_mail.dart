import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:enough_mail/enough_mail.dart' hide MailAccount;

import 'mail.dart';

class DeliveryFailure extends MailFailure {
  const DeliveryFailure(super.message, {this.uncertain = false});
  final bool uncertain;
}

class OutgoingMail {
  const OutgoingMail(this.account, this.password);
  final MailAccount account;
  final String password;

  Future<void> send(
    File message,
    List<MailAddress> recipients, {
    void Function(double)? onProgress,
  }) async {
    _TlsLines? wire;
    var finalMarkerStarted = false;
    try {
      wire = await _TlsLines.connect(account.smtpHost, account.smtpPort);
      await wire.smtpResponse({220});
      final features = await wire.smtp(
        'EHLO ${account.email.split('@').last}',
        {250},
      );
      final advertisedSize = features
          .where((s) => s.toUpperCase().startsWith('SIZE '))
          .firstOrNull;
      final limit = int.tryParse(advertisedSize?.substring(5).trim() ?? '');
      if (limit != null && limit > 0 && await message.length() > limit) {
        throw const DeliveryFailure('邮件超出服务器大小限制，请缩减补充附件后重试');
      }
      await wire.smtp('AUTH LOGIN', {334});
      await wire.smtp(base64.encode(utf8.encode(account.email)), {334});
      await wire.smtp(base64.encode(utf8.encode(password)), {235});
      await wire.smtp('MAIL FROM:<${_mailbox(account.email)}>', {250});
      for (final recipient in recipients) {
        await wire.smtp('RCPT TO:<${_mailbox(recipient.email)}>', {250, 251});
      }
      await wire.smtp('DATA', {354});
      final total = await message.length();
      var sent = 0;
      final clock = Stopwatch()..start();
      onProgress?.call(0);
      await wire.socket
          .addStream(
            message.openRead().map((bytes) {
              sent += bytes.length;
              if (clock.elapsedMilliseconds >= 120 || sent == total) {
                onProgress?.call(sent / total);
                clock.reset();
              }
              return bytes;
            }),
          )
          .timeout(const Duration(minutes: 10));
      finalMarkerStarted = true;
      await wire.write('.');
      await wire.smtpResponse({250});
    } on DeliveryFailure {
      rethrow;
    } on Exception {
      throw DeliveryFailure(
        finalMarkerStarted ? '发送结果未知。请先在邮箱核对是否已发出' : '发送连接中断，可以重试',
        uncertain: finalMarkerStarted,
      );
    } finally {
      await wire?.close();
    }
  }

  Future<bool> appendSent(File message, WeeklyMailClient mail) async {
    _TlsLines? wire;
    try {
      final mailbox = await mail.sentMailboxName();
      if (mailbox == null) return false;
      wire = await _TlsLines.connect(account.imapHost, account.imapPort);
      if (!(await wire.read()).toUpperCase().startsWith('* OK')) return false;
      await wire.write(
        'A1 LOGIN ${_quoted(account.email)} ${_quoted(password)}',
      );
      if (!await wire.imapOk('A1')) return false;
      await wire.write(
        'A2 APPEND ${_quoted(mailbox)} (\\Seen) {${await message.length()}}',
      );
      while (true) {
        final reply = await wire.read();
        if (reply.startsWith('+')) break;
        if (reply.startsWith('A2 ') ||
            reply.toUpperCase().startsWith('* BYE')) {
          return false;
        }
      }
      await wire.socket
          .addStream(message.openRead())
          .timeout(const Duration(minutes: 10));
      await wire.write('');
      return await wire.imapOk('A2');
    } on Exception {
      return false;
    } finally {
      await wire?.close();
    }
  }
}

Future<void> writeMime({
  required File destination,
  required MailAccount account,
  required MailHeader origin,
  required MailAddress to,
  required List<MailAddress> cc,
  required String body,
  required String trackingId,
  required File? attachment,
  List<File> extras = const [],
}) async {
  final messageId = '<weekly-$trackingId@${account.email.split('@').last}>';
  final builder = MessageBuilder()
    ..from = [MailAddress(null, _mailbox(account.email))]
    ..to = [MailAddress(null, _mailbox(to.email))]
    ..cc = [
      for (final address in cc) MailAddress(null, _mailbox(address.email)),
    ]
    ..subject =
        'Re: ${origin.subject.replaceFirst(RegExp(r'^(?:re\s*[:：]\s*)+', caseSensitive: false), '').replaceAll(RegExp(r'[\r\n]'), ' ')}'
    ..text = body
    ..transferEncoding = TransferEncoding.base64
    ..messageId = messageId;
  final originalId = origin.messageId?.trim();
  if (originalId != null && RegExp(r'^<[^<>\s]+>$').hasMatch(originalId)) {
    builder
      ..setHeader('In-Reply-To', originalId)
      ..setHeader(
        'References',
        {
          ...origin.references
              .where((r) => RegExp(r'^<[^<>\s]+>$').hasMatch(r))
              .take(10),
          originalId,
        }.join(' '),
      );
  }
  final rendered = builder.buildMimeMessage().renderMessage();
  final sections = RegExp(r'\r?\n\r?\n').firstMatch(rendered);
  if (sections == null) throw const FormatException('答复邮件格式无效');
  final headers = rendered
      .substring(0, sections.start)
      .split(RegExp(r'\r?\n(?![ \t])'));
  final encodedText = rendered
      .substring(sections.end)
      .trimRight()
      .replaceAll(RegExp(r'\r?\n'), '\r\n');
  final output = destination.openWrite();
  try {
    if (attachment == null && extras.isEmpty) {
      output.write('${headers.join('\r\n')}\r\n\r\n$encodedText\r\n');
      return;
    }
    final contentHeaders = headers.where(
      (h) => h.toLowerCase().startsWith('content-'),
    );
    final topHeaders = headers.where(
      (h) => !h.toLowerCase().startsWith('content-'),
    );
    final boundary = 'weekly_$trackingId';
    output.write(
      '${topHeaders.join('\r\n')}\r\n'
      'Content-Type: multipart/mixed; boundary="$boundary"\r\n\r\n'
      '--$boundary\r\n${contentHeaders.join('\r\n')}\r\n\r\n$encodedText\r\n',
    );
    for (final file in [?attachment, ...extras]) {
      final name = file.uri.pathSegments.last;
      final encoded = Uri.encodeComponent(
        name,
      ).replaceAll("'", '%27').replaceAll('*', '%2A');
      final type = switch (name.split('.').last.toLowerCase()) {
        'xlsx' =>
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        'gif' => 'image/gif',
        'bmp' => 'image/bmp',
        'heic' => 'image/heic',
        'heif' => 'image/heif',
        'avif' => 'image/avif',
        'webp' => 'image/webp',
        'pdf' => 'application/pdf',
        _ => 'application/octet-stream',
      };
      output.write(
        '--$boundary\r\nContent-Type: $type\r\n'
        "Content-Disposition: attachment;\r\n filename*=UTF-8''$encoded\r\n"
        'Content-Transfer-Encoding: base64\r\n\r\n',
      );
      final input = await file.open();
      try {
        while (true) {
          final data = await input.read(57 * 1024);
          if (data.isEmpty) break;
          for (var i = 0; i < data.length; i += 57) {
            output.write(
              '${base64.encode(data.sublist(i, min(i + 57, data.length)))}\r\n',
            );
          }
          await output.flush();
        }
      } finally {
        await input.close();
      }
    }
    output.write('--$boundary--\r\n');
  } finally {
    await output.close();
  }
}

String _mailbox(String email) {
  if (!RegExp(
    r'^[a-zA-Z0-9.!#$%&\x27*+/=?^_`{|}~-]+@[a-zA-Z0-9.-]+$',
  ).hasMatch(email)) {
    throw const DeliveryFailure('收件人地址格式无效');
  }
  return email;
}

String _quoted(String value) {
  if (value.contains(RegExp(r'[\r\n\x00]'))) {
    throw const FormatException('邮箱参数无效');
  }
  return '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
}

class _TlsLines {
  _TlsLines(this.socket)
    : lines = StreamIterator(
        socket
            .cast<List<int>>()
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter()),
      );

  final SecureSocket socket;
  final StreamIterator<String> lines;

  static Future<_TlsLines> connect(String host, int port) async => _TlsLines(
    await SecureSocket.connect(
      host,
      port,
      timeout: const Duration(seconds: 20),
    ),
  );

  Future<String> read() async {
    if (!await lines.moveNext().timeout(mailTimeout)) {
      throw const SocketException('Connection closed');
    }
    return lines.current;
  }

  Future<void> write(String command) async {
    socket.add(utf8.encode('$command\r\n'));
    await socket.flush().timeout(mailTimeout);
  }

  Future<List<String>> smtp(String command, Set<int> expected) async {
    await write(command);
    return smtpResponse(expected);
  }

  Future<List<String>> smtpResponse(Set<int> expected) async {
    final response = <String>[];
    for (var i = 0; i < 100; i++) {
      final line = await read();
      if (line.length < 4) throw const FormatException('Invalid SMTP response');
      final code = int.tryParse(line.substring(0, 3));
      if (code == null) {
        throw const FormatException('Invalid SMTP response code');
      }
      response.add(line.substring(4));
      if (line[3] == '-') continue;
      if (expected.contains(code)) return response;
      throw DeliveryFailure(switch (code) {
        530 || 534 || 535 => 'SMTP 授权失效，请重新绑定',
        552 => '邮件超出服务器大小限制，请缩减补充附件后重试',
        _ => 'SMTP 服务器拒绝请求（$code）',
      });
    }
    throw const FormatException('SMTP response too long');
  }

  Future<bool> imapOk(String tag) async {
    for (var i = 0; i < 100; i++) {
      final line = (await read()).toUpperCase();
      if (line.startsWith('$tag ')) return line.startsWith('$tag OK');
      if (line.startsWith('* BYE')) return false;
    }
    return false;
  }

  Future<void> close() async {
    socket.destroy();
    await lines.cancel();
  }
}
