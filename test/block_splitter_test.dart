import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/domain/reply.dart';

void main() {
  test('默认保留一段，结构分条识别显式编号', () {
    const simple = '周一已完成试板，周二检查铜厚';
    expect(splitAnswer(simple, SplitMode.structural), [simple]);
    expect(splitAnswer('1. 修正参数\n2. 验证结果', SplitMode.structural), [
      '修正参数',
      '验证结果',
    ]);
    expect(splitAnswer('已检查；待验证；待汇总', SplitMode.structural), [
      '已检查',
      '待验证',
      '待汇总',
    ]);
  });

  test('单段回填保留内容，素材编辑及还原状态可追踪', () {
    const material = AnswerBlock('原文', origin: '原文', source: '日报');
    final edited = material.edit('原文已核对');
    expect(material.state, BlockState.draft);
    expect(edited.state, BlockState.edited);
    expect(edited.edit('原文').state, BlockState.draft);
    expect(characterCount([material, const AnswerBlock('进展')]), 5);
    expect(renderAnswer('', [material, edited], SplitMode.single), '原文\n原文已核对');
  });
}
