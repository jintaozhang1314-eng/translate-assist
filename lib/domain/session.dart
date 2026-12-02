import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../core/cloud_attachment.dart';
import '../core/mail.dart';
import '../core/owners.dart';
import '../core/material_file.dart';
import '../core/outgoing_mail.dart';
import '../core/workbook.dart';
import '../data/cache.dart';
import 'recipients.dart';
import 'reply.dart';

class WeekFiles {
  const WeekFiles(this.read, this.write, this.cloud);

  final String read;
  final String? write;
  final bool cloud;

  Map<String, Object?> get json => {
    'read': read,
    'write': write,
    'cloud': cloud,
  };

  factory WeekFiles.fromJson(Map<String, dynamic> json) => WeekFiles(
    json['read'] as String,
    json['write'] as String?,
    json['cloud'] as bool,
  );
}

class MaterialExcerpt {
  const MaterialExcerpt(this.text, this.source);
  final String text;
  final String source;
}

class ReviewDraft {
  const ReviewDraft(
    this.origin,
    this.answer,
    this.changes,
    this.output,
    this.id,
    this.recipients,
    this.requiresConfirmation,
    this.bodyNote,
  );
  final MailHeader? origin;
  final String answer;
  final List<RowChange> changes;
  final File? output;
  final String id;
  final RecipientPlan? recipients;
  final bool requiresConfirmation;
  final String? bodyNote;
}

class WeeklySession extends ChangeNotifier {
  static const _accountStorage = 'weekly.account';
  static const _passwordStorage = 'weekly.authorization';
  static const _storage = FlutterSecureStorage();

  WeeklyCache? _cache;
  Directory? _directory;
  MailAccount? account;
  String? _password;
  Set<String> aliases = {};
  bool settingsReady = true;
  bool _ownerSampleDirty = true;
  OwnerDirectory ownerDirectory = OwnerDirectory();
  Set<String> manualAliases = {}, excludedAliases = {}, deletedAliases = {};
  bool isMyOwner(String token) =>
      ownerDirectory.matches(token, account?.email, aliases);
  bool isMyRow(TaskRow row) => row.owners.any(isMyOwner);
  List<TaskRow> get myRows => workbook?.rows.where(isMyRow).toList() ?? [];
  void _applyAliases() {
    final next = {
      ...manualAliases,
      ...ownerDirectory.counts.keys.where(
        (n) => !excludedAliases.contains(n) && !deletedAliases.contains(n),
      ),
    };
    if (!setEquals(next, aliases)) review = null;
    aliases = next;
  }

  Future<void> _recognizeOwners() async {
    final current = account;
    if (current != null) {
      final recent = await _cache!.recentOwnerHeaders(current.cacheKey);
      if (current.cacheKey != account?.cacheKey) return;
      ownerDirectory.refresh(current.email, recent);
      _ownerSampleDirty = false;
    }
    _applyAliases();
  }

  int characterLimit = 200;
  bool checkCloud = true;
  bool busy = false;
  bool initialized = false;
  int cachedAttachmentBytes = 0;
  String? notice;
  List<MailHeader> headers = [];
  List<MaterialExcerpt> materials = [];
  MailHeader? origin;
  WeeklyWorkbook? workbook;
  WeekFiles? files;
  ReviewDraft? review;
  int? chosenWeek;
  final Map<int, WriteMode> writeModes = {};
  final Map<String, bool> knownGroups = {};
  final Set<String> removedRecipients = {};
  Set<int> repliedRows = {};
  List<AnswerBlock> blocks = [const AnswerBlock('')];
  String heading = '';
  SplitMode splitMode = SplitMode.single;
  static const scheduleChannel = MethodChannel('weekly_task/schedule');
  int intervalMinutes = 0;
  int? materialRow;
  double? uploadFraction;
  String? lastRetrieved;
  final List<File> extraFiles = [];
  bool _background = false;
  Future<void> closeCache() async => _cache?.close();
  Future<bool> automaticSync({bool history = false}) async {
    _background = true;
    await initialize();
    if (!initialized || _cache == null) return false;
    if (account == null ||
        (history
            ? await _cache!.setting(_key, 'history_pending') != 'yes'
            : intervalMinutes == 0)) {
      return true;
    }
    return sync(history: history);
  }

  WeeklyMailClient get mail => WeeklyMailClient(account!, _password!);
  String get _key => account?.cacheKey ?? 'manual';
  String get _fileKey =>
      'sheet:${chosenWeek ?? 0}:${origin?.messageId ?? 'manual'}';
  String get _draftKey => 'draft:$_fileKey';
  String get _optOutKey => 'cc:$_fileKey';

