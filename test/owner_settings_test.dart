import 'dart:convert';
import 'dart:io';
import 'package:enough_mail/enough_mail.dart' show MailAddress;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/mail.dart';
import 'package:weekly_task_assist/core/owners.dart';
import 'package:weekly_task_assist/core/workbook.dart';
import 'package:weekly_task_assist/data/cache.dart';
import 'package:weekly_task_assist/domain/session.dart';
import 'package:weekly_task_assist/main.dart';

const account = MailAccount(
  'jintzhang@example.test',
  'imap.example.test',
  'smtp.example.test',
);
const other = 'jintongzhang@example.test';
MailHeader header(int uid, String name, {bool book = false}) {
  final me = MailAddress(name, account.email);
  return MailHeader(
    'INBOX',
    1,
    uid,
    book ? '第48周进度' : '生产日报',
    DateTime.utc(2026, 11, 20).add(Duration(minutes: uid)),
    '<$uid@test>',
    [],
    [const MailAddress('张锦桐', other), if (uid % 3 == 0) me],
    [if (uid % 3 == 1) me],
    [if (uid % 3 == 2) me],
  );
}

class _LocalMail extends WeeklyMailClient {
  _LocalMail()
    : super(
        const MailAccount(
          'jintzhang@example.test',
          'imap.example.test',
          'smtp.example.test',
        ),
        'test',
      );
  List<MailHeader> additions = [];
  int rounds = 0;
  @override
  Future<T> connected<T>(Future<T> Function(WeeklyMailClient) f) => f(this);
  @override
  Future<void> sync(
    Future<(int, int)?> Function(String) cursor,
    Future<void> Function(MailboxBatch) save, {
    bool includeSent = true,
  }) async {
    rounds++;
    if (additions.isNotEmpty) {
      await save(MailboxBatch('INBOX', 1, additions.last.uid, additions));
    }
  }

  @override
  Future<MailContent> content(
    MailHeader header, {
    bool plain = true,
    bool html = true,
  }) async => const MailContent('', '', [MailAttachment('2', '任务.xlsx', 200)]);
  @override
  Future<void> downloadAttachment(
    MailHeader h,
    MailAttachment a,
    File target,
  ) async {
    await File('examples/week48-demo.xlsx').copy(target.path);
  }
}

