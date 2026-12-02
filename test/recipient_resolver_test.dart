import 'package:enough_mail/enough_mail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/mail.dart';
import 'package:weekly_task_assist/domain/recipients.dart';

const self = MailAddress('张锦涛', 'self@example.test');
const author = MailAddress('汇总人', 'owner@example.test');
const group = MailAddress('工艺室全体成员', 'group@example.test');
const person = MailAddress('同事', 'peer@example.test');

MailHeader header(
  int uid, {
  List<String> refs = const [],
  required MailAddress from,
  List<MailAddress> cc = const [],
}) => MailHeader(
  'INBOX',
  1,
  uid,
  '第48周早会任务落实进度',
  null,
  '<$uid@example.test>',
  refs,
  [from],
  [self],
  cc,
);

void main() {
  test('首封抄送为空时使用线程参与者、频率与移除记录', () {
    final origin = header(1, from: author);
    final all = [
      origin,
      for (var uid = 2; uid <= 6; uid++)
        header(
          uid,
          refs: ['<1@example.test>'],
          from: person,
          cc: [group, group],
        ),
      header(7, from: person),
    ];
    final thread = collectThread(origin, all);
    final plan = resolveRecipients(
      origin: origin,
      thread: thread,
      self: self.email,
    );
    expect(plan.to.email, author.email);
    expect(thread.length, 6);
    final suggested = plan.cc.singleWhere((r) => r.group);
    expect(suggested.address.email, group.email);
    expect(suggested.messages, 5);
    final filtered = resolveRecipients(
      origin: origin,
      thread: thread,
      self: self.email,
      optedOut: {group.email},
    );
    expect(filtered.cc.map((r) => r.address.email), [person.email]);
  });

  test('三个无发件记录的地址出现需要确认，姓名学习按邮箱匹配', () {
    const unknown = MailAddress(null, 'repeat@example.test');
    final origin = header(1, from: author, cc: [unknown]);
    final thread = [
      origin,
      header(2, from: person, cc: [unknown]),
      header(3, from: author, cc: [unknown]),
    ];
    final plan = resolveRecipients(
      origin: origin,
      thread: thread,
      self: self.email,
    );
    expect(
      plan.cc.singleWhere((r) => r.address == unknown).needsConfirmation,
      isTrue,
    );
    expect(learnAliases(self.email.toUpperCase(), thread), {'张锦涛'});
  });
}