  Map<int, Map<String, dynamic>> catalog = {};
  final Map<int, String> manualNotes = {};
  static const alerts = MethodChannel('weekly_task/arrivals');
  SyncControl? _syncControl;
  bool get indexing => _syncControl != null;
  bool readingHeaders = false;
  int indexed = 0, total = 0;
  bool windowComplete = false, expanded = false;
  String syncFolder = '';
  int? get latestWeek => catalog.keys.firstOrNull;
  DateTime? get latestDate => latestWeek == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(
          catalog[latestWeek]!['arrived'] as int,
        );
  String get latestSource =>
      catalog[latestWeek]?['source'] as String? ?? '手动导入';
  List<int> get weeks =>
      {...catalog.keys, ...manualNotes.keys, ?chosenWeek}.toList()
        ..sort((a, b) => b.compareTo(a));
  bool missingThisWeek(DateTime now) {
    final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
    final last = latestWeek == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            catalog[latestWeek]!['weekStart'] as int? ??
                latestDate!.millisecondsSinceEpoch,
          );
    return !now.isBefore(monday.add(const Duration(hours: 10))) &&
        (last == null || last.isBefore(monday));
  }

  Future<bool> makeWeek(int week) => run(() async {
    if (week < 1 || week > 53) throw const FormatException('周次须在 1 至 53 之间');
    manualNotes.putIfAbsent(week, () => '');
    await saveWeekNote(week, manualNotes[week]!);
    await _selectWeek(week);
  });
  Future<void> saveWeekNote(int week, String note) async {
    manualNotes[week] = note;
    await _cache!.saveSetting(
      _key,
      'manual_notes',
      jsonEncode({
        for (final e in manualNotes.entries) e.key.toString(): e.value,
      }),
    );
  }

  Future<List<MailHeader>> searchBooks(String query) async {
    final since = DateTime.now().subtract(const Duration(days: 21));
    final source = query.trim().isEmpty
        ? _orderedHeaders
        : await _cache!.findHeaders(
            _key,
            query,
            since: expanded ? null : since,
          );
    return source
        .where(
          (h) =>
              h.isWorkbookCandidate &&
              (expanded ||
                  (!h.historical &&
                      (h.received ?? h.date)?.isBefore(since) != true)),
        )
        .take(40)
        .toList();
  }

  Future<List<(String, String)>> searchIndexed(String query) =>
      _cache!.searchMaterials(
        _key,
        _terms(query),
        since: expanded
            ? null
            : DateTime.now().subtract(const Duration(days: 21)),
      );
  void cancelSync() => _syncControl?.stop();

  Future<T> _exclusive<T>(String key, Future<T> Function() action) async {
    final token = DateTime.now().microsecondsSinceEpoch.toString();
    if (!await _cache!.claimSync(key, token)) {
      throw const MailFailure('此邮箱已有同步任务，请稍后继续');
    }
    final heartbeat = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _cache!.refreshLease(key, token),
    );
    try {
      return await action();
    } finally {
      heartbeat.cancel();
      await _cache!.releaseSync(key, token);
    }
  }

  List<MailHeader> get _orderedHeaders => headers.toList()
    ..sort(
      (a, b) => (b.date?.millisecondsSinceEpoch ?? 0).compareTo(
        a.date?.millisecondsSinceEpoch ?? 0,
      ),
    );

  String get author =>
      aliases.firstOrNull ?? account?.email.split('@').first ?? '本人';

  Future<void> initialize({Directory? storageDirectory}) async {
    await run(() async {
      _directory = storageDirectory ?? await getApplicationSupportDirectory();
      await _directory!.create(recursive: true);
      _cache = WeeklyCache(File('${_directory!.path}/weekly.sqlite'));
      final config = await _storage.read(key: _accountStorage);
      final credential = await _storage.read(key: _passwordStorage);
      if (config != null && credential != null) {
        account = MailAccount.fromJson(
          jsonDecode(config) as Map<String, dynamic>,
        );
        _password = credential;
      }
      await _loadAccount();
      await _deliverArrivals();
      await _refreshCacheSize();
    });
    initialized = true;
    notifyListeners();
  }

  Future<bool> run(Future<void> Function() operation) async {
    if (busy) return false;
    busy = true;
    notice = null;
    notifyListeners();
    try {
      await operation();
      return true;
    } on FormatException catch (error) {
      notice = error.message;
    } on MailFailure catch (error) {
      notice = error.message;
    } on CloudAttachmentException catch (error) {
      notice = error.message;
    } on Exception {
      notice = '操作失败，请检查网络、文件和本机存储后重试';
    } finally {
      busy = false;
      notifyListeners();
    }
    return false;
  }

  Future<void> _loadAccount() async {
    final cache = _cache!;
    final stored = await cache.setting(_key, 'owner_choices');
    if (stored != null) {
      final choices = jsonDecode(stored) as Map;
      Set<String> names(String field) =>
          (choices[field] as List).cast<String>().toSet();
      manualAliases = names('manual');
      excludedAliases = names('off');
      deletedAliases = names('deleted');
    } else {
      final legacy = await cache.setting(_key, 'aliases');
      final automatic = await cache.setting(_key, 'alias_override') == 'false';
      manualAliases = legacy == null || automatic
          ? {}
          : (jsonDecode(legacy) as List).cast<String>().toSet();
      excludedAliases = {};
      deletedAliases = {};
    }
    characterLimit =
        int.tryParse(await cache.setting(_key, 'limit') ?? '') ?? 200;
    checkCloud = await cache.setting(_key, 'cloud') != 'false';
    intervalMinutes =
        int.tryParse(await cache.setting(_key, 'interval') ?? '') ?? 0;
    lastRetrieved = await cache.setting(_key, 'last_retrieved');
    final groups = await cache.setting(_key, 'groups');
    knownGroups
      ..clear()
      ..addAll(
        groups == null ? {} : (jsonDecode(groups) as Map).cast<String, bool>(),
      );
    catalog = await cache.catalog(_key);
    manualNotes.clear();
    final notes =
        jsonDecode(await cache.setting(_key, 'manual_notes') ?? '{}') as Map;
    for (final e in notes.entries) {
      manualNotes[int.parse(e.key)] = e.value as String;
    }
    windowComplete = await cache.setting(_key, 'window_complete') == 'yes';
    expanded = await cache.setting(_key, 'expanded') == 'yes';
    headers = await cache.headers(_key);
    await _recognizeOwners();
    settingsReady = true;
    final last = int.tryParse(await cache.setting(_key, 'week') ?? '');
    await _selectWeek(last ?? latestWeek);
  }

  Future<bool> bind(MailAccount value, String password) => run(() async {
    if (!_validAccount(value) ||
        password.isEmpty ||
        password.contains(RegExp(r'[\r\n\x00]'))) {
      throw const FormatException('请检查邮箱、TLS 主机、端口和授权码');
    }
    await _exclusive(
      value.cacheKey,
      () => WeeklyMailClient(value, password).verify(),
    );
    await _storage.write(key: _passwordStorage, value: password);
    await _storage.write(
      key: _accountStorage,
      value: jsonEncode(value.toJson()),
    );
    if (account?.cacheKey != value.cacheKey) {
      settingsReady = false;
      headers = [];
      catalog = {};
      manualNotes.clear();
      aliases = {};
      ownerDirectory = OwnerDirectory();
      _ownerSampleDirty = true;
      manualAliases = {};
      excludedAliases = {};
      deletedAliases = {};
      repliedRows = {};
      materials = [];
      review = null;
      files = null;
      workbook = null;
      extraFiles.clear();
      heading = '';
      blocks = [const AnswerBlock('')];
      chosenWeek = null;
      origin = null;
      windowComplete = false;
      expanded = false;
      lastRetrieved = null;
    }
    account = value;
    _password = password;
    // Account-specific local state is loaded after the binding screen closes.
  });
  Future<void> afterBind() async {
    await run(_loadAccount);
    await scheduleChannel.invokeMethod('set', intervalMinutes);
    await sync();
  }

  WeeklySession? _historyWorker;
  Future<bool>? _historyRound;
  bool get backfilling => _historyRound != null;
  Future<bool> _runHistoryInBackground() async {
    final current = _historyRound;
    if (current != null) return current;
    final key = _key;
    final worker = WeeklySession().._background = true;
    _historyWorker = worker;
    Future<bool> perform() async {
      await worker.initialize(storageDirectory: _directory);
      if (worker.account?.cacheKey != key) return false;
      final ok = await worker.sync(history: true);
      if (_key == key) {
        notice = worker.notice;
        expanded = worker.expanded;
        headers = await _cache!.headers(key);
        notifyListeners();
      }
      return ok;
    }

    _historyRound = perform();
    notifyListeners();
    try {
      return await _historyRound!;
    } finally {
      await worker.closeCache();
      worker.dispose();
      _historyWorker = null;
      _historyRound = null;
      notifyListeners();
    }
  }

  Future<bool> expandHistory() async {
    if (account == null || busy) return false;
    await _cache!.saveSetting(_key, 'history_pending', 'yes');
    await scheduleChannel.invokeMethod<bool>('queueHistory');
    if (await scheduleChannel.invokeMethod<bool>('historyEligible') != true) {
      notice = '已保存扩大范围请求，连接 Wi-Fi 且充电时继续';
      notifyListeners();
      return false;
    }
    return _runHistoryInBackground();
  }

  Future<void> startIfDue() async {
    if (account == null || busy || !initialized) return;
    final last = DateTime.tryParse(lastRetrieved ?? '')?.toLocal();
    final now = DateTime.now();
    if (last == null ||
        now.year != last.year ||
        now.month != last.month ||
        now.day != last.day) {
      if (!await sync()) return;
    }
    final pending = await _cache!.setting(_key, 'history_pending');
    if (pending == 'yes' &&
        await scheduleChannel.invokeMethod<bool>('historyEligible') == true) {
      await _runHistoryInBackground();
    }
  }

  Future<bool> sync({bool history = false}) async {
    if (!history && _historyRound != null) {
      _historyWorker?.cancelSync();
      await _historyRound;
    }
    return run(() async {
      if (account == null) throw const MailFailure('请先绑定企业邮箱');
      final cache = _cache!;
      await _exclusive(_key, () async {
        final control = SyncControl();
        _syncControl = control;
        readingHeaders = true;
        notifyListeners();
        final timer = Timer(const Duration(minutes: 5), control.stop);
        final resumed = history
            ? 0
            : int.tryParse(await cache.setting(_key, 'unfinished') ?? '0') ?? 0;
        indexed = resumed;
        total = resumed;
        final client = mail
          ..control = control
          ..progress = (done, count, folder) {
            indexed = resumed + done;
            total = resumed + count;
            syncFolder = folder;
            notifyListeners();
          };
        try {
          await control.guard(
            client.connected((connection) async {
              if (history) {
                Future<bool> eligible() async =>
                    await scheduleChannel.invokeMethod<bool>(
                      'historyEligible',
                    ) ??
                    false;
                if (!await eligible()) {
                  throw const MailFailure('扩大范围需要连接 Wi-Fi、充电，并保持应用前台或设备空闲');
                }
                await connection.backfill(
                  (f) => cache.cursor(_key, f),
                  (f, v) async =>
                      await cache.setting(_key, 'history:$f:$v') ??
                      await cache.setting(_key, 'window:$f:$v'),
                  (b) => cache.saveBatch(_key, b),
                  eligible,
                );
                if (!await eligible()) {
                  throw const MailFailure('历史索引已暂停，条件满足时继续');
                }
                expanded = true;
                await cache.saveSetting(_key, 'history_pending', 'no');
                await cache.saveSetting(_key, 'expanded', 'yes');
                headers = await cache.headers(_key);
                notice = '历史索引已更新，可再次扩大范围';
                return;
              }
              await connection.sync(
                (f) async {
                  final cur = await cache.cursor(_key, f);
                  return cur != null &&
                          await cache.setting(_key, 'window:$f:${cur.$1}') !=
                              null
                      ? cur
                      : null;
                },
                (b) async {
                  control.check();
                  await cache.saveBatch(_key, b);
                  if (b.headers.isNotEmpty ||
                      ownerDirectory.validityChanged(b.folder, b.validity)) {
                    _ownerSampleDirty = true;
                  }
                },
              );
              control.check();
              windowComplete = true;
              await cache.saveSetting(_key, 'window_complete', 'yes');
              headers = await cache.headers(_key);
              readingHeaders = false;
              notifyListeners();
              if (_ownerSampleDirty) await _recognizeOwners();
              notifyListeners();
              final candidates = _orderedHeaders
                  .where(
                    (h) =>
                        !h.historical &&
                        h.isWorkbookCandidate &&
                        h.from.any(
                          (a) =>
                              a.email.toLowerCase() !=
                              account!.email.toLowerCase(),
                        ),
                  )
                  .toList();
              final named = candidates.where((h) => h.week != null);
              for (final h in [
                ...named,
                ...candidates.where((h) => h.week == null),
              ]) {
                if (latestDate != null &&
                    (h.received ?? h.date)?.isBefore(latestDate!) == true) {
                  continue;
                }
                control.check();
                final receipt = 'processed:${h.folder}:${h.validity}:${h.uid}';
                if (await cache.setting(_key, receipt) == 'yes') continue;
                try {
                  if (await _syncWorkbook(connection, h)) {
                    await cache.saveSetting(_key, receipt, 'yes');
                    break;
                  }
                } on FormatException {
                  /* An ordinary .xlsx need not be a weekly workbook. */
                }
                await cache.saveSetting(_key, receipt, 'yes');
              }
              if (catalog.isEmpty) notice = '已检索，确无匹配的周表';
            }),
          );
          control.check();
          if (!history) {
            lastRetrieved = DateTime.now().toIso8601String();
            await cache.saveSetting(_key, 'last_retrieved', lastRetrieved!);
            await cache.saveSetting(_key, 'unfinished', '0');
          }
          notice ??= '检索已完成';
        } on Exception catch (error) {
          if (!history) await cache.saveSetting(_key, 'unfinished', '$indexed');
          final percent = total == 0 ? 0 : (indexed * 100 ~/ total);
          if (history && error is MailFailure) rethrow;
          throw MailFailure('已完成 $percent%，可继续（$indexed / $total 封）');
        } finally {
          timer.cancel();
          _syncControl = null;
          readingHeaders = false;
        }
      });
    });
  }

  Future<bool> openCandidate(MailHeader h) => run(() async {
    await _exclusive(
      _key,
      () => mail.connected((connection) async {
        if (!await _syncWorkbook(connection, h, select: true)) {
          throw const MailFailure('该邮件未找到可读取的周表');
        }
      }),
    );
  });

  Future<void> refreshAfterBackground() async {
    if (busy || !initialized || _cache == null || account == null) return;
    final updated = await _cache!.setting(_key, 'last_retrieved');
    if (updated != null && updated != lastRetrieved && !busy) {
      await run(_loadAccount);
    }
  }

  Future<bool> openStoredWeek(int week, String? accountKey) async {
    if (accountKey != _key) return false;
    if (_cache != null) catalog = await _cache!.catalog(_key);
    if (!catalog.containsKey(week)) return false;
    return selectWeek(week);
  }

  Future<bool> selectWeek(int week) => run(() => _selectWeek(week));

  Future<void> _selectWeek(int? week) async {
    chosenWeek = week;
    final entry = catalog[week];
    origin = entry == null
        ? _originFor(week)
        : (entry['origin'] == null
              ? null
              : MailHeader.fromJson(entry['origin']));

    writeModes.clear();
    materials = [];
    review = null;
    workbook = null;
    files = null;
    repliedRows = {};
    removedRecipients.clear();
    blocks = [const AnswerBlock('')];
    heading = '';
    splitMode = SplitMode.single;
    extraFiles.clear();
    materialRow = null;
    if (week == null) return;
    final cache = _cache!;
    if (!_background) await cache.saveSetting(_key, 'week', '$week');
    final metadata = entry == null
        ? await cache.setting(_key, _fileKey)
        : jsonEncode(entry['files']);
    if (metadata != null) {
      final stored = WeekFiles.fromJson(
        (jsonDecode(metadata) as Map).cast<String, dynamic>(),
      );
      if (await File(stored.read).exists() &&
          (stored.write == null || await File(stored.write!).exists())) {
        await _loadWorkbook(stored, week);
        if (entry == null && !manualNotes.containsKey(week)) {
          final digest = (await sha256.bind(File(stored.read).openRead()).first)
              .toString();
          final stamp = origin?.date ?? await File(stored.read).lastModified();
          await cache.recordWeek(
            _key,
            workbook!.week,
            digest,
            {
              'origin': origin?.toJson(),
              'files': stored.json,
              'source':
                  origin?.from.firstOrNull?.personalName ??
                  origin?.from.firstOrNull?.email ??
                  '手动导入',
              'weekStart': stamp.millisecondsSinceEpoch,
            },
            stamp,
            true,
          );
          catalog = await cache.catalog(_key);
        }
      }
    }
    final replied = await cache.setting(_key, 'replied:$_fileKey');
    if (replied != null) {
      repliedRows = (jsonDecode(replied) as List).cast<int>().toSet();
    }
    final optedOut = await cache.setting(_key, _optOutKey);
    if (optedOut != null) {
      removedRecipients.addAll((jsonDecode(optedOut) as List).cast<String>());
    }
    final storedDraft = await cache.setting(_key, _draftKey);
    if (storedDraft != null) {
      final raw = jsonDecode(storedDraft) as Map<String, dynamic>;
      heading = raw['heading'] as String;
      splitMode = SplitMode.values.byName(raw['mode'] as String);
      extraFiles.addAll(
        (raw['extras'] as List? ?? []).cast<String>().map(File.new),
      );
      blocks = [
        for (final item in raw['blocks'] as List)
          AnswerBlock(
            item['text'] as String,
            origin: item['origin'] as String?,
            source: item['source'] as String?,
          ),
      ];
    }
  }

  MailHeader? _originFor(int? week) {
    if (week == null) return null;
    final matching = _orderedHeaders.where(
      (h) =>
          h.week == week &&
          h.from.any(
            (a) => a.email.toLowerCase() != account?.email.toLowerCase(),
          ),
    );
    final newest = matching.firstOrNull;
    if (newest == null) return null;
    final thread = collectThread(newest, headers);
    final roots = thread.where(
      (h) =>
          h.week == week &&
          h.from.isNotEmpty &&
          h.from.first.email.toLowerCase() != account?.email.toLowerCase() &&
          !RegExp(
            r'^\s*(?:re|回复)\s*[:：]',
            caseSensitive: false,
          ).hasMatch(h.subject),
    );
    return roots.firstOrNull ?? newest;
  }

  Future<bool> _syncWorkbook(
    WeeklyMailClient connection,
    MailHeader start, {
    bool select = false,
  }) async {
    final week = start
        .week; // Filename disambiguation only. The parser chooses the week.
    final thread = collectThread(start, headers);
    final sender = start.from.firstOrNull?.email.toLowerCase();
    String subject(MailHeader h) => h.subject
        .replaceFirst(
          RegExp(r'^(?:(?:re|回复)\s*[:：]\s*)+', caseSensitive: false),
          '',
        )
        .trim();
    final candidates =
        [
              start,
              ..._orderedHeaders.where(
                (h) => h.messageId != start.messageId || h.uid != start.uid,
              ),
            ]
            .where(
              (h) =>
                  (thread.contains(h) && (h.week == null || h.week == week)) ||
                  (sender != null &&
                      h.week == week &&
                      subject(h) == subject(start) &&
                      start.date != null &&
                      h.date != null &&
                      h.date!.difference(start.date!).inDays.abs() <= 10 &&
                      h.from.any((a) => a.email.toLowerCase() == sender)),
            )
            .take(30);
    File? local;
    File? cloud;
    MailHeader? localSource, cloudSource;
    String? cloudError;
    for (final header in candidates) {
      connection.control?.check();
      final memoKey =
          'parts2:${header.folder}:${header.validity}:${header.uid}';
      final memo = await _cache!.setting(_key, memoKey);
      final Map<String, dynamic> parts;
      if (memo != null) {
        parts = jsonDecode(memo) as Map<String, dynamic>;
      } else {
        final content = await connection.content(header);
        parts = {
          'books': [
            for (final a in content.workbooks)
              [a.part, a.name, a.size, a.encoding],
          ],
          'ids': findCloudIdentities(
            '${content.html}\n${content.text}',
          ).toList(),
        };
        await _cache!.saveSetting(_key, memoKey, jsonEncode(parts));
      }
      if (local == null) {
        final choices = [
          for (final a in parts['books'] as List)
            MailAttachment(a[0], a[1], a[2], a[3]),
        ];
        final matching = choices
            .where((a) => RegExp('第?\\s*$week\\s*周').hasMatch(a.name))
            .toList();
        final choice =
            matching.singleOrNull ??
            (matching.isEmpty ? choices.singleOrNull : null);
        if (choice != null) {
          final path = _attachmentPath(header, 'local-${choice.part}');
          final target = File(path);
          if (!await target.exists()) {
            final staging = File(
              '$path.${DateTime.now().microsecondsSinceEpoch}.part',
            );
            try {
              await connection.downloadAttachment(header, choice, staging);
              await requireWorkbookMagic(staging);
              await staging.rename(path);
            } finally {
              if (await staging.exists()) await staging.delete();
            }
          }
          local = target;
          localSource = header;
        }
      }
      if (checkCloud && cloud == null && cloudError == null) {
        final ids = (parts['ids'] as List).cast<String>().toSet();
        if (ids.isNotEmpty) {
          final target = File(_attachmentPath(header, 'cloud'));
          try {
            if (await target.exists() ||
                await _downloadCloud(
                  ids,
                  week ?? 0,
                  target,
                  connection.control,
                )) {
              cloud = target;
              cloudSource = header;
            }
          } on CloudAttachmentException catch (error) {
            cloudError = error.message;
          }
        }
      }
      if (local != null &&
          (!checkCloud || cloud != null || cloudError != null)) {
        break;
      }
    }
    connection.control?.check();
    final read = cloud ?? local;
    if (read == null) {
      if (cloudError != null) throw CloudAttachmentException(cloudError);
      return false;
    }
    final record = WeekFiles(
      read.path,
      cloudError != null ? null : (local ?? read).path,
      cloud != null,
    );
    final parsed = await _readInWorker(read.path, null);
    connection.control?.check();
    await _recordWorkbook(
      record,
      parsed,
      start,
      historical: start.historical,
      sourceHeader: cloudSource ?? localSource,
      control: connection.control,
    );
    if (select && chosenWeek != parsed.week) await _selectWeek(parsed.week);
    if (cloudError != null) notice = '$cloudError。请核对最新周表后再回填';
    return true;
  }

  Future<bool> _downloadCloud(
    Set<String> ids,
    int week,
    File target,
    SyncControl? control,
  ) async {
    control?.check();
    final downloader = CloudWorkbookDownloader();
    control?.cancelTransfer = downloader.cancel;
    try {
      return await downloader.download(ids, week, target);
    } finally {
      control?.cancelTransfer = null;
    }
  }

  Future<void> _recordWorkbook(
    WeekFiles record,
    WeeklyWorkbook parsed,
    MailHeader? header, {
    bool historical = false,
    MailHeader? sourceHeader,
    SyncControl? control,
  }) async {
    final cache = _cache!;
    final sourceMail = sourceHeader ?? header;
    final stamp = sourceMail?.received ?? sourceMail?.date ?? DateTime.now();
    final digest = (await sha256.bind(File(record.read).openRead()).first)
        .toString();
    control?.check();
    final oldLatest = latestDate;
    final priorFirst = catalog[parsed.week]?['weekStart'] as int?;
    final sameSeason =
        priorFirst != null &&
        stamp
                .difference(DateTime.fromMillisecondsSinceEpoch(priorFirst))
                .inDays
                .abs() <
            120;
    final source = sourceMail?.from.firstOrNull;
    final data = {
      'origin': header?.toJson(),
      'files': record.json,
      'source': source?.personalName ?? source?.email ?? '手动导入',
      'weekStart': sameSeason ? priorFirst : stamp.millisecondsSinceEpoch,
    };
    bool fresh = false;
    final covered = parsed.coveredWeeks.isEmpty
        ? [parsed.week]
        : parsed.coveredWeeks;
    final key = 'sheet:${parsed.week}:${header?.messageId ?? 'manual'}';
    final legacy = await cache.setting(_key, key);
    bool known = false;
    if (legacy != null && !catalog.containsKey(parsed.week)) {
      final old = WeekFiles.fromJson(jsonDecode(legacy));
      if (await File(old.read).exists()) {
        known =
            old.read == record.read ||
            (await sha256.bind(File(old.read).openRead()).first).toString() ==
                digest;
      }
    }
    final announce =
        !known &&
        !historical &&
        (oldLatest == null || !stamp.isBefore(oldLatest));
    await cache.transaction(() async {
      for (final w in covered) {
        final inserted = await cache.recordWeek(
          _key,
          w,
          digest,
          data,
          stamp,
          historical,
        );
        if (w == parsed.week) fresh = inserted;
      }
      await cache.saveSetting(_key, key, jsonEncode(record.json));
      if (fresh && announce) {
        final replied =
            jsonDecode(await cache.setting(_key, 'replied:$key') ?? '[]')
                as List;
        await cache.saveSetting(
          _key,
          'arrival:${parsed.week}:$digest',
          jsonEncode({
            'week': parsed.week,
            'total': parsed.rows.where(isMyRow).length,
            'pending': parsed.rows
                .where(isMyRow)
                .where((r) => !replied.contains(r.number))
                .length,
            'account': _key,
            'digest': digest,
          }),
        );
      }
    });
    catalog = await cache.catalog(_key);
    if (!historical && (oldLatest == null || !stamp.isBefore(oldLatest)) ||
        chosenWeek == null) {
      await _selectWeek(parsed.week);
    }
    await _deliverArrivals();
  }

  Future<void> _deliverArrivals() async {
    final cache = _cache!;
    final queued = await cache.settingsWithPrefix(_key, 'arrival:');
    for (final item in queued.entries) {
      try {
        await alerts.invokeMethod('arrival', jsonDecode(item.value));
        await cache.deleteSetting(_key, item.key);
      } on MissingPluginException {
        return;
      } on PlatformException {
        return;
      }
    }
  }

  Stream<File> _cachedAttachments() async* {
    final directory = _directory;
    if (directory == null) return;
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is File &&
          RegExp(
            r'^[a-f0-9]{64}\.xlsx$',
          ).hasMatch(entry.uri.pathSegments.last)) {
        yield entry;
      }
    }
  }

  Future<void> _refreshCacheSize() async {
    var bytes = 0;
    await for (final file in _cachedAttachments()) {
      bytes += await file.length();
    }
    cachedAttachmentBytes = bytes;
  }

  Future<bool> clearAttachmentCache() => run(() async {
    final current = files;
    await for (final file in _cachedAttachments()) {
      await file.delete();
    }
    if (current != null &&
        (!await File(current.read).exists() ||
            (current.write != null && !await File(current.write!).exists()))) {
      workbook = null;
      files = null;
      review = null;
    }
    await _cache!.customStatement(
      "DELETE FROM account_setting WHERE account=? AND name LIKE 'processed:%'",
      [_key],
    );
    await _refreshCacheSize();
    notice = '已清理下载的附件，可重新同步';
  });

  String _attachmentPath(MailHeader header, String suffix) {
    final id = sha256.convert(
      utf8.encode(
        '$_key|${header.folder}|${header.validity}|${header.uid}|$suffix',
      ),
    );
    return '${_directory!.path}/$id.xlsx';
  }

  Future<bool> importWorkbook(String path) => run(() async {
    final source = File(path);
    await requireWorkbookMagic(source);
    final parsed = await _readInWorker(path, null);
    final newPath =
        '${_directory!.path}/import-${DateTime.now().microsecondsSinceEpoch}.xlsx';
    await source.copy(newPath);
    await _recordWorkbook(WeekFiles(newPath, newPath, false), parsed, null);
  });

  Future<void> _loadWorkbook(WeekFiles record, int week) async {
    final path = record.read;
    workbook = await _readInWorker(path, null, week);
    files = record.cloud && record.write == null
        ? WeekFiles(record.read, record.read, true)
        : record;
  }

  Future<bool> saveSettings(
    Set<String> names,
    int limit,
    bool cloud, {
    int? interval,
    Set<String>? excluded,
    Set<String>? deleted,
  }) async {
    final cache = _cache;
    final key = _key;
    final off = {...(excluded ?? excludedAliases)};
    final removed = {...(deleted ?? deletedAliases)};
    try {
      if (cache == null) throw const FormatException('设置尚未加载，请重试');
      if (limit < 1 || limit > 32767) {
        throw const FormatException('请输入 1 至 32767 的字数上限');
      }
      if (interval != null && interval != intervalMinutes) {
        await scheduleChannel.invokeMethod<void>('set', interval);
      }
      await cache.transaction(() async {
        await cache.saveSetting(
          key,
          'owner_choices',
          jsonEncode({
            'manual': names.toList(),
            'off': off.toList(),
            'deleted': removed.toList(),
          }),
        );
        await cache.saveSetting(key, 'limit', '$limit');
        await cache.saveSetting(key, 'cloud', '$cloud');
        if (interval != null) {
          await cache.saveSetting(key, 'interval', '$interval');
        }
      });
      if (_key != key) throw const FormatException('账号已切换，请重新打开设置核对');
      manualAliases = {...names};
      excludedAliases = off;
      deletedAliases = removed;
      _applyAliases();
      characterLimit = limit;
      checkCloud = cloud;
      if (interval != null) intervalMinutes = interval;
      notifyListeners();
      return true;
    } on FormatException catch (e) {
      notice = e.message;
    } on Exception {
      notice = '设置保存失败，请检查本机存储及自动检索设置后重试';
    }
    notifyListeners();
    return false;
  }

  Future<bool> loadMaterials(TaskRow row) => run(() async {
    materials = [];
    if (account == null) {
      notice = '绑定企业邮箱后可查找相关邮件';
      return;
    }
    final cache = _cache!;
    final cues = _terms(row.title);
    if (cues.isEmpty) {
      notice = '任务正文缺少可检索的关键词';
      return;
    }
    materialRow = row.number;
    final ordered = _orderedHeaders;
    final candidates = {
      ...ordered
          .where((h) => _terms(h.subject).intersection(cues).isNotEmpty)
          .take(8),
      ...ordered.take(30),
    };
    Future<void> showCached() async {
      final matches = await cache.searchMaterials(_key, cues);
      final seen = <String>{};
      materials = [
        for (final m in matches)
          if (seen.add(m.$1)) MaterialExcerpt(m.$1, m.$2),
      ].take(5).toList();
      notifyListeners();
    }

    await showCached();
    final pending = <MailHeader>[];
    for (final header in candidates) {
      if (!await cache.isMaterialIndexed(_key, header)) pending.add(header);
    }
    String? warning;
    try {
      if (pending.isNotEmpty) {
        await _exclusive(
          _key,
          () => mail.connected((connection) async {
            for (final (i, header) in pending.indexed) {
              notice = '正在检索正文和附件（${i + 1}/${pending.length}）';
              notifyListeners();
              final content = await connection.content(header);
              final text = content.text.trim().isNotEmpty
                  ? content.text
                  : _plainHtml(content.html);
              final excerpts = <String, List<(String, Set<String>)>>{};
              var complete = true;
              for (final a in content.attachments.where(
                (a) =>
                    a.size <= 8 * 1024 * 1024 &&
                    materialExtensions.contains(materialExtension(a.name)),
              )) {
                final temporary = await Directory.systemTemp.createTemp(
                  'weekly-material-',
                );
                try {
                  final path = '${temporary.path}/data';
                  await connection.downloadAttachment(header, a, File(path));
                  final extracted = await _extractInWorker(path, a.name);
                  excerpts[a.name] = _sentences(extracted);
                } on Exception {
                  complete = false;
                  warning = '部分附件暂时无法读取，已显示可检索的素材';
                } finally {
                  await temporary.delete(recursive: true);
                }
              }
              await cache.indexMaterial(
                _key,
                header,
                _sentences(text),
                attachments: excerpts,
                complete: complete,
              );
            }
          }),
        );
      }
    } on MailFailure {
      warning = '邮箱暂时无法读取，已检索本机缓存';
    }
    await showCached();
    notice =
        warning ?? (materials.isEmpty ? '已检索近期邮件和相关主题，正文和支持的附件中未找到匹配文字' : null);
  });

  void updateDraft({
    String? title,
    List<AnswerBlock>? newBlocks,
    SplitMode? mode,
  }) {
    heading = title ?? heading;
    blocks = newBlocks ?? blocks;
    splitMode = mode ?? splitMode;
    notifyListeners();
    _persistDraft();
  }

  Future<bool> addExtras(List<(String, String)> selected) => run(() async {
    for (final (path, name) in selected) {
      final safe = name.replaceAll(RegExp(r'[\\/\x00-\x1f]'), '_').trim();
      if (safe.isEmpty || safe == '.' || safe == '..') {
        throw const FormatException('无效的文件名');
      }
      final folder = await _directory!.createTemp('extra-');
      final copy = await File(path).copy('${folder.path}/$safe');
      extraFiles.add(copy);
      review = null;
      await _persistDraft();
    }
  });

  Future<bool> removeExtra(File file) => run(() async {
    extraFiles.remove(file);
    review = null;
    await _persistDraft();
    if (await file.exists()) await file.delete();
  });

  Future<void> _persistDraft() async {
    final cache = _cache;
    if (cache == null) return;
    await cache.saveSetting(
      _key,
      _draftKey,
      jsonEncode({
        'heading': heading,
        'mode': splitMode.name,
        'extras': extraFiles.map((f) => f.path).toList(),
        'blocks': [
          for (final b in blocks)
            {'text': b.text, 'origin': b.origin, 'source': b.source},
        ],
      }),
    );
  }

  void overrideMode(int row, WriteMode mode) {
    writeModes[row] = mode;
    notifyListeners();
  }

  Future<bool> prepareReview() => run(() async {
    review = null;
    final answer = renderAnswer(heading, blocks, splitMode);
    final rows = myRows;
    if (answer.isEmpty || rows.isEmpty) {
      throw const FormatException('请先导入周表并填写至少一条答复');
    }
    final changes = planChanges(rows, author, answer, writeModes);
    final source = files?.write;
    if (source == null) {
      throw const FormatException('请先检索邮件周表，或导入已核对的 Excel 周表');
    }
    if (!changes.any((c) => c.mode != WriteMode.skip && c.before != c.after)) {
      throw const FormatException('没有待写入的修改，请选择需要追加或覆盖的任务行');
    }
    File output;
    String? note;
    {
      var targetSheet = workbook!.sheetPath;
      final useCloud = files!.cloud && source != files!.read;
      final data = changes.toList();
      if (useCloud) {
        final week = workbook!.week;
        final local = await _readInWorker(source, null, week);
        targetSheet = local.sheetPath;
        final byNumber = {for (final row in local.rows) row.number: row};
        for (var i = 0; i < data.length; i++) {
          final change = data[i];
          if (change.mode == WriteMode.skip) continue;
          final matching = byNumber[change.row.number];
          if (matching == null ||
              matching.title != change.row.title ||
              (matching.progress.isNotEmpty &&
                  matching.progress != change.before) ||
              matching.owners.length != change.row.owners.length ||
              !matching.owners.toSet().containsAll(change.row.owners)) {
            throw const FormatException('云表和本地表行内容有差异，请手动导入核对后的周表');
          }
          data[i] = RowChange(
            matching,
            change.mode,
            change.before,
            change.after,
          );
        }
        note = '本次回填使用本地附件版本。已有进度以云附件母版为准。';
      }
      final outputPath =
          '${_directory!.path}/第${workbook!.week}周早会任务落实进度-${DateTime.now().microsecondsSinceEpoch}.xlsx';
      await _writeInWorker(source, outputPath, data, targetSheet);
      output = File(outputPath);
    }
    final base = files?.read;
    final digest = base == null
        ? ''
        : (await sha256.bind(File(base).openRead()).first).toString();
    final id = sha256
        .convert(
          utf8.encode(
            '$_fileKey|$digest|${rows.map((r) => r.number).join(',')}',
          ),
        )
        .toString();
    final root = origin;
    final recipients = root == null || account == null
        ? null
        : resolveRecipients(
            origin: root,
            thread: collectThread(root, headers),
            self: account!.email,
            optedOut: removedRecipients,
            knownGroups: knownGroups,
          );
    review = ReviewDraft(
      root,
      answer,
      changes,
      output,
      id,
      recipients,
      characterCount(blocks) > characterLimit ||
          blocks.any((b) => b.state == BlockState.draft),
      note,
    );
  });

  Future<void> removeRecipient(String email) async {
    removedRecipients.add(email.toLowerCase());
    notifyListeners();
    await _cache!.saveSetting(
      _key,
      _optOutKey,
      jsonEncode(removedRecipients.toList()),
    );
  }

  Future<void> confirmGroup(String email, bool isGroup) async {
    knownGroups[email.toLowerCase()] = isGroup;
    notifyListeners();
    await _cache!.saveSetting(_key, 'groups', jsonEncode(knownGroups));
  }

  Future<bool> send({bool bodyOnly = false}) => run(() async {
    final draft = review;
    final recipientPlan = draft?.recipients;
    if (draft == null ||
        recipientPlan == null ||
        draft.origin == null ||
        account == null) {
      throw const MailFailure('请绑定邮箱并同步原始周表邮件后重试');
    }
    if (draft.changes.any(
      (change) => change.mode != WriteMode.skip && !isMyRow(change.row),
    )) {
      throw const MailFailure('负责人设置已变化，请重新核对本周答复');
    }
    final cache = _cache!;
    if (draft.output == null || !await draft.output!.exists()) {
      throw const MailFailure('请重新生成回填表格');
    }
    if (bodyOnly &&
        ![
          draft.output!,
          ...extraFiles,
        ].any((f) => f.lengthSync() > 50 * 1024 * 1024)) {
      throw const MailFailure('仅大附件支持只发正文');
    }
    final oldResult = await cache.sendOutcome(_key, draft.id);
    if (oldResult == 'sent') {
      notice = '这份周表已经发送';
      return;
    }
    if (oldResult == 'pending') throw const MailFailure('上次发送结果未知，请先在邮箱内核对');
    if (!await cache.claimSend(_key, draft.id)) {
      throw const MailFailure('这份周表已发送或正在发送');
    }
    var deliveryStarted = false;
    final mime = File('${_directory!.path}/${draft.id}.eml');
    try {
      final cc = recipientPlan.cc
          .where((recipient) {
            final email = recipient.address.email.toLowerCase();
            if (removedRecipients.contains(email)) return false;
            if (recipient.needsConfirmation &&
                !knownGroups.containsKey(email)) {
              throw const MailFailure('请先确认所有待核对的抄送组');
            }
            final group = knownGroups[email] ?? recipient.group;
            return !group || recipient.messages * 2 >= recipient.threadSize;
          })
          .map((r) => r.address)
          .toList();
      await writeMime(
        destination: mime,
        account: account!,
        origin: draft.origin!,
        to: recipientPlan.to,
        cc: cc,
        body: bodyOnly ? draft.answer : workbookCoverNote,
        trackingId: draft.id,
        attachment: bodyOnly ? null : draft.output!,
        extras: bodyOnly ? [] : extraFiles,
      );
      deliveryStarted = true;
      final outgoing = OutgoingMail(account!, _password!);
      try {
        await outgoing.send(
          mime,
          [recipientPlan.to, ...cc],
          onProgress: (value) {
            uploadFraction = value;
            notifyListeners();
          },
        );
      } on DeliveryFailure catch (error) {
        if (!error.uncertain) await cache.releaseSend(_key, draft.id);
        rethrow;
      }
      await cache.saveSendOutcome(_key, draft.id, 'sent');
      {
        repliedRows.addAll(
          draft.changes
              .where((c) => c.mode != WriteMode.skip)
              .map((c) => c.row.number),
        );
        await cache.saveSetting(
          _key,
          'replied:$_fileKey',
          jsonEncode(repliedRows.toList()),
        );
      }
      bool copied = false;
      try {
        copied = await _exclusive(_key, () => outgoing.appendSent(mime, mail));
      } on MailFailure {
        copied = false;
      }
      notice = copied ? '邮件已发送，已保存副本到「已发送」' : '邮件已发送，服务器未确认「已发送」副本';
    } finally {
      uploadFraction = null;
      if (!deliveryStarted) await cache.releaseSend(_key, draft.id);
      if (await mime.exists()) await mime.delete();
    }
  });

  static bool _validAccount(MailAccount account) {
    final email = RegExp(r'^[^\s<>@]+@[a-zA-Z0-9.-]+$');
    final host = RegExp(r'^[a-zA-Z0-9.-]+$');
    return email.hasMatch(account.email) &&
        host.hasMatch(account.imapHost) &&
        host.hasMatch(account.smtpHost) &&
        account.imapPort > 0 &&
        account.imapPort < 65536 &&
        account.smtpPort > 0 &&
        account.smtpPort < 65536;
  }
}

