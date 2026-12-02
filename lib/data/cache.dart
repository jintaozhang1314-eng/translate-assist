import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import '../core/mail.dart';

class WeeklyCache extends GeneratedDatabase {
  WeeklyCache(File file) : super(NativeDatabase.createInBackground(file));

  @override
  int get schemaVersion => 3;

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
      await _createCatalog();
    },
    onUpgrade: (_, from, _) async {
      if (from < 2) await _createMaterialIndex();
      if (from < 3) await _createCatalog();
    },
  );

  Future<void> _createCatalog() async {
    await customStatement(
      'CREATE TABLE week_file(account TEXT, week INTEGER, digest TEXT, payload TEXT NOT NULL, arrived INTEGER, historical INTEGER, PRIMARY KEY(account,week,digest))',
    );
    await customStatement(
      'CREATE INDEX week_arrivals ON week_file(account,arrived DESC)',
    );
    await customStatement(
      "CREATE VIRTUAL TABLE header_fts USING fts5(subject, filenames, tokenize='trigram')",
    );
    await customStatement(
      "CREATE TRIGGER header_deleted AFTER DELETE ON mail_header BEGIN DELETE FROM header_fts WHERE rowid=OLD.rowid; END",
    );
    await customStatement(
      "INSERT INTO header_fts(rowid,subject,filenames) SELECT rowid,json_extract(payload,'\$.subject'),'' FROM mail_header",
    );
    await customStatement(
      "CREATE TRIGGER header_added AFTER INSERT ON mail_header BEGIN INSERT INTO header_fts(rowid,subject,filenames) VALUES(NEW.rowid,json_extract(NEW.payload,'\$.subject'),coalesce(json_extract(NEW.payload,'\$.attachments'),'')); END",
    );
    await customStatement(
      "CREATE TRIGGER header_changed AFTER UPDATE ON mail_header BEGIN UPDATE header_fts SET subject=json_extract(NEW.payload,'\$.subject'),filenames=coalesce(json_extract(NEW.payload,'\$.attachments'),'') WHERE rowid=NEW.rowid; END",
    );
  }

  Future<bool> recordWeek(
    String account,
    int week,
    String digest,
    Map<String, dynamic> data,
    DateTime arrived,
    bool historical,
  ) async =>
      (await customUpdate(
        'INSERT OR IGNORE INTO week_file VALUES(?,?,?,?,?,?)',
        variables: [
          Variable(account),
          Variable(week),
          Variable(digest),
          Variable(jsonEncode(data)),
          Variable(arrived.millisecondsSinceEpoch),
          Variable(historical ? 1 : 0),
        ],
      )) ==
      1;

  Future<Map<int, Map<String, dynamic>>> catalog(String account) async {
    final rows = await customSelect(
      'SELECT week,payload,arrived FROM week_file WHERE account=? ORDER BY arrived DESC,rowid DESC',
      variables: [Variable(account)],
    ).get();
    final result = <int, Map<String, dynamic>>{};
    for (final row in rows) {
      result.putIfAbsent(
        row.read<int>('week'),
        () =>
            (jsonDecode(row.read<String>('payload')) as Map<String, dynamic>)
              ..['arrived'] = row.read<int>('arrived'),
      );
    }
    return result;
  }

  Future<List<MailHeader>> findHeaders(
    String account,
    String query, {
    DateTime? since,
  }) async {
    final match = query.trim();
    final filter = match.length >= 3
        ? 'header_fts MATCH ?'
        : "instr(subject || filenames, ?) > 0";
    const candidate =
        "coalesce(json_extract(h.payload,'\$.candidate'), subject GLOB '*第*周*进度*')";
    final window = since == null
        ? ''
        : " AND coalesce(json_extract(h.payload,'\$.receivedMs'),0)>=? AND coalesce(json_extract(h.payload,'\$.historical'),0)=0";
    final rows = await customSelect(
      'SELECT h.payload FROM header_fts JOIN mail_header h ON h.rowid=header_fts.rowid WHERE h.account=? AND $filter AND $candidate $window ORDER BY h.rowid DESC LIMIT 60',
      variables: [
        Variable(account),
        Variable(
          match.length >= 3 ? '"${match.replaceAll('"', '""')}"' : match,
        ),
        if (since != null) Variable(since.millisecondsSinceEpoch),
      ],
    ).get();
    return [
      for (final r in rows)
        MailHeader.fromJson(jsonDecode(r.read<String>('payload'))),
    ];
  }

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
    Set<String> cues, {
    DateTime? since,
  }) async {
    if (cues.isEmpty) return [];
    final query = cues
        .take(40)
        .map((cue) => '"${cue.replaceAll('"', '""')}"')
        .join(' OR ');
    final window = since == null
        ? ''
        : " AND EXISTS (SELECT 1 FROM mail_header h WHERE h.account=material_index.account AND h.folder=material_index.folder AND h.uid=material_index.uid AND json_extract(h.payload,'\$.receivedMs')>=? AND coalesce(json_extract(h.payload,'\$.historical'),0)=0)";
    final rows = await customSelect(
      'SELECT sentence, source FROM material_index '
      'WHERE material_index MATCH ? AND account = ? $window ORDER BY rank LIMIT 24',
      variables: [
        Variable(query),
        Variable(account),
        if (since != null) Variable(since.millisecondsSinceEpoch),
      ],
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

  Future<void> saveBatch(
    String account,
    MailboxBatch batch,
  ) => transaction(() async {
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
    await this.batch((writes) {
      for (final header in batch.headers) {
        writes.customStatement(
          'INSERT INTO mail_header VALUES(?,?,?,?) ON CONFLICT(account,folder,uid) DO UPDATE SET payload=excluded.payload',
          [account, batch.folder, header.uid, jsonEncode(header.toJson())],
        );
      }
    });
    final key = 'window:${batch.folder}:${batch.validity}';
    if (batch.windowStart != null) {
      await customStatement(
        'INSERT OR IGNORE INTO account_setting VALUES(?,?,?)',
        [account, key, batch.windowStart],
      );
    }
    if (batch.historyMark != null) {
      await saveSetting(
        account,
        'history:${batch.folder}:${batch.validity}',
        batch.historyMark!,
      );
    }
    await customStatement(
      'INSERT OR REPLACE INTO mailbox VALUES (?, ?, ?, ?)',
      [account, batch.folder, batch.validity, batch.cursor],
    );
  });

  Future<List<MailHeader>> recentOwnerHeaders(String account) async {
    final rows = await customSelect(
      """SELECT payload FROM mail_header WHERE account = ?
         ORDER BY coalesce(json_extract(payload,'\$.receivedMs'),
          unixepoch(json_extract(payload,'\$.date')) * 1000, 0) DESC, rowid DESC LIMIT 500""",
      variables: [Variable(account)],
    ).get();
    return [
      for (final r in rows)
        MailHeader.fromJson(
          jsonDecode(r.read<String>('payload')) as Map<String, dynamic>,
        ),
    ];
  }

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

  Future<Map<String, String>> settingsWithPrefix(
    String account,
    String prefix,
  ) async {
    final rows = await customSelect(
      'SELECT name,value FROM account_setting WHERE account=? AND name LIKE ?',
      variables: [Variable(account), Variable('$prefix%')],
    ).get();
    return {
      for (final r in rows) r.read<String>('name'): r.read<String>('value'),
    };
  }

  Future<void> deleteSetting(String account, String name) => customStatement(
    'DELETE FROM account_setting WHERE account=? AND name=?',
    [account, name],
  );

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
              .subtract(const Duration(minutes: 6))
              .microsecondsSinceEpoch,
        ),
      ],
    );
    return changed == 1;
  }

  Future<void> refreshLease(String account, String token) => customStatement(
    "UPDATE account_setting SET value=? WHERE account=? AND name='sync_lock' AND (value=? OR substr(value,instr(value,':')+1)=?)",
    ['${DateTime.now().microsecondsSinceEpoch}:$token', account, token, token],
  );

  Future<void> releaseSync(String account, String token) => customStatement(
    "DELETE FROM account_setting WHERE account=? AND name='sync_lock' AND (value=? OR substr(value,instr(value,':')+1)=?)",
    [account, token, token],
  );

  Future<String?> sendOutcome(String account, String id) async {
    final row = await customSelect(
      'SELECT outcome FROM send_log WHERE account = ? AND id = ?',
      variables: [Variable(account), Variable(id)],
    ).getSingleOrNull();
    return row?.read<String>('outcome');
  }

  Future<bool> claimSend(String account, String id) async =>
      (await customUpdate(
        "INSERT OR IGNORE INTO send_log VALUES (?,?,'pending')",
        variables: [Variable(account), Variable(id)],
      )) ==
      1;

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
