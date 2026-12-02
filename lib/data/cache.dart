import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import '../core/mail.dart';

class WeeklyCache extends GeneratedDatabase {
  WeeklyCache(File file) : super(NativeDatabase.createInBackground(file));

  @override
  int get schemaVersion => 2;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement('''CREATE TABLE mailbox (
      account TEXT NOT NULL, folder TEXT NOT NULL, validity INTEGER NOT NULL,
      cursor INTEGER NOT NULL, PRIMARY KEY (account, folder))''');
      await customStatement('''CREATE TABLE mail_header (
      account TEXT NOT NULL, folder TEXT NOT NULL, uid INTEGER NOT NULL,
      payload TEXT NOT NULL, PRIMARY KEY (account, folder, uid))''');
      await customStatement('''CREATE TABLE account_setting (
      account TEXT NOT NULL, name TEXT NOT NULL, value TEXT NOT NULL,
      PRIMARY KEY (account, name))''');
      await customStatement('''CREATE TABLE send_log (
      account TEXT NOT NULL, id TEXT NOT NULL, outcome TEXT NOT NULL,
      PRIMARY KEY (account, id))''');
      await _createMaterialIndex();
    },
    onUpgrade: (_, from, _) async {
      if (from < 2) await _createMaterialIndex();
    },
  );

  Future<void> _createMaterialIndex() => customStatement("""
    CREATE VIRTUAL TABLE material_index USING fts5(
      account UNINDEXED, folder UNINDEXED, uid UNINDEXED, source UNINDEXED,
      sentence UNINDEXED, tokens, tokenize='unicode61'
    )
  """);

  Future<void> indexMaterial(
    String account,
    MailHeader header,
    List<(String, Set<String>)> sentences, {
    Map<String, List<(String, Set<String>)>> attachments = const {},
    bool complete = true,
  }) => transaction(() async {
    await customStatement(
      'DELETE FROM material_index WHERE account = ? AND folder = ? AND uid = ?',
      [account, header.folder, header.uid],
    );
    for (final group in {
      header.subject: sentences,
      for (final file in attachments.entries)
        '${header.subject} · ${file.key}': file.value,
    }.entries) {
      for (final (sentence, terms) in group.value) {
        await customStatement(
          'INSERT INTO material_index VALUES (?, ?, ?, ?, ?, ?)',
          [
            account,
            header.folder,
            header.uid,
            group.key,
            sentence,
            terms.join(' '),
          ],
        );
      }
    }
    if (complete) await saveSetting(account, _indexedKey(header), 'yes');
  });

  Future<bool> isMaterialIndexed(String account, MailHeader header) async =>
      await setting(account, _indexedKey(header)) == 'yes';

  String _indexedKey(MailHeader header) =>
      'material-v2:${header.folder}:${header.validity}:${header.uid}';

  Future<List<(String, String)>> searchMaterials(
    String account,
    Set<String> cues,
  ) async {
    if (cues.isEmpty) return [];
    final query = cues
        .take(40)
        .map((cue) => '"${cue.replaceAll('"', '""')}"')
        .join(' OR ');
    final rows = await customSelect(
      'SELECT sentence, source FROM material_index '
      'WHERE material_index MATCH ? AND account = ? ORDER BY rank LIMIT 24',
      variables: [Variable(query), Variable(account)],
    ).get();
    return [
      for (final row in rows)
        (row.read<String>('sentence'), row.read<String>('source')),
    ];
  }

  Future<(int, int)?> cursor(String account, String folder) async {
    final row = await customSelect(
      'SELECT validity, cursor FROM mailbox WHERE account = ? AND folder = ?',
      variables: [Variable(account), Variable(folder)],
    ).getSingleOrNull();
    return row == null
        ? null
        : (row.read<int>('validity'), row.read<int>('cursor'));
  }

  Future<void> saveBatch(String account, MailboxBatch batch) =>
      transaction(() async {
        final previous = await cursor(account, batch.folder);
        if (previous?.$1 != batch.validity) {
          await customStatement(
            'DELETE FROM material_index WHERE account = ? AND folder = ?',
            [account, batch.folder],
          );
          await customStatement(
            'DELETE FROM mail_header WHERE account = ? AND folder = ?',
            [account, batch.folder],
          );
        }
        for (final header in batch.headers) {
          await customStatement(
            'INSERT OR REPLACE INTO mail_header VALUES (?, ?, ?, ?)',
            [account, batch.folder, header.uid, jsonEncode(header.toJson())],
          );
        }
        await customStatement(
          'INSERT OR REPLACE INTO mailbox VALUES (?, ?, ?, ?)',
          [account, batch.folder, batch.validity, batch.cursor],
        );
      });

  Future<List<MailHeader>> headers(String account) async {
    final rows = await customSelect(
      'SELECT payload FROM mail_header WHERE account = ?',
      variables: [Variable(account)],
    ).get();
    return rows
        .map(
          (row) => MailHeader.fromJson(
            jsonDecode(row.read<String>('payload')) as Map<String, dynamic>,
          ),
        )
        .toList();
  }

  Future<String?> setting(String account, String name) async {
    final row = await customSelect(
      'SELECT value FROM account_setting WHERE account = ? AND name = ?',
      variables: [Variable(account), Variable(name)],
    ).getSingleOrNull();
    return row?.read<String>('value');
  }

  Future<void> saveSetting(String account, String name, String value) =>
      customStatement(
        'INSERT OR REPLACE INTO account_setting VALUES (?, ?, ?)',
        [account, name, value],
      );

  Future<bool> claimSync(String account, String token) async {
    final changed = await customUpdate(
      "INSERT INTO account_setting VALUES (?, 'sync_lock', ?) ON CONFLICT(account,name) DO UPDATE SET value=excluded.value WHERE CAST(account_setting.value AS INTEGER) < ?",
      variables: [
        Variable(account),
        Variable(token),
        Variable(
          DateTime.now()
              .subtract(const Duration(minutes: 30))
              .microsecondsSinceEpoch,
        ),
      ],
    );
    return changed == 1;
  }

  Future<void> releaseSync(String account, String token) => customStatement(
    "DELETE FROM account_setting WHERE account=? AND name='sync_lock' AND value=?",
    [account, token],
  );

  Future<String?> sendOutcome(String account, String id) async {
    final row = await customSelect(
      'SELECT outcome FROM send_log WHERE account = ? AND id = ?',
      variables: [Variable(account), Variable(id)],
    ).getSingleOrNull();
    return row?.read<String>('outcome');
  }

  Future<void> saveSendOutcome(String account, String id, String status) =>
      customStatement('INSERT OR REPLACE INTO send_log VALUES (?, ?, ?)', [
        account,
        id,
        status,
      ]);

  Future<void> releaseSend(String account, String id) => customStatement(
    'DELETE FROM send_log WHERE account = ? AND id = ?',
    [account, id],
  );
}
