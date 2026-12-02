import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:enough_mail/enough_mail.dart';

const mailTimeout = Duration(seconds: 30);
final weekSubject = RegExp(
  r'第\s*(\d{1,2})\s*周[^\r\n]*?进度',
  caseSensitive: false,
);

class MailFailure implements Exception {
  const MailFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class MailAccount {
  const MailAccount(
    this.email,
    this.imapHost,
    this.smtpHost, {
    this.imapPort = 993,
    this.smtpPort = 465,
  });

  final String email;
  final String imapHost;
  final String smtpHost;
  final int imapPort;
  final int smtpPort;

  String get cacheKey =>
      '${email.toLowerCase()}|${imapHost.toLowerCase()}:$imapPort';

  Map<String, Object> toJson() => {
    'email': email,
    'imapHost': imapHost,
    'smtpHost': smtpHost,
    'imapPort': imapPort,
    'smtpPort': smtpPort,
  };

  factory MailAccount.fromJson(Map<String, dynamic> data) => MailAccount(
    data['email'] as String,
    data['imapHost'] as String,
    data['smtpHost'] as String,
    imapPort: data['imapPort'] as int,
    smtpPort: data['smtpPort'] as int,
  );
}

class MailHeader {
  const MailHeader(
    this.folder,
    this.validity,
    this.uid,
    this.subject,
    this.date,
    this.messageId,
    this.references,
    this.from,
    this.to,
    this.cc, [
    this.attachments = const [],
    this.historical = false,
    this.received,
  ]);

  final String folder;
  final int validity;
  final int uid;
  final String subject;
  final DateTime? date;
  final String? messageId;
  final List<String> references;
  final List<MailAddress> from;
  final List<MailAddress> to;
  final List<MailAddress> cc;
  final List<String> attachments;
  final bool historical;
  final DateTime? received;
  bool get isWorkbookCandidate =>
      week != null || attachments.any((n) => n.toLowerCase().endsWith('.xlsx'));

  int? get week =>
      int.tryParse(weekSubject.firstMatch(subject)?.group(1) ?? '');

  factory MailHeader.fromMime(
    Mailbox box,
    MimeMessage message, [
    List<String> filenames = const [],
    bool historical = false,
  ]) => MailHeader(
    box.path,
    box.uidValidity!,
    message.uid!,
    message.decodeSubject() ?? '',
    message.decodeDate(),
    message.getHeaderValue('Message-ID'),
    [
      for (final name in ['References', 'In-Reply-To'])
        ...RegExp(
          r'<[^<>\r\n]+>',
        ).allMatches(message.getHeaderValue(name) ?? '').map((m) => m[0]!),
    ],
    message.from ?? [],
    message.to ?? [],
    message.cc ?? [],
    filenames,
    historical,
    _internalDate(message.internalDate),
  );

  Map<String, Object?> toJson() => {
    'folder': folder,
    'validity': validity,
    'uid': uid,
    'subject': subject,
    'date': date?.toIso8601String(),
    'messageId': messageId,
    'references': references,
    'from': _encodeAddresses(from),
    'to': _encodeAddresses(to),
    'cc': _encodeAddresses(cc),
    'attachments': attachments,
    'historical': historical,
    'receivedMs': (received ?? date)?.millisecondsSinceEpoch,
    'candidate': isWorkbookCandidate,
  };

