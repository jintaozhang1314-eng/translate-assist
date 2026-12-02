import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:enough_mail/enough_mail.dart' hide MailAccount;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/mail.dart';
import 'package:weekly_task_assist/core/material_file.dart';
import 'package:weekly_task_assist/core/outgoing_mail.dart';
import 'package:weekly_task_assist/core/workbook.dart';
import 'package:weekly_task_assist/data/cache.dart';
import 'package:weekly_task_assist/domain/reply.dart';
import 'package:weekly_task_assist/domain/session.dart';

import 'workbook_fixture.dart';

const _account = MailAccount(
  'self@example.test',
  'imap.example.test',
  'smtp.example.test',
);
final _weekly = _header(3, '第48周早会任务落实进度');
final _daily = _header(4, '设备日报');
MailHeader _header(int id, String subject) => MailHeader(
  'INBOX',
  1,
  id,
  subject,
  DateTime.utc(2026, 11, 26),
  '<$id@example.test>',
  const [],
  const [MailAddress('汇总人', 'owner@example.test')],
  const [MailAddress('张锦涛', 'self@example.test')],
  const [],
);

class _FixtureMail extends WeeklyMailClient {
  _FixtureMail() : super(_account, 'test');
  int connections = 0;
  int downloads = 0;
  @override
  Future<T> connected<T>(Future<T> Function(WeeklyMailClient) action) {
    connections++;
    return action(this);
  }

  @override
  Future<void> sync(
    Future<(int, int)?> Function(String) cursor,
    Future<void> Function(MailboxBatch) save, {
    bool includeSent = true,
  }) async {
    await save(MailboxBatch('INBOX', 1, 4, [_weekly, _daily]));
  }

  @override
  Future<MailContent> content(
    MailHeader h, {
    bool plain = true,
    bool html = true,
  }) async => h.uid == 3
      ? const MailContent('请见附件', '', [
          MailAttachment('2', '第48周进度.xlsx', 12000000),
        ])
      : const MailContent('请查收日报', '', [MailAttachment('2', '现场日报.txt', 100)]);
  @override
  Future<void> downloadAttachment(
    MailHeader h,
    MailAttachment a,
    File destination,
  ) async {
    downloads++;
    if (h.uid == 3) {
      await File('examples/week48-demo.xlsx').copy(destination.path);
    } else {
      await destination.writeAsString('脉冲线试板复检完成，分层已消除。');
    }
  }
}

