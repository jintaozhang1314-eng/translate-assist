import 'dart:convert';
import 'dart:io';

import 'package:enough_mail/enough_mail.dart' hide MailAccount;
import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/cloud_attachment.dart';
import 'package:weekly_task_assist/core/mail.dart';
import 'package:weekly_task_assist/core/outgoing_mail.dart';
import 'package:weekly_task_assist/data/cache.dart';

const sender = MailAddress('汇总人', 'owner@example.test');
const origin = MailHeader(
  'INBOX',
  1,
  90,
  '第48周早会任务落实进度',
  null,
  '<original@example.test>',
  ['<previous@example.test>'],
  [sender],
  [],
  [],
);

void main() {
  test('生成带线程头、中文答复和可完整解码的附件', () async {
    final dir = await Directory.systemTemp.createTemp('weekly-mime-');
    addTearDown(() => dir.delete(recursive: true));
    final message = File('${dir.path}/answer.eml');
    final book = File('${dir.path}/test.xlsx');
    final bytes = List.generate(68029, (i) => i % 256);
    await book.writeAsBytes(bytes);
    await writeMime(
      destination: message,
      account: const MailAccount(
        'self@example.test',
        'imap.example.test',
        'smtp.example.test',
      ),
      origin: origin,
      to: sender,
      cc: const [MailAddress(null, 'team@example.test')],
      body: '进展已更新\n请查收',
      trackingId: 'sample',
      attachment: book,
    );
    final raw = await message.readAsString();
    final parsed = MimeMessage.parseFromText(raw);
    expect(parsed.getHeaderValue('In-Reply-To'), '<original@example.test>');
    expect(
      parsed.getHeaderValue('References'),
      '<previous@example.test> <original@example.test>',
    );
    expect(parsed.decodeSubject(), 'Re: 第48周早会任务落实进度');
    expect(
      parsed.decodeTextPlainPart()?.trim().replaceAll('\r', ''),
      '进展已更新\n请查收',
    );
    final attachment = parsed.parts!.last;
    expect(attachment.decodeContentBinary(), orderedEquals(bytes));
    expect(raw, endsWith('\r\n'));
  });

  test('邮箱 UIDVALIDITY 改变后清理旧索引，FTS 只返回当前邮箱素材', () async {
    final dir = await Directory.systemTemp.createTemp('weekly-db-');
    addTearDown(() => dir.delete(recursive: true));
    final cache = WeeklyCache(File('${dir.path}/weekly.sqlite'));
    addTearDown(cache.close);
    await cache.saveBatch('acct', const MailboxBatch('INBOX', 1, 90, [origin]));
    await cache.indexMaterial('acct', origin, [
      ('试板已完成', {'试板', '完成'}),
    ]);
    expect(await cache.isMaterialIndexed('acct', origin), isTrue);
    expect(await cache.searchMaterials('acct', {'试板'}), [
      ('试板已完成', origin.subject),
    ]);
    expect(await cache.searchMaterials('another', {'试板'}), isEmpty);
    expect(await cache.cursor('acct', 'INBOX'), (1, 90));
    expect((await cache.headers('acct')).single.messageId, origin.messageId);
    await cache.saveBatch('acct', const MailboxBatch('INBOX', 2, 1, []));
    expect(await cache.cursor('acct', 'INBOX'), (2, 1));
    expect(await cache.headers('acct'), isEmpty);
    expect(await cache.searchMaterials('acct', {'试板'}), isEmpty);
  });

  test('仅识别可信入口且去重云身份', () {
    const id = '0123456789abcdef0123456789abcdef';
    const good =
        'https://edisk.qiye.163.com/api/biz/attachment/download?identity=$id';
    expect(
      findCloudIdentities('''<a href="$good">表格</a>
       $good https://bad.example/api/biz/attachment/download?identity=$id'''),
      {id},
    );
    expect(findCloudIdentities(utf8.decode(utf8.encode('${good}f'))), isEmpty);
  });
}