  factory MailHeader.fromJson(Map<String, dynamic> json) => MailHeader(
    json['folder'] as String,
    json['validity'] as int,
    json['uid'] as int,
    json['subject'] as String,
    DateTime.tryParse(json['date'] as String? ?? ''),
    json['messageId'] as String?,
    (json['references'] as List).cast<String>(),
    _decodeAddresses(json['from']),
    _decodeAddresses(json['to']),
    _decodeAddresses(json['cc']),
    (json['attachments'] as List? ?? []).cast<String>(),
    json['historical'] == true,
    json['receivedMs'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(json['receivedMs'] as int),
  );

  static List<List<String?>> _encodeAddresses(List<MailAddress> addresses) => [
    for (final address in addresses) [address.personalName, address.email],
  ];

  static List<MailAddress> _decodeAddresses(Object? value) => [
    for (final item in value as List)
      MailAddress(item[0] as String?, item[1] as String),
  ];
}

class MailboxBatch {
  const MailboxBatch(
    this.folder,
    this.validity,
    this.cursor,
    this.headers, {
    this.historyMark,
    this.windowStart,
  });
  final String? historyMark;
  final String? windowStart;
  final String folder;
  final int validity;
  final int cursor;
  final List<MailHeader> headers;
}

class MailAttachment {
  const MailAttachment(
    this.part,
    this.name,
    this.size, [
    this.encoding = 'base64',
  ]);
  final String part;
  final String name;
  final int size;
  final String encoding;
}

String? attachmentName(Map<String, String>? parameters, String key) {
  if (parameters == null) return null;
  String? unquote(String? value) =>
      value != null &&
          value.length >= 2 &&
          value.startsWith('"') &&
          value.endsWith('"')
      ? value.substring(1, value.length - 1)
      : value;
  var extended = unquote(parameters['$key*']);
  if (extended == null && parameters.containsKey('$key*0*')) {
    final segments = <String>[];
    for (
      var i = 0;
      parameters.containsKey('$key*$i*') || parameters.containsKey('$key*$i');
      i++
    ) {
      segments.add(unquote(parameters['$key*$i*'] ?? parameters['$key*$i'])!);
    }
    extended = segments.join();
  }
  if (extended != null) {
    final value = extended.replaceFirst(RegExp(r"^[^']*'[^']*'"), '');
    try {
      return Uri.decodeComponent(value);
    } on ArgumentError {
      /* use the ordinary parameter */
    } on FormatException {
      /* use the ordinary parameter */
    }
  }
  return MailCodec.decodeHeader(unquote(parameters[key]));
}

class MailContent {
  const MailContent(this.text, this.html, this.attachments);
  final String text;
  final String html;
  final List<MailAttachment> attachments;
  List<MailAttachment> get workbooks =>
      attachments.where((a) => a.name.toLowerCase().endsWith('.xlsx')).toList();
}

DateTime? _internalDate(String? raw) {
  if (raw == null) return null;
  final m = RegExp(
    r'(\d{1,2})-([A-Za-z]{3})-(\d{4}) (\d\d:\d\d:\d\d) ([+-]\d{4})',
  ).firstMatch(raw);
  if (m == null) return null;
  final month =
      const [
        'jan',
        'feb',
        'mar',
        'apr',
        'may',
        'jun',
        'jul',
        'aug',
        'sep',
        'oct',
        'nov',
        'dec',
      ].indexOf(m[2]!.toLowerCase()) +
      1;
  if (month == 0) return null;
  return DateTime.tryParse(
    '${m[3]}-${month.toString().padLeft(2, '0')}-${m[1]!.padLeft(2, '0')}T${m[4]}${m[5]}',
  )?.toLocal();
}

String imapDate(DateTime date) =>
    '${date.day}-${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][date.month - 1]}-${date.year}';
const headerFields =
    '(UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS (DATE SUBJECT FROM TO CC MESSAGE-ID REFERENCES IN-REPLY-TO)])';

class SyncControl {
  bool stopped = false;
  ImapClient? socket;
  final _cancelled = Completer<void>();
  void Function()? cancelTransfer;
  Future<T> guard<T>(Future<T> work) => Future.any([
    work,
    _cancelled.future.then<T>((_) => throw const MailFailure('同步已中断')),
  ]);
  void stop() {
    if (stopped) return;
    stopped = true;
    _cancelled.complete();
    cancelTransfer?.call();
    final live = socket;
    if (live != null) unawaited(_close(live.disconnect));
  }

  void check() {
    if (stopped) throw const MailFailure('同步已中断');
  }
}

class WeeklyMailClient {
  WeeklyMailClient(this.account, this.password);
  ImapClient? _connected;
  Mailbox? _folder;
  SyncControl? control;
  void Function(int done, int total, String folder)? progress;

  Future<T> connected<T>(Future<T> Function(WeeklyMailClient) action) =>
      _imap((client) async {
        final scoped = WeeklyMailClient(account, password)
          .._connected = client
          ..control = control
          ..progress = progress;
        return action(scoped);
      });
  final MailAccount account;
  final String password;