class _FixtureSession extends WeeklySession {
  @override
  final _FixtureMail mail = _FixtureMail();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('下载周表、查附件、填表、恢复草稿和附图，并验证回信各 MIME 部分', () async {
    final dir = await Directory.systemTemp.createTemp('weekly-update-');
    addTearDown(() => dir.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({
      'weekly.account': jsonEncode(_account.toJson()),
      'weekly.authorization': 'fixture',
    });
    final session = _FixtureSession();
    await session.initialize(storageDirectory: dir);
    addTearDown(session.closeCache);
    expect(await session.sync(), isTrue, reason: session.notice);
    final original = File(session.files!.read);
    final originalBytes = await original.readAsBytes();
    final row = session.workbook!.rows.first;
    expect(await session.loadMaterials(row), isTrue, reason: session.notice);
    expect(session.materials.map((m) => m.source), contains('设备日报 · 现场日报.txt'));
    expect(session.materials.first.text, contains('复检完成'));
    final downloads = session.mail.downloads;
    final connections = session.mail.connections;
    expect(await session.loadMaterials(row), isTrue);
    expect(session.mail.connections, connections);
    expect(await session.sync(), isTrue);
    expect(session.mail.downloads, downloads);
    session.updateDraft(newBlocks: [const AnswerBlock('复检合格，已归档')]);
    final photo = File('${dir.path}/camera.png');
    await photo.writeAsBytes([137, 80, 78, 71]);
    expect(
      await session.addExtras([(photo.path, '复检照片.png')]),
      isTrue,
      reason: session.notice,
    );
    expect(await session.selectWeek(48), isTrue);
    expect(session.extraFiles.single.uri.pathSegments.last, '复检照片.png');
    expect(await session.prepareReview(), isTrue, reason: session.notice);
    final review = session.review!;
    final filled = WeeklyWorkbook.read(review.output!.path, session.aliases);
    expect(filled.rows.first.progress, contains(row.progress));
    expect(filled.rows.first.progress, contains('复检合格'));
    expect(await original.readAsBytes(), originalBytes);
    final message = File('${dir.path}/mail.eml');
    await writeMime(
      destination: message,
      account: _account,
      origin: review.origin!,
      to: review.recipients!.to,
      cc: [],
      body: workbookCoverNote,
      trackingId: review.id,
      attachment: review.output!,
      extras: session.extraFiles,
    );
    final mime = MimeMessage.parseFromText(await message.readAsString());
    expect(mime.parts!.length, 3);
    expect(mime.decodeTextPlainPart(), contains(workbookCoverNote));
    expect(mime.decodeTextPlainPart(), isNot(contains('复检合格')));
    expect(
      mime.parts![1].decodeContentBinary(),
      await review.output!.readAsBytes(),
    );
    expect(mime.parts![2].decodeContentBinary(), await photo.readAsBytes());
    expect(await session.removeExtra(session.extraFiles.single), isTrue);
    for (final r in session.workbook!.rows) {
      session.overrideMode(r.number, WriteMode.skip);
    }
    expect(await session.prepareReview(), isFalse);
    expect(session.review, isNull);
    final registered = <int>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(WeeklySession.scheduleChannel, (
          MethodCall call,
        ) async {
          registered.add(call.arguments as int);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(WeeklySession.scheduleChannel, null),
    );
    expect(
      await session.saveSettings(session.aliases, 200, true, interval: 60),
      isTrue,
    );
    expect(
      await session.saveSettings(session.aliases, 200, true, interval: 0),
      isTrue,
    );
    expect(registered, [60, 0]);
  });
  test('只有云表时生成填好的独立副本，缺少可写基准时阻止生成', () async {
    final dir = await Directory.systemTemp.createTemp('weekly-cloud-');
    addTearDown(() => dir.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({});
    final file = await File(
      'examples/week48-demo.xlsx',
    ).copy('${dir.path}/cloud.xlsx');
    final cache = WeeklyCache(File('${dir.path}/weekly.sqlite'));
    await cache.saveSetting('manual', 'week', '48');
    await cache.saveSetting('manual', 'aliases', jsonEncode(['张锦涛']));
    await cache.saveSetting(
      'manual',
      'sheet:48:manual',
      jsonEncode(WeekFiles(file.path, null, true).json),
    );
    final token = DateTime.now().microsecondsSinceEpoch.toString();
    expect(await cache.claimSync('manual', token), isTrue);
    expect(await cache.claimSync('manual', 'other'), isFalse);
    await cache.releaseSync('manual', 'other');
    expect(await cache.claimSync('manual', 'other'), isFalse);
    await cache.releaseSync('manual', token);
    await cache.close();
    final session = WeeklySession();
    await session.initialize(storageDirectory: dir);
    addTearDown(session.closeCache);
    session.updateDraft(newBlocks: [const AnswerBlock('已完成复核')]);
    expect(await session.prepareReview(), isTrue, reason: session.notice);
    expect(session.review!.output!.path, isNot(file.path));
    expect(
      WeeklyWorkbook.read(session.review!.output!.path, {
        '张锦涛',
      }).rows.first.progress,
      contains('已完成复核'),
    );
    session.files = WeekFiles(file.path, null, false);
    expect(await session.prepareReview(), isFalse);
  });
  test('识别拆行表头、合并单元格和非常规正文列', () {
    final xml = sampleSheet.replaceFirst(
      '</sheetData>',
      '</sheetData><mergeCells><mergeCell ref="B39:B40"/></mergeCells>',
    );
    for (final header in ['会\n议要求', '具体安排说明']) {
      final book = WeeklyWorkbook.parse(
        xml,
        sampleStrings.replaceFirst('任务内容', header),
        {'张锦涛'},
      );
      expect(book.rows.map((r) => r.title), [
        '排查脉冲线',
        '试板确认',
        '试板确认',
        '此行未填写任务内容',
      ]);
    }
  });
  test('Office 素材提取含表格共享字符串及分段文字', () async {
    expect(
      extractMaterialText('examples/week48-demo.xlsx', '日报.xlsx'),
      contains('脉冲'),
    );
    final dir = await Directory.systemTemp.createTemp('weekly-doc-');
    addTearDown(() => dir.delete(recursive: true));
    for (final item in [
      ('word/document.xml', 'docx'),
      ('ppt/slides/slide1.xml', 'pptx'),
    ]) {
      final zip = Archive()
        ..add(
          ArchiveFile.string(
            item.$1,
            '<root><p><t>脉冲</t><t>试板</t></p><p><t>今日完成</t></p></root>',
          ),
        );
      final file = File('${dir.path}/source.${item.$2}');
      await file.writeAsBytes(ZipEncoder().encode(zip));
      expect(extractMaterialText(file.path, file.path), '脉冲试板\n今日完成\n');
    }
    expect(
      attachmentName({
        'filename*0*': "utf-8''%E5%91%A8",
        'filename*1*': '%E8%A1%A8.xlsx',
      }, 'filename'),
      '周表.xlsx',
    );
    expect(
      attachmentName({'name': '=?UTF-8?B?5ZGo6KGoLnhsc3g=?='}, 'name'),
      '周表.xlsx',
    );
  });
}
