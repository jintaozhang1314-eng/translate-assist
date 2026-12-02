import 'package:enough_mail/enough_mail.dart';

import '../core/mail.dart';

class SuggestedRecipient {
  const SuggestedRecipient(
    this.address,
    this.messages,
    this.threadSize, {
    this.group = false,
    this.needsConfirmation = false,
  });

  final MailAddress address;
  final int messages;
  final int threadSize;
  final bool group;
  final bool needsConfirmation;
}

class RecipientPlan {
  const RecipientPlan(this.to, this.cc);
  final MailAddress to;
  final List<SuggestedRecipient> cc;
}

List<MailHeader> collectThread(MailHeader origin, List<MailHeader> headers) {
  final selected = {origin};
  final ids = <String>{
    ...origin.references,
    if (origin.messageId != null) origin.messageId!,
  };
  var changed = true;
  while (changed) {
    changed = false;
    for (final header in headers) {
      if (selected.contains(header)) continue;
      if (ids.contains(header.messageId) ||
          header.references.any(ids.contains)) {
        selected.add(header);
        ids.addAll(header.references);
        if (header.messageId != null) ids.add(header.messageId!);
        changed = true;
      }
    }
  }
  final unique = <String>{};
  return selected
      .where(
        (m) => unique.add(m.messageId ?? '${m.folder}|${m.validity}|${m.uid}'),
      )
      .toList();
}

RecipientPlan resolveRecipients({
  required MailHeader origin,
  required List<MailHeader> thread,
  required String self,
  Set<String> optedOut = const {},
  Map<String, bool> knownGroups = const {},
}) {
  final to = origin.from
      .where((address) => address.email.toLowerCase() != self.toLowerCase())
      .firstOrNull;
  if (to == null) throw const MailFailure('无法确定原邮件发件人，请选择原始周表邮件');
  final senders = <String>{
    for (final message in thread)
      for (final address in message.from) address.email.toLowerCase(),
  };
  final addresses = <String, MailAddress>{};
  final frequency = <String, int>{};
  for (final message in thread) {
    final seen = <String>{};
    for (final address in [...message.from, ...message.to, ...message.cc]) {
      final email = address.email.trim().toLowerCase();
      if (email == self.toLowerCase() ||
          email == to.email.toLowerCase() ||
          optedOut.contains(email)) {
        continue;
      }
      if (addresses[email]?.hasPersonalName != true) addresses[email] = address;
      if (seen.add(email)) {
        frequency.update(email, (count) => count + 1, ifAbsent: () => 1);
      }
    }
  }
  final groups = RegExp(r'组|全体|全员|团队|\b(?:all|group)\b', caseSensitive: false);
  final cc = <SuggestedRecipient>[];
  for (final entry in addresses.entries) {
    final count = frequency[entry.key]!;
    final known = knownGroups[entry.key];
    final namedGroup = groups.hasMatch(entry.value.personalName ?? '');
    final suspected =
        known == null &&
        !namedGroup &&
        count >= 3 &&
        !senders.contains(entry.key);
    final group = known ?? namedGroup;
    if (group && count * 2 < thread.length) continue;
    cc.add(
      SuggestedRecipient(
        entry.value,
        count,
        thread.length,
        group: group,
        needsConfirmation: suspected,
      ),
    );
  }
  return RecipientPlan(to, cc);
}
