import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/workbook.dart';
import 'package:weekly_task_assist/domain/reply.dart';
import 'package:weekly_task_assist/domain/session.dart';
import 'package:weekly_task_assist/main.dart';

class _DemoSession extends WeeklySession {
  _DemoSession() {
    initialized = true;
    aliases = {'张锦涛'};
    chosenWeek = 48;
    workbook = const WeeklyWorkbook(48, [
      TaskRow(25, 'G', '排查脉冲线', ['陈郑跃', '张锦涛'], '设备侧已填写'),
    ]);
  }

  @override
  Future<bool> prepareReview() async {
    review = ReviewDraft(
      null,
      renderAnswer(heading, blocks, splitMode),
      [],
      null,
      'test-id',
      null,
      false,
      null,
    );
    notifyListeners();
    return true;
  }
}

void main() {
  testWidgets('从任务进入编辑并生成预览，手动导入模式无发送入口', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _DemoSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sessionProvider.overrideWithValue(session)],
        child: const WeeklyApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第 48 周'), findsOneWidget);
    expect(find.text('排查脉冲线'), findsOneWidget);
    await tester.tap(find.text('写本周答复'));
    await tester.pumpAndSettle();
    expect(find.text('发送邮件'), findsNothing);
    expect(find.text('生成回填预览'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '填写进度'), '试板已完成');
    await tester.pump();
    await tester.tap(find.text('生成回填预览'));
    await tester.pumpAndSettle();
    expect(find.text('核对答复'), findsOneWidget);
    expect(find.text('试板已完成'), findsOneWidget);
    expect(find.text('发送邮件'), findsNothing);
  });
}
