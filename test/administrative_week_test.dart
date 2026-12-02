import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/mail.dart';
import 'package:weekly_task_assist/core/workbook.dart';
import 'package:weekly_task_assist/data/cache.dart';
import 'package:weekly_task_assist/domain/session.dart';
import 'package:weekly_task_assist/main.dart';

File _book(Directory dir, String title, String progress) {
  String cell(String address, String text) =>
      '<c r="$address" t="inlineStr"><is><t>$text</t></is></c>';
  final sheet =
      '<worksheet><sheetData><row r="1">${cell('A1', '任务内容')}${cell('B1', '负责人')}${cell('C1', progress)}</row>'
      '${[for (int n = 2; n <= 7; n++) '<row r="$n">${cell('A$n', '试板任务$n')}${cell('B$n', '本人')}<c r="C$n" s="9"/></row>'].join()}</sheetData></worksheet>';
  final zip = Archive()
    ..add(
      ArchiveFile.string(
        'xl/workbook.xml',
        '<workbook xmlns:r="urn:rels"><bookViews><workbookView activeTab="1"/></bookViews><sheets><sheet name="说明" r:id="r1"/><sheet name="$title" r:id="r7"/></sheets></workbook>',
      ),
    )
    ..add(
      ArchiveFile.string(
        'xl/_rels/workbook.xml.rels',
        '<Relationships><Relationship Id="r1" Target="worksheets/sheet1.xml"/><Relationship Id="r7" Target="worksheets/sheet7.xml"/></Relationships>',
      ),
    )
    ..add(ArchiveFile.string(sheetEntry, '<worksheet/>'))
    ..add(ArchiveFile.string('xl/worksheets/sheet7.xml', sheet));
  return File('${dir.path}/$title.xlsx')
    ..writeAsBytesSync(ZipEncoder().encode(zip));
}

class _LocalMail extends WeeklyMailClient {
  _LocalMail(this.book)
    : super(const MailAccount('self@local.test', 'local', 'local'), 'dummy');
  final File book;
  @override
  Future<T> connected<T>(Future<T> Function(WeeklyMailClient) action) =>
      action(this);
  @override
  Future<MailContent> content(
    MailHeader h, {
    bool plain = true,
    bool html = true,
  }) async => const MailContent('', '', [MailAttachment('2', '收集.xlsx', 200)]);
  @override
  Future<void> downloadAttachment(
    MailHeader h,
    MailAttachment a,
    File out,
  ) async {
    await book.copy(out.path);
  }
}

class _HistorySession extends WeeklySession {
  _HistorySession(File book) : mail = _LocalMail(book);
  @override
  final _LocalMail mail;
}

class _RouteSession extends WeeklySession {
  _RouteSession() {
    initialized = true;
    chosenWeek = 48;
    catalog = {
      49: {'arrived': DateTime.now().millisecondsSinceEpoch},
    };
  }
  @override
  Future<bool> selectWeek(int n) async {
    chosenWeek = n;
    workbook = WeeklyWorkbook(n, [
      const TaskRow(2, 'C', '第49周真空试验', ['本人'], ''),
    ]);
    notifyListeners();
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('行政周范围、更新日期及目标 sheet7 写回', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(administrativeWeeks('第48周（更新至24号）'), [48]);
    final file = _book(dir, '第46-47周', '本周进度');
    final latest = WeeklyWorkbook.read(file.path, {'本人'});
    expect(latest.coveredWeeks, [46, 47]);
    expect(latest.week, 47);
    final old = WeeklyWorkbook.read(file.path, {'本人'}, week: 46);
    expect(old.week, 46);
    expect(old.sheetPath, 'xl/worksheets/sheet7.xml');
    final out = '${dir.path}/completed.xlsx';
    writePatchedWorkbook(
      file.path,
      out,
      planChanges(old.rows, '本人', '通过', {}),
      old.sheetPath,
    );
    expect(
      WeeklyWorkbook.read(out, {'本人'}, week: 46).rows.first.progress,
      '通过',
    );
    final output = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    expect(utf8.decode(output.find(sheetEntry)!.content), '<worksheet/>');
    expect(utf8.decode(output.find(old.sheetPath)!.content), contains('s="9"'));
  });
  test('周一 10:00 边界及手工卡记事持久化', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({});
    final session = WeeklySession();
    await session.initialize(storageDirectory: dir);
    session.catalog = {
      48: {
        'arrived': DateTime(2026, 11, 27).millisecondsSinceEpoch,
        'weekStart': DateTime(2026, 11, 27).millisecondsSinceEpoch,
      },
    };
    expect(session.missingThisWeek(DateTime(2026, 11, 30, 9, 59)), isFalse);
    expect(session.missingThisWeek(DateTime(2026, 11, 30, 10)), isTrue);
    expect(await session.makeWeek(49), isTrue);
    await session.saveWeekNote(49, '待复查');
    await session.closeCache();
    final other = WeeklySession();
    await other.initialize(storageDirectory: dir);
    addTearDown(other.closeCache);
    expect(other.weeks, contains(49));
    expect(other.manualNotes[49], '待复查');
    expect(other.latestWeek, isNull);
  });
  test('首次入库 4/6、同指纹跨来源去重、历史第47周静默', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({});
    final cache = WeeklyCache(File('${dir.path}/weekly.sqlite'));
    await cache.saveSetting('manual', 'replied:sheet:49:manual', '[2,3]');
    await cache.close();
    final latest = _book(dir, '第49周（更新至24号）', '本周进度');
    final old = _book(dir, '第47周', '本周进度');
    final session = _HistorySession(old);
    await session.initialize(storageDirectory: dir);
    addTearDown(session.closeCache);
    await session.saveSettings({'本人'}, 200, false);
    final events = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(WeeklySession.alerts, (call) async {
          events.add(call.arguments as Map);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(WeeklySession.alerts, null),
    );
    expect(
      await session.importWorkbook(latest.path),
      isTrue,
      reason: session.notice,
    );
    expect(events.single['total'], 6);
    expect(events.single['pending'], 4);
    final copy = await latest.copy('${dir.path}/副本.xlsx');
    expect(await session.importWorkbook(copy.path), isTrue);
    final h = MailHeader(
      'INBOX',
      9,
      17,
      '第2周落实进度',
      DateTime(2025, 12, 1),
      '<old@test>',
      [],
      [],
      [],
      [],
      ['收集.xlsx'],
      true,
    );
    expect(await session.openCandidate(h), isTrue, reason: session.notice);
    expect(session.chosenWeek, 47);
    expect(session.weeks, containsAll([47, 49]));
    expect(session.weeks, isNot(contains(2)));
    expect(events.length, 1);
  });
  testWidgets('通知路由从第48周直达第49周列表', (tester) async {
    final session = _RouteSession();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWithValue(session)],
        child: const WeeklyApp(),
      ),
    );
    await tester.pumpAndSettle();
    openNotifiedWeek({'week': 49, 'account': 'manual'});
    await tester.pumpAndSettle();
    expect(find.text('第49周任务列表'), findsOneWidget);
    expect(find.text('第49周真空试验'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });
}
