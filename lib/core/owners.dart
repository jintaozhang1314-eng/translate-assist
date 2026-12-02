import 'mail.dart';

String _name(String value) => value.trim().toLowerCase();
String _base(String value) =>
    value.replaceFirst(RegExp(r'(?:\s*[（(][^()（）]*[)）])+$'), '').trim();
final _address = RegExp(r'[\w.%+\-]+@[\w.\-]+', caseSensitive: false);

List<String> ownerTokens(String field) => [
  for (final group in field.split(RegExp(r'[、，,;；/／]+')))
    ...group
        .trim()
        .replaceAllMapped(RegExp(r'\s+(?=[<＜(（]?[\w.%+\-]+@)'), (_) => '')
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty),
];

const _noMatch = 5;
int _rank(String token, Iterable<String> aliases) {
  final name = _name(token);
  final base = _base(name);
  if (base.isEmpty) return _noMatch;
  var best = _noMatch;
  for (final raw in aliases) {
    final a = _name(raw);
    if (a.isEmpty) continue;
    if (name == a) return 1;
    if (base == _base(a)) {
      best = 2;
    } else if (best > 3 && name.contains(a)) {
      best = 3;
    } else if (best > 4 && a.contains(name)) {
      best = 4;
    }
  }
  return best;
}

bool matchesOwnerName(String token, Iterable<String> aliases) =>
    _rank(token, aliases) < _noMatch;

// Keep only the address/name evidence for the current 500-message window.
class OwnerDirectory {
  final _messages = <(String, int, int), (Set<String>, Set<String>)>{};
  final _mine = <String, int>{}, _foreign = <String, int>{};
  Map<String, int> counts = {};
  int get scanned => _messages.length;

  bool validityChanged(String folder, int validity) =>
      _messages.keys.any((k) => k.$1 == folder && k.$2 != validity);

  static void _tally(Map<String, int> totals, Set<String> names, int delta) {
    for (final name in names) {
      final count = (totals[name] ?? 0) + delta;
      if (count == 0) {
        totals.remove(name);
      } else {
        totals[name] = count;
      }
    }
  }

  void refresh(String self, Iterable<MailHeader> recent) {
    final keys = <(String, int, int)>{};
    final email = _name(self);
    for (final header in recent.take(500)) {
      final key = (header.folder, header.validity, header.uid);
      keys.add(key);
      if (_messages.containsKey(key)) continue;
      final mine = <String>{}, foreign = <String>{};
      for (final a in [...header.from, ...header.to, ...header.cc]) {
        final name = a.personalName?.trim() ?? '';
        final address = _name(a.email);
        if (name.isEmpty || address.isEmpty) continue;
        if (address == email) {
          mine.add(name);
        } else {
          foreign.add(_name(name));
        }
      }
      _messages[key] = (mine, foreign);
      _tally(_mine, mine, 1);
      _tally(_foreign, foreign, 1);
    }
    for (final key
        in _messages.keys.where((key) => !keys.contains(key)).toList()) {
      final (mine, foreign) = _messages.remove(key)!;
      _tally(_mine, mine, -1);
      _tally(_foreign, foreign, -1);
    }
    counts = Map.fromEntries(
      _mine.entries.toList()..sort((a, b) {
        final count = b.value.compareTo(a.value);
        return count == 0 ? a.key.compareTo(b.key) : count;
      }),
    );
  }

  bool matches(String token, String? self, Set<String> aliases) {
    if (self == null) {
      return !token.contains('@') && matchesOwnerName(token, aliases);
    }
    final accountAddress = _name(self);
    final explicit = _address.firstMatch(token);
    if (explicit != null) return _name(explicit[0]!) == accountAddress;
    if (token.contains('@')) return false;
    // Selected and manually confirmed aliases belong to this account.
    // Withhold the address if another mailbox has an equally strong claim.
    final rank = _rank(token, aliases);
    final resolvedAddress =
        rank != _noMatch && rank < _rank(token, _foreign.keys)
        ? accountAddress
        : null;
    return resolvedAddress == accountAddress;
  }
}
