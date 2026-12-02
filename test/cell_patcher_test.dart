import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/workbook.dart';

import 'workbook_fixture.dart';

void main() {
  test('匹配共同负责人和动态周表列', () {
    final workbook = WeeklyWorkbook.parse(sampleSheet, sampleStrings, {'张锦涛'});
    expect(workbook.week, 48);
    expect(workbook.rows.map((r) => r.number), [25, 39, 40, 42]);
    expect(workbook.rows.map((r) => r.column).toSet(), {'G'});
    expect(workbook.rows.first.progress, '设备侧：完成调整');
    expect(workbook.rows.map((r) => r.defaultMode), [
      WriteMode.append,
      WriteMode.overwrite,
      WriteMode.overwrite,
      WriteMode.skip,
    ]);
  });

  test('保留他人内容和样式，写入缺失单元格并增加长答复行高', () {
    final workbook = WeeklyWorkbook.parse(sampleSheet, sampleStrings, {'张锦涛'});
    const reply = '< & " >\n二\n三\n四\n五';
    final changes = planChanges(workbook.rows, '张锦涛', reply, {});
    final output = patchWorksheet(sampleSheet, changes);
    expect(output, contains('r="G25" s="30" t="inlineStr"'));
    expect(output, contains('r="G39" s="45" t="inlineStr"'));
    expect(output, contains('r="G40" t="inlineStr"'));
    expect(output, contains('r="H40" s="45"/>'));
    expect(output, contains('customHeight="1"'));
    expect(output, contains('&lt; &amp; &quot; &gt;&#10;'));
    expect(output, contains('<c r="G43" s="20"/>'));
    final reread = WeeklyWorkbook.parse(output, sampleStrings, {'张锦涛'});
    expect(reread.rows.first.progress, '设备侧：完成调整\n【张锦涛】\n$reply');
    expect(reread.rows.last.progress, '已有本人答复');
  });

  test('要求指定周次与进度栏一致', () {
    expect(
      () => WeeklyWorkbook.parse(sampleSheet, sampleStrings, {'张锦涛'}, week: 47),
      throwsFormatException,
    );
  });
}