  Future<T> _imap<T>(Future<T> Function(ImapClient) operation) async {
    final active = _connected;
    control?.check();
    if (active != null) return operation(active);
    final client = ImapClient(
      defaultResponseTimeout: mailTimeout,
      defaultWriteTimeout: mailTimeout,
    );
    control?.socket = client;
    try {
      await client.connectToServer(account.imapHost, account.imapPort);
      control?.check();
      try {
        await client.login(account.email, password);
      } on ImapException catch (error) {
        final reason = '${error.message} ${error.details}'.toLowerCase();
        if (RegExp(
          r'authentication|credentials|invalid password|login fail|auth fail|password|授权码',
        ).hasMatch(reason)) {
          throw const MailFailure('IMAP 授权码错误，或邮箱未开启 IMAP');
        }
        throw const MailFailure('IMAP 登录被拒绝，请检查账号、授权码和服务设置');
      }
      return await operation(client);
    } on MailFailure {
      rethrow;
    } on ImapException {
      throw const MailFailure('邮箱未能完成检索，请重试');
    } on IOException {
      throw const MailFailure('网络连接中断，请稍后重试');
    } on TimeoutException {
      throw const MailFailure('邮箱响应超时，请稍后重试');
    } finally {
      await _close(client.disconnect);
    }
  }

  Future<SmtpClient> openSmtp() async {
    final client = SmtpClient(account.email.split('@').last);
    try {
      await client.connectToServer(account.smtpHost, account.smtpPort);
      final greeting = await client.ehlo().timeout(mailTimeout);
      if (!greeting.isOkStatus) throw const MailFailure('SMTP 服务器拒绝 EHLO');
      final auth = await client
          .authenticate(account.email, password, AuthMechanism.login)
          .timeout(mailTimeout);
      if (!auth.isOkStatus) throw const MailFailure('SMTP 授权码错误，或邮箱未开启 SMTP');
      return client;
    } on Exception catch (error) {
      await _close(client.disconnect);
      if (error is MailFailure) rethrow;
      throw const MailFailure('SMTP 连接或认证失败，请检查网络和服务器设置');
    }
  }

  Future<void> verify() async {
    await Future.wait([
      _imap((client) async {
        final box = await client.selectMailbox(
          Mailbox(
            encodedName: 'INBOX',
            encodedPath: 'INBOX',
            pathSeparator: '/',
            flags: [],
          ),
        );
        await client.statusMailbox(box, [StatusFlags.messages]);
      }),
      () async {
        final smtp = await openSmtp();
        await _close(smtp.disconnect);
      }(),
    ]);
  }

  Future<void> sync(
    Future<(int, int)?> Function(String folder) cursor,
    Future<void> Function(MailboxBatch batch) save, {
    bool includeSent = true,
  }) => _imap((client) async {
    final inbox = await client.selectInbox();
    final sent = includeSent ? await _sentBox(client) : null;
    final plans = <(Mailbox, List<int>, int, int)>[];
    final since = DateTime.now().subtract(const Duration(days: 21));
    var total = 0;
    for (final folder in [inbox, ?sent]) {
      control?.check();
      final box = folder == inbox ? inbox : await client.selectMailbox(folder);
      final validity = box.uidValidity;
      if (validity == null) throw const MailFailure('邮箱未提供 UIDVALIDITY');
      final previous = await cursor(box.path);
      final initial = previous?.$1 != validity;
      final last = initial ? 0 : previous!.$2;
      final ids =
          box.messagesExists == 0 || (!initial && box.uidNext == last + 1)
          ? <int>[]
          : await _uids(
              client,
              initial ? 'SINCE ${imapDate(since)}' : 'UID ${last + 1}:*',
              last,
            );
      plans.add((
        box,
        ids,
        ids.isEmpty && initial ? max(0, (box.uidNext ?? 1) - 1) : last,
        validity,
      ));
      total += ids.length;
    }
    var done = 0;
    for (final (folder, ids, last, expectedValidity) in plans) {
      control?.check();
      progress?.call(done, total, folder.path);
      final box = await client.selectMailbox(folder);
      if (box.uidValidity != expectedValidity) {
        throw const MailFailure('邮箱已重新编号，请继续同步');
      }
      _folder = box;
      if (ids.isEmpty) {
        await save(
          MailboxBatch(
            box.path,
            box.uidValidity!,
            last,
            [],
            windowStart: since.toIso8601String(),
          ),
        );
      }
      for (var i = 0; i < ids.length; i += 100) {
        control?.check();
        final slice = ids.sublist(i, min(i + 100, ids.length));
        final headers = await _headers(client, box, slice);
        await save(
          MailboxBatch(
            box.path,
            box.uidValidity!,
            slice.last,
            headers,
            windowStart: since.toIso8601String(),
          ),
        );
        done += slice.length;
        progress?.call(done, total, box.path);
      }
    }
  });