class _Session extends WeeklySession {
  @override
  final _LocalMail mail = _LocalMail();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('weekly-owner-');
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  testWidgets('S0-1 离线仅输入姓名，同步忙时仍可点保存', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _Session();
    await tester.runAsync(() => session.initialize(storageDirectory: dir));
    session.busy = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWithValue(session)],
        child: const WeeklyApp(),
      ),
    );
    await tester.tap(find.text('设置').last);
    await tester.pump();
    final save = find.widgetWithText(FilledButton, '保存设置');
    await tester.ensureVisible(save);
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(find.text('填写姓名或别名后可保存'), findsOneWidget);
    final field = find.widgetWithText(TextField, '负责人姓名和别名');
    await tester.ensureVisible(field);
    await tester.enterText(field, '张锦涛');
    await tester.pump();
    await tester.ensureVisible(save);
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.tap(save);
    for (var i = 0; i < 50 && session.manualAliases.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pump();
    expect(session.manualAliases, {'张锦涛'}, reason: session.notice);
    expect(find.text('设置已保存'), findsOneWidget);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(find.text('无未保存的修改'), findsOneWidget);
    session.busy = false;
    await tester.runAsync(session.closeCache);
    await tester.pumpWidget(const SizedBox());
  });
  test('S0-2 离线保存、同一会话重判、重建会话读取姓名和别名', () async {
    final s = _Session();
    await s.initialize(storageDirectory: dir);
    expect(await s.importWorkbook('examples/week48-demo.xlsx'), isTrue);
    expect(s.myRows, isEmpty);
    s.busy = true;
    expect(await s.saveSettings({'张锦涛', 'JT'}, 200, true), isTrue);
    expect(s.myRows, isNotEmpty);
    final mine = s.myRows.length;
    await s.closeCache();
    s.dispose();
    final fresh = _Session();
    await fresh.initialize(storageDirectory: dir);
    addTearDown(fresh.closeCache);
    expect(fresh.manualAliases, {'张锦涛', 'JT'});
    expect(fresh.myRows.length, mine);
  });
  testWidgets('S0-2/3 设置恢复保存基准、候选排序、默认勾选及修改启用', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final s = _Session();
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({
        'weekly.account': jsonEncode(account.toJson()),
        'weekly.authorization': 'fixture',
      });
      final db = WeeklyCache(File('${dir.path}/weekly.sqlite'));
      await db.saveBatch(
        account.cacheKey,
        MailboxBatch('INBOX', 1, 3, [
          header(1, '张锦涛'),
          header(2, '张锦涛'),
          header(3, '锦涛'),
        ]),
      );
      await db.close();
      final previous = _Session();
      await previous.initialize(storageDirectory: dir);
      expect(await previous.saveSettings({'JT', '涛工'}, 200, true), isTrue);
      await previous.closeCache();
      previous.dispose();
      await s.initialize(storageDirectory: dir);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWithValue(s)],
        child: const WeeklyApp(),
      ),
    );
    await tester.tap(find.text('设置').last);
    await tester.pump();
    expect(find.text('已从 3 封邮件学到 2 个称呼'), findsOneWidget);
    final nameField = tester.widget<TextField>(
      find.widgetWithText(TextField, '负责人姓名和别名'),
    );
    expect(nameField.controller!.text, 'JT、涛工');
    final chip = find.widgetWithText(InputChip, '张锦涛 2 次');
    expect(tester.widget<InputChip>(chip).selected, isTrue);
    final save = find.widgetWithText(FilledButton, '保存设置');
    await tester.ensureVisible(save);
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(find.text('无未保存的修改'), findsOneWidget);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pump();
    expect(tester.widget<InputChip>(chip).selected, isFalse);
    await tester.ensureVisible(save);
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.runAsync(s.closeCache);
    await tester.pumpWidget(const SizedBox());
  });
  test('S0-3/4 绑定后读本地头、同步增量与上限、删除后真实走同步解析', () async {
    FlutterSecureStorage.setMockInitialValues({
      'weekly.account': jsonEncode(account.toJson()),
      'weekly.authorization': 'fixture',
    });
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      WeeklySession.scheduleChannel,
      (c) async => true,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        WeeklySession.scheduleChannel,
        null,
      ),
    );
    final db = WeeklyCache(File('${dir.path}/weekly.sqlite'));
    await db.saveBatch(
      account.cacheKey,
      MailboxBatch('INBOX', 1, 312, [
        for (int i = 1; i <= 312; i++)
          header(
            i,
            i <= 288
                ? '张锦涛'
                : i <= 306
                ? '张锦涛(三厂)'
                : '锦涛',
          ),
      ]),
    );
    await db.close();
    final s = _Session();
    await s.initialize(storageDirectory: dir);
    addTearDown(s.closeCache);
    await s.afterBind();
    expect(s.mail.rounds, 1);
    expect(s.ownerDirectory.counts, {'张锦涛': 288, '张锦涛(三厂)': 18, '锦涛': 6});
    expect(s.aliases, {'张锦涛', '张锦涛(三厂)', '锦涛'});
    s.mail.additions = [for (int i = 313; i <= 520; i++) header(i, '锦涛')];
    expect(await s.sync(), isTrue, reason: s.notice);
    expect(s.ownerDirectory.scanned, 500);
    expect(s.ownerDirectory.counts, {'张锦涛': 268, '张锦涛(三厂)': 18, '锦涛': 214});
    expect(await s.saveSettings({}, 200, false, deleted: s.aliases), isTrue);
    s.mail.additions = [header(521, '张锦涛', book: true)];
    expect(await s.sync(), isTrue, reason: s.notice);
    expect(s.aliases, isEmpty);
    expect(s.workbook!.rows, isNotEmpty);
    expect(s.myRows, isEmpty);
    expect(await s.importWorkbook('examples/week48-demo.xlsx'), isTrue);
    expect(s.myRows, isEmpty);
    expect(
      await const FlutterSecureStorage().read(key: 'weekly.authorization'),
      'fixture',
    );
  });
  testWidgets('S0-4 未匹配行可查看且有灰字入口', (tester) async {
    final s = _Session()..initialized = true;
    s.workbook = WeeklyWorkbook(48, [
      const TaskRow(1, 'C', '无人匹配的任务', ['张锦桐'], ''),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWithValue(s)],
        child: const WeeklyApp(),
      ),
    );
    final tip = find.text('未识别为你的任务 · 去设置别名');
    await tester.ensureVisible(tip);
    expect(find.text('无人匹配的任务'), findsOneWidget);
    await tester.tap(tip);
    await tester.pumpAndSettle();
    expect(find.text('负责人姓名和别名'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
  test('S0-5 邮箱优先，同名歧义排除，多负责人和四级命中', () {
    final owners = OwnerDirectory()..refresh(account.email, [header(1, '张锦涛')]);
    bool mine(String token) => owners.matches(token, account.email, {'张锦涛'});
    for (final token in ['张锦涛', '张锦涛(三厂)', '项目组张锦涛', '锦涛', account.email]) {
      expect(mine(token), isTrue, reason: token);
    }
    for (final token in ['张锦桐', '张锦', other, '张锦涛 <$other>']) {
      expect(mine(token), isFalse, reason: token);
    }
    final two = ownerTokens('陈郑跃、张锦涛');
    expect(two.where(mine), ['张锦涛']);
    expect(two.where((n) => !mine(n)), ['陈郑跃']);
    expect(ownerTokens('陈郑跃 张锦涛 <$other>').where(mine), isEmpty);
    owners.refresh(account.email, [
      header(1, '张锦涛'),
      MailHeader(
        'INBOX',
        1,
        2,
        '',
        null,
        null,
        [],
        [const MailAddress('张锦涛', other)],
        [],
        [],
      ),
    ]);
    expect(mine('张锦涛'), isFalse);
    expect(mine(account.email), isTrue);
  });
}