// Keep SQLite and live mail connections outside file-processing isolates.
Future<WeeklyWorkbook> _readInWorker(
  String path,
  Set<String>? aliases, [
  int? week,
]) => Isolate.run(() => WeeklyWorkbook.read(path, aliases, week: week));
Future<void> _writeInWorker(
  String source,
  String output,
  List<RowChange> changes,
  String sheet,
) => Isolate.run(() => writePatchedWorkbook(source, output, changes, sheet));
Future<String> _extractInWorker(String path, String name) =>
    Isolate.run(() => extractMaterialText(path, name));

const workbookCoverNote = '本周任务进度已填入随附的 Excel 周表，请查收。';

List<(String, Set<String>)> _sentences(String text) {
  final result = <(String, Set<String>)>[];
  for (final line in text.split(RegExp(r'[\r\n。！？]+'))) {
    final clean = line.trim();
    if (clean.startsWith('>')) continue;
    for (var offset = 0; offset < clean.length; offset += 220) {
      final end = (offset + 220).clamp(0, clean.length);
      final part = clean.substring(offset, end).trim();
      if (part.length >= 2) result.add((part, _terms(part)));
      if (result.length >= 240) return result;
    }
  }
  return result;
}

Set<String> _terms(String value) {
  final lowered = value.toLowerCase();
  final terms = RegExp(
    r'[a-z0-9]{2,}',
  ).allMatches(lowered).map((m) => m[0]!).toSet();
  for (final match in RegExp(r'[\u3400-\u9fff]{2,}').allMatches(lowered)) {
    final text = match[0]!;
    for (var i = 0; i < text.length - 1; i++) {
      terms.add(text.substring(i, i + 2));
    }
  }
  return terms;
}

String _plainHtml(String html) => html
    .replaceAll(
      RegExp(
        r'<(?:script|style)\b[^>]*>[\s\S]*?</(?:script|style)>',
        caseSensitive: false,
      ),
      '',
    )
    .replaceAll(
      RegExp(r'</?(?:p|div|br|li)\b[^>]*>', caseSensitive: false),
      '\n',
    )
    .replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');