  Future<List<int>> _uids(ImapClient client, String criteria, int lower) async {
    final result = await client.uidSearchMessages(searchCriteria: criteria);
    return (result.matchingSequence?.toList() ?? [])
        .where((uid) => uid > lower)
        .toList()
      ..sort();
  }

  Future<List<MailHeader>> _headers(
    ImapClient client,
    Mailbox box,
    List<int> ids, {
    bool history = false,
  }) async {
    final sequence = MessageSequence.fromIds(ids, isUid: true);
    final data = await client.uidFetchMessages(sequence, headerFields);
    control?.check();
    final structures = await client.uidFetchMessages(
      sequence,
      '(UID BODYSTRUCTURE)',
    );
    final names = {
      for (final m in structures.messages)
        m.uid: [for (final a in _attachments(m.body)) a.name],
    };
    return [
      for (final m in data.messages)
        if (ids.contains(m.uid))
          MailHeader.fromMime(box, m, names[m.uid] ?? [], history),
    ];
  }

  Future<void> backfill(
    Future<(int, int)?> Function(String) cursor,
    Future<String?> Function(String, int) marker,
    Future<void> Function(MailboxBatch) save,
    Future<bool> Function() eligible,
  ) => _imap((client) async {
    final inbox = await client.selectInbox();
    final sent = await _sentBox(client);
    var budget = 500;
    for (final folder in [inbox, ?sent]) {
      if (budget == 0 || !await eligible()) break;
      final box = await client.selectMailbox(folder);
      final high = await cursor(box.path);
      if (high == null || box.uidValidity != high.$1) continue;
      final mark = (await marker(box.path, high.$1))?.split('|');
      final before =
          DateTime.tryParse(mark?.first ?? '') ??
          DateTime.now().subtract(const Duration(days: 21));
      final start = before.subtract(const Duration(days: 21));
      final ceiling = mark != null && mark.length > 1
          ? int.tryParse(mark.last)
          : null;
      final ids = (await _uids(
        client,
        'SINCE ${imapDate(start)} BEFORE ${imapDate(before)}${ceiling == null ? '' : ' UID 1:$ceiling'}',
        0,
      )).reversed.toList();
      final chosen = ids.take(budget).toList();
      if (chosen.isEmpty) {
        await save(
          MailboxBatch(
            box.path,
            high.$1,
            high.$2,
            [],
            historyMark: start.toIso8601String(),
          ),
        );
      }
      for (var i = 0; i < chosen.length; i += 100) {
        control?.check();
        if (!await eligible()) return;
        final slice = chosen.sublist(i, min(i + 100, chosen.length));
        final headers = await _headers(client, box, slice, history: true);
        final next = slice.last == ids.last
            ? start.toIso8601String()
            : '${before.toIso8601String()}|${slice.last - 1}';
        await save(
          MailboxBatch(box.path, high.$1, high.$2, headers, historyMark: next),
        );
      }
      budget -= chosen.length;
    }
  });

  Future<Mailbox?> _sentBox(ImapClient client) async {
    final boxes = await client.listMailboxes();
    return boxes.where((box) => box.isSent).firstOrNull ??
        boxes
            .where(
              (box) => const {
                'sent',
                'sent items',
                'sent messages',
                '已发送',
              }.contains(box.name.toLowerCase()),
            )
            .firstOrNull;
  }

  Future<MimeMessage> _structure(ImapClient client, MailHeader header) async {
    final box = _connected != null && _folder?.path == header.folder
        ? _folder!
        : await client.selectMailboxByPath(header.folder);
    _folder = box;
    if (box.uidValidity != header.validity) {
      throw const MailFailure('邮箱已重新编号，请先同步');
    }
    final response = await client.uidFetchMessage(
      header.uid,
      '(UID BODYSTRUCTURE)',
    );
    final message = response.messages
        .where((m) => m.uid == header.uid)
        .firstOrNull;
    if (message == null) throw const MailFailure('邮件已移动或删除，请重新同步');
    return message;
  }

  List<MailAttachment> _attachments(BodyPart? body) {
    final attachments = <MailAttachment>[];
    final parts = <BodyPart>[?body];
    for (var i = 0; i < parts.length; i++) {
      parts.addAll(parts[i].parts ?? []);
    }
    for (final part in parts) {
      final name =
          attachmentName(part.contentDisposition?.parameters, 'filename') ??
          attachmentName(part.contentType?.parameters, 'name');
      if (name == null || name.isEmpty) continue;
      final id = part.fetchId ?? '1';
      final size = part.size ?? 0;
      final encoding = part.encoding?.toLowerCase() ?? '7bit';
      if (size > 0 &&
          {
            '7bit',
            '8bit',
            'binary',
            'base64',
            'quoted-printable',
          }.contains(encoding)) {
        attachments.add(MailAttachment(id, name, size, encoding));
      }
    }

    return attachments;
  }

