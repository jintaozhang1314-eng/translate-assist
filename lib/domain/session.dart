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
  String? lastRetrieved;
  final List<File> extraFiles = [];
  bool _background = false;
  Future<void> closeCache() async => _cache?.close();
  Future<bool> automaticSync() async {
    _background = true;
    await initialize();
    if (!initialized || _cache == null) return false;
    if (account == null || intervalMinutes == 0) return true;
    return sync();
  }

  WeeklyMailClient get mail => WeeklyMailClient(account!, _password!);
  String get _key => account?.cacheKey ?? 'manual';
  String get _fileKey =>
      'sheet:${chosenWeek ?? 0}:${origin?.messageId ?? 'manual'}';
  String get _draftKey => 'draft:$_fileKey';
  String get _optOutKey => 'cc:$_fileKey';

  List<int> get weeks => {
    for (final header in headers)
      if (header.week case final int week when week >= 1 && week <= 53) week,
    ?chosenWeek,
  }.toList()..sort((a, b) => b.compareTo(a));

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
    final learned = await cache.setting(_key, 'aliases');
    aliases = learned == null
        ? {}
        : (jsonDecode(learned) as List).cast<String>().toSet();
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
    headers = await cache.headers(_key);
    final last = int.tryParse(await cache.setting(_key, 'week') ?? '');
    await _selectWeek(
      last ?? _orderedHeaders.where((h) => h.week != null).firstOrNull?.week,
    );
  }

  Future<bool> bind(MailAccount value, String password) => run(() async {
    if (!_validAccount(value) ||
        password.isEmpty ||
        password.contains(RegExp(r'[\r\n\x00]'))) {
      throw const FormatException('请检查邮箱、TLS 主机、端口和授权码');
    }
    await WeeklyMailClient(value, password).verify();
    await _storage.write(key: _passwordStorage, value: password);
    await _storage.write(
      key: _accountStorage,
      value: jsonEncode(value.toJson()),
    );
    account = value;
    _password = password;
    await _loadAccount();
    await scheduleChannel.invokeMethod<void>('set', intervalMinutes);
    try {
      await _sync();
    } on Exception {
      notice = '邮箱已绑定，首次同步未完成，请点击重新同步';
    }
  });

  Future<bool> sync() => run(_sync);

  Future<void> _sync() async {
    if (account == null) throw const MailFailure('请先绑定企业邮箱');
    final cache = _cache!;
    final token = DateTime.now().microsecondsSinceEpoch.toString();
    if (!await cache.claimSync(_key, token)) {
      notice = '已有邮件检索正在运行，请稍后刷新';
      return;
    }
    try {
      await mail.connected((connection) async {
        notice = '正在检索收件箱和已发送邮件…';
        notifyListeners();
        await connection.sync(
          (folder) => cache.cursor(_key, folder),
          (batch) => cache.saveBatch(_key, batch),
        );
        headers = await cache.headers(_key);
        if (await cache.setting(_key, 'alias_override') != 'true') {
          aliases.addAll(learnAliases(account!.email, _orderedHeaders));
          await cache.saveSetting(
            _key,
            'aliases',
            jsonEncode(aliases.toList()),
          );
        }
        final latest = _orderedHeaders.where((h) => h.week != null).firstOrNull;
        if (latest == null) {
          notice = '最近邮件里未找到周任务表';
          return;
        }
        final nextOrigin = _originFor(latest.week);
        if (latest.week != chosenWeek ||
            origin?.messageId != nextOrigin?.messageId ||
            files == null) {
          await _selectWeek(latest.week);
        } else {
          origin = nextOrigin;
        }
        notice = '正在读取第 ${latest.week} 周表格附件…';
        notifyListeners();
        try {
          notice = null;
          await _syncWorkbook(connection);
          if (_background && files != null) {
            await cache.saveSetting(_key, 'week', '${latest.week}');
          }
        } finally {
          await _refreshCacheSize();
        }
      });
      lastRetrieved = DateTime.now().toLocal().toIso8601String();
      await cache.saveSetting(_key, 'last_retrieved', lastRetrieved!);
      notice ??= '邮件检索完成';
    } finally {
      await cache.releaseSync(_key, token);
    }
  }

  Future<void> refreshAfterBackground() async {
    if (busy || !initialized || _cache == null || account == null) return;
    final updated = await _cache!.setting(_key, 'last_retrieved');
    if (updated != null && updated != lastRetrieved && !busy) {
      await run(_loadAccount);
    }
  }

  Future<bool> selectWeek(int week) => run(() => _selectWeek(week));

  Future<void> _selectWeek(int? week) async {
    chosenWeek = week;
    origin = _originFor(week);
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
    final metadata = await cache.setting(_key, _fileKey);
    if (metadata != null) {
      final stored = WeekFiles.fromJson(
        (jsonDecode(metadata) as Map).cast<String, dynamic>(),
      );
      if (await File(stored.read).exists() &&
          (stored.write == null || await File(stored.write!).exists())) {
        await _loadWorkbook(stored, week);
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

  Future<void> _syncWorkbook(WeeklyMailClient connection) async {
    final week = chosenWeek;
    final start = origin;
    if (week == null || start == null) {
      notice = '尚未检索到含周表的来信，请核对邮件主题或导入周表';
      return;
    }
    final thread = collectThread(start, headers);
    final sender = start.from.firstOrNull?.email.toLowerCase();
    String subject(MailHeader h) => h.subject
        .replaceFirst(
          RegExp(r'^(?:(?:re|回复)\s*[:：]\s*)+', caseSensitive: false),
          '',
        )
        .trim();
    final candidates = _orderedHeaders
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
    String? cloudError;
    for (final header in candidates) {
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
            final staging = File('$path.part');
            try {
              await connection.downloadAttachment(header, choice, staging);
              await requireWorkbookMagic(staging);
              await staging.rename(path);
            } finally {
              if (await staging.exists()) await staging.delete();
            }
          }
          local = target;
        }
      }
      if (checkCloud && cloud == null && cloudError == null) {
        final ids = (parts['ids'] as List).cast<String>().toSet();
        if (ids.isNotEmpty) {
          final target = File(_attachmentPath(header, 'cloud'));
          try {
            if (await target.exists() ||
                await CloudWorkbookDownloader().download(ids, week, target)) {
              cloud = target;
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
    if (cloudError != null) {
      notice = '$cloudError。请核对最新周表后再回填';
      if (local != null) {
        final readonly = WeekFiles(local.path, null, false);
        await _loadWorkbook(readonly, week);
        await _cache!.saveSetting(_key, _fileKey, jsonEncode(readonly.json));
      }
      return;
    }
    final read = cloud ?? local;
    if (read == null) {
      notice = '线程中未找到可读取的周表，请手动导入';
      return;
    }
    final record = WeekFiles(read.path, (local ?? read).path, cloud != null);
    if (files?.read != record.read ||
        files?.write != record.write ||
        workbook == null) {
      await _loadWorkbook(record, week);
    }
    await _cache!.saveSetting(_key, _fileKey, jsonEncode(record.json));
    if (cloud != null) notice = '本周表来自云附件，已自动拉取';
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
    final mine = aliases.toSet();
    final parsed = await _readInWorker(path, mine);
    final newPath =
        '${_directory!.path}/import-${DateTime.now().microsecondsSinceEpoch}.xlsx';
    await source.copy(newPath);
    await _selectWeek(parsed.week);
    workbook = parsed;
    files = WeekFiles(newPath, newPath, false);
    await _cache!.saveSetting(_key, _fileKey, jsonEncode(files!.json));
  });

  Future<void> _loadWorkbook(WeekFiles record, int week) async {
    final path = record.read;
    final mine = aliases.toSet();
    workbook = await _readInWorker(path, mine, week);
    files = record.cloud && record.write == null
        ? WeekFiles(record.read, record.read, true)
        : record;
  }

  Future<bool> saveSettings(
    Set<String> names,
    int limit,
    bool cloud, {
    int? interval,
  }) => run(() async {
    final cache = _cache!;
    if (interval != null && interval != intervalMinutes) {
      if (interval > 0 && account == null) throw const MailFailure('请先绑定企业邮箱');
      await scheduleChannel.invokeMethod<void>('set', interval);
      await cache.saveSetting(_key, 'interval', '$interval');
      intervalMinutes = interval;
    }
    aliases = names;
    characterLimit = limit;
    checkCloud = cloud;
    await cache.saveSetting(_key, 'aliases', jsonEncode(aliases.toList()));
    await cache.saveSetting(_key, 'alias_override', '${names.isNotEmpty}');
    await cache.saveSetting(_key, 'limit', '$limit');
    await cache.saveSetting(_key, 'cloud', '$cloud');
    if (files case final current?) {
      await _loadWorkbook(current, workbook!.week);
    }
  });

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
        await mail.connected((connection) async {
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
        });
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
    final rows = workbook?.rows ?? [];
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
      final useCloud = files!.cloud && source != files!.read;
      final data = changes.toList();
      if (useCloud) {
        final myAliases = aliases.toSet();
        final week = workbook!.week;
        final local = await _readInWorker(source, myAliases, week);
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
      await _writeInWorker(source, outputPath, data);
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

  Future<bool> send() => run(() async {
    final draft = review;
    final recipientPlan = draft?.recipients;
    if (draft == null ||
        recipientPlan == null ||
        draft.origin == null ||
        account == null) {
      throw const MailFailure('请绑定邮箱并同步原始周表邮件后重试');
    }
    final cache = _cache!;
    if (draft.output == null || !await draft.output!.exists()) {
      throw const MailFailure('请重新生成回填表格');
    }
    final oldResult = await cache.sendOutcome(_key, draft.id);
    if (oldResult == 'sent') {
      notice = '这份周表已经发送';
      return;
    }
    if (oldResult == 'pending') throw const MailFailure('上次发送结果未知，请先在邮箱内核对');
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
        body: workbookCoverNote,
        trackingId: draft.id,
        attachment: draft.output!,
        extras: extraFiles,
      );
      await cache.saveSendOutcome(_key, draft.id, 'pending');
      final outgoing = OutgoingMail(account!, _password!);
      try {
        await outgoing.send(mime, [recipientPlan.to, ...cc]);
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
      final copied = await outgoing.appendSent(mime, mail);
      notice = copied ? '邮件已发送，已保存副本到「已发送」' : '邮件已发送，服务器未确认「已发送」副本';
    } finally {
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
  Set<String> aliases, [
  int? week,
]) => Isolate.run(() => WeeklyWorkbook.read(path, aliases, week: week));
Future<void> _writeInWorker(
  String source,
  String output,
  List<RowChange> changes,
) => Isolate.run(() => writePatchedWorkbook(source, output, changes));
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