  Future<MailContent> content(
    MailHeader header, {
    bool plain = true,
    bool html = true,
  }) => _imap((client) async {
    final message = await _structure(client, header);
    final body = message.body;
    final attachments = _attachments(body);
    Future<String> readText(MediaSubtype type) async {
      final part = body?.findFirst(type);
      if (part == null ||
          part.contentDisposition?.disposition ==
              ContentDisposition.attachment ||
          (part.size ?? 0) > 512 * 1024) {
        return '';
      }
      final id = part.fetchId ?? 'TEXT';
      if (!_validPart(id)) return '';
      final loaded = await client.uidFetchMessage(
        header.uid,
        '(UID BODY.PEEK[$id]<0.524288>)',
      );
      final result = loaded.messages
          .where((m) => m.uid == header.uid)
          .firstOrNull;
      final data = (id == 'TEXT'
          ? result?.mimeData
          : result?.getPart(id)?.mimeData);
      data?.parse(part.contentType);
      return data?.decodeText(part.contentType, part.encoding) ?? '';
    }

    return MailContent(
      plain ? await readText(MediaSubtype.textPlain) : '',
      html ? await readText(MediaSubtype.textHtml) : '',
      attachments,
    );
  });

  Future<void> downloadAttachment(
    MailHeader header,
    MailAttachment attachment,
    File destination,
  ) => _imap((client) async {
    if (!_validPart(attachment.part) ||
        attachment.part == 'TEXT' ||
        attachment.size > 220 * 1024 * 1024) {
      throw const MailFailure('附件超出处理范围');
    }
    if (_connected == null ||
        _folder?.path != header.folder ||
        _folder?.uidValidity != header.validity) {
      await _structure(client, header);
    }
    final output = destination.openWrite();
    final quoted = attachment.encoding == 'quoted-printable';
    if (quoted && attachment.size > 8 * 1024 * 1024) {
      await output.close();
      throw const MailFailure('此编码的附件超过 8 MB');
    }
    final chunkSize = quoted ? attachment.size : 2 * 1024 * 1024;
    var carry = '';
    try {
      for (var offset = 0; offset < attachment.size; offset += chunkSize) {
        control?.check();
        final size = min(chunkSize, attachment.size - offset);
        final response = await client.uidFetchMessage(
          header.uid,
          '(UID BODY.PEEK[${attachment.part}]<$offset.$size>)',
        );
        final message = response.messages
            .where((m) => m.uid == header.uid)
            .firstOrNull;
        final data = message
            ?.getPart(attachment.part)
            ?.mimeData
            ?.decodeBinary(null);
        if (data == null || data.length != size) {
          throw const MailFailure('附件数据不完整，请重新同步');
        }
        if (attachment.encoding != 'base64') {
          output.add(
            quoted
                ? message!
                      .getPart(attachment.part)!
                      .mimeData!
                      .decodeBinary('quoted-printable')
                : data,
          );
          await output.flush();
          continue;
        }
        final cleaned =
            carry + ascii.decode(data).replaceAll(RegExp(r'\s'), '');
        final end = cleaned.length - cleaned.length % 4;
        output.add(base64.decode(cleaned.substring(0, end)));
        await output.flush();
        carry = cleaned.substring(end);
      }
      if (carry.isNotEmpty) throw const MailFailure('附件编码不完整');
    } finally {
      await output.close();
    }
  });

  Future<String?> sentMailboxName() =>
      _imap((client) async => (await _sentBox(client))?.encodedPath);

  static bool _validPart(String id) =>
      RegExp(r'^(?:TEXT|[1-9]\d*(?:\.[1-9]\d*)*)$').hasMatch(id);
}

Future<void> _close(Future<void> Function() close) async {
  try {
    await close().timeout(const Duration(seconds: 3));
  } on Exception {
    // Cleanup cannot override the result of the completed command.
  }
}

Set<String> learnAliases(String self, Iterable<MailHeader> headers) => {
  for (final header in headers)
    for (final address in [...header.from, ...header.to, ...header.cc])
      if (address.email.toLowerCase() == self.toLowerCase() &&
          address.personalName != null &&
          address.personalName!.trim().isNotEmpty)
        address.personalName!.trim(),
};
