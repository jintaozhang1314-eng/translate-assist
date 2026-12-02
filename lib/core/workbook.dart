import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:xml/xml.dart';

const sheetEntry = 'xl/worksheets/sheet1.xml';
const stringsEntry = 'xl/sharedStrings.xml';
const maxXmlBytes = 4 * 1024 * 1024;

enum WriteMode { overwrite, append, skip }

class TaskRow {
  const TaskRow(
    this.number,
    this.column,
    this.title,
    this.owners,
    this.progress, {
    this.history = const {},
    this.dateLabel,
    this.completion,
  });

  final int number;
  final String column;
  final String title;
  final List<String> owners;
  final String progress;
  final Map<int, String> history;
  final String? dateLabel;
  final String? completion;

  String get cell => '$column$number';
  WriteMode get defaultMode => progress.trim().isEmpty
      ? WriteMode.overwrite
      : owners.length > 1
      ? WriteMode.append
      : WriteMode.skip;
}

class RowChange {
  const RowChange(this.row, this.mode, this.before, this.after);

  final TaskRow row;
  final WriteMode mode;
  final String before;
  final String after;
}

List<int> administrativeWeeks(String name) {
  final m = RegExp(
    r'第\s*(\d{1,2})(?:\s*[-－—~～至]\s*(\d{1,2}))?\s*周',
  ).firstMatch(name);
  if (m == null) return [];
  final start = int.parse(m[1]!);
  final end = int.parse(m[2] ?? m[1]!);
  if (start < 1 || end > 53 || end < start) return [];
  return [for (int n = start; n <= end; n++) n];
}

class WeeklyWorkbook {
  const WeeklyWorkbook(
    this.week,
    this.rows, {
    this.sheetPath = sheetEntry,
    this.coveredWeeks = const [],
  });
  final String sheetPath;
  final List<int> coveredWeeks;

  final int week;
  final List<TaskRow> rows;

  static WeeklyWorkbook read(String path, Set<String> aliases, {int? week}) {
    final input = InputFileStream(path);
    try {
      final entries = ZipDecoder().decodeStream(input);
      final shared = _readXml(entries, stringsEntry);
      final book = _readXml(entries, 'xl/workbook.xml');
      final rels = _readXml(entries, 'xl/_rels/workbook.xml.rels');
      final names = <String, String>{};
      String? activePath;
      if (book != null && rels != null) {
        final targets = {
          for (final r in XmlDocument.parse(
            rels,
          ).descendantElements.where((r) => r.name.local == 'Relationship'))
            r.getAttribute('Id'): r.getAttribute('Target'),
        };
        final index = XmlDocument.parse(book);
        final view = index.descendantElements
            .where((e) => e.name.local == 'workbookView')
            .firstOrNull;
        final active = int.tryParse(view?.getAttribute('activeTab') ?? '');
        for (final (i, sheet)
            in index.descendantElements
                .where((e) => e.name.local == 'sheet')
                .indexed) {
          final id = sheet.attributes
              .where((a) => a.name.local == 'id')
              .firstOrNull
              ?.value;
          final target = targets[id];
          if (target == null) continue;
          final path = Uri.parse(
            '/xl/workbook.xml',
          ).resolve(target).path.substring(1);
          if (i == active) activePath = path;
          names[path] = sheet.getAttribute('name') ?? '';
        }
      }
      final paths = entries.files
          .where(
            (e) => RegExp(r'^xl/worksheets/sheet\d+\.xml$').hasMatch(e.name),
          )
          .map((e) => e.name)
          .toList();
      final preferred = <String>{
        if (week != null)
          ...names.keys.where(
            (p) => administrativeWeeks(names[p]!).contains(week),
          ),
        ?activePath,
        ...names.keys.toList().reversed,
        ...paths,
      };
      for (final entry in preferred) {
        final sheetWeeks = administrativeWeeks(names[entry] ?? '');
        final data = _readXml(entries, entry);
        if (data == null) continue;
        try {
          final parsed = parse(
            data,
            shared,
            aliases,
            week: week,
            sheetWeeks: sheetWeeks,
            sheetPath: entry,
          );
          return parsed;
        } on FormatException {
          continue;
        }
      }
      throw const FormatException('未找到含负责人、周次和进度列的工作表');
    } finally {
      input.closeSync();
    }
  }

  static WeeklyWorkbook parse(
    String sheet,
    String? sharedStrings,
    Set<String> aliases, {
    int? week,
    List<int> sheetWeeks = const [],
    String sheetPath = sheetEntry,
  }) {
    final strings = sharedStrings == null
        ? <String>[]
        : XmlDocument.parse(sharedStrings).descendantElements
              .where((e) => e.name.local == 'si')
              .map(_inlineText)
              .toList();
    final xml = XmlDocument.parse(sheet);
    final rows = xml.descendantElements.where((e) => e.name.local == 'row');
    final verticalMerges = <String, List<(int, int)>>{};
    for (final cell in xml.descendantElements.where(
      (e) => e.name.local == 'mergeCell',
    )) {
      final match = RegExp(
        r'^([A-Z]+)(\d+):([A-Z]+)(\d+)$',
      ).firstMatch(cell.getAttribute('ref') ?? '');
      if (match != null && match[1] == match[3]) {
        verticalMerges.putIfAbsent(match[1]!, () => []).add((
          int.parse(match[2]!),
          int.parse(match[4]!),
        ));
      }
    }
    final mergedValues = <String, String>{};
    final labels = <String, String>{};
    String? ownerColumn;
    String? taskColumn;
    String? progressColumn;
    String? dateColumn;
    String? statusColumn;
    final historyColumns = <int, String>{};
    int? header;
    final result = <TaskRow>[];
    final normalizedAliases = aliases.map(_normalizeName).toSet();
    for (final row in rows) {
      final rowNo = int.tryParse(row.getAttribute('r') ?? '');
      if (rowNo == null) continue;
      final cells = <String, String>{};
      for (final cell in row.childElements.where((e) => e.name.local == 'c')) {
        final column = RegExp(
          r'^[A-Z]+',
        ).stringMatch(cell.getAttribute('r') ?? '');
        if (column != null) cells[column] = _value(cell, strings);
      }
      for (final entry in verticalMerges.entries) {
        for (final span in entry.value) {
          if (rowNo == span.$1) {
            mergedValues[entry.key] = cells[entry.key] ?? '';
          }
          if (rowNo > span.$1 && rowNo <= span.$2) {
            cells[entry.key] = mergedValues[entry.key] ?? '';
          }
        }
      }
      if (header == null && rowNo <= 15) {
        String? candidateOwner;
        String? candidateTitle;
        String? candidateDate;
        String? candidateStatus;
        final candidateHistory = <int, String>{};
        String? candidateProgress;
        int? candidateWeek;
        for (final entry in cells.entries) {
          final label = entry.value.replaceAll(RegExp(r'\s+'), '');
          if (label.contains('负责人')) candidateOwner = entry.key;
          if (RegExp(r'^(日期|任务日期|下达日期|布置日期|下达时间)$').hasMatch(label)) {
            candidateDate = entry.key;
          }
          if (RegExp(r'^(状态|完成情况|落实状态)$').hasMatch(label)) {
            candidateStatus = entry.key;
          }
          if (RegExp(
            r'任务内容|任务事项|任务名称|工作内容|工作任务|工作要求|工作安排|会议要求|会议内容|会议决定|早会要求|任务描述|事项描述|议定事项|跟进事项|问题描述|落实事项|^内容$|^任务$|^事项$',
          ).hasMatch(label)) {
            candidateTitle ??= entry.key;
          }
          final match = RegExp(r'第?\s*(\d+)\s*周\s*进度').firstMatch(label);
          final rangeWeeks = label.contains('进度')
              ? administrativeWeeks(label)
              : <int>[];
          final explicit = int.tryParse(match?.group(1) ?? '');
          final generic = RegExp(
            r'^(?:本周|当周|工作|落实|任务|本周落实)?进度(?:情况)?$',
          ).hasMatch(label);
          final identified = rangeWeeks.isNotEmpty
              ? rangeWeeks
              : explicit != null
              ? [explicit]
              : generic
              ? sheetWeeks
              : <int>[];
          for (final w in identified.where((w) => w >= 1 && w <= 53)) {
            candidateHistory[w] = entry.key;
          }
        }
        final preferredWeek = week ?? sheetWeeks.lastOrNull;
        if (preferredWeek != null &&
            candidateHistory.containsKey(preferredWeek)) {
          candidateWeek = preferredWeek;
        } else if (week == null && candidateHistory.isNotEmpty) {
          candidateWeek = candidateHistory.keys.last;
        }
        if (candidateWeek != null) {
          candidateProgress = candidateHistory[candidateWeek];
        }
        if (candidateOwner != null && candidateProgress != null) {
          labels.addAll(cells);
          ownerColumn = candidateOwner;
          taskColumn = candidateTitle;
          dateColumn = candidateDate;
          statusColumn = candidateStatus;
          historyColumns.addAll(candidateHistory);
          progressColumn = candidateProgress;
          week = candidateWeek;
          header = rowNo;
        }
        continue;
      }
      if (header == null || rowNo <= header) continue;
      final ownerText = cells[ownerColumn] ?? '';
      final owners = ownerText
          .split(RegExp(r'[、，,；;/／\s]+'))
          .map((name) => name.trim())
          .where((name) => name.isNotEmpty)
          .toList();
      if (!owners.map(_normalizeName).any(normalizedAliases.contains)) continue;
      var title = cells[taskColumn]?.trim() ?? '';
      if (title.isEmpty) {
        final alternatives =
            cells.entries
                .where(
                  (e) =>
                      !{
                        ownerColumn,
                        dateColumn,
                        statusColumn,
                        ...historyColumns.values,
                      }.contains(e.key) &&
                      !RegExp(
                        r'序号|编号|责任|部门|班组|时间|日期|备注|状态|进度|完成率|人员|负责人',
                      ).hasMatch(labels[e.key] ?? '') &&
                      RegExp(
                        r'[\u3400-\u9fffA-Za-z]{2}',
                      ).hasMatch(e.value.trim()),
                )
                .toList()
              ..sort(
                (a, b) =>
                    b.value.trim().length.compareTo(a.value.trim().length),
              );
        title = alternatives.firstOrNull?.value.trim() ?? '';
      }
      result.add(
        TaskRow(
          rowNo,
          progressColumn!,
          title.isEmpty ? '此行未填写任务内容' : title,
          owners,
          cells[progressColumn] ?? '',
          dateLabel: _dateLabel(cells[dateColumn]),
          completion: cells[statusColumn],
          history: {
            for (final previous
                in historyColumns.keys.toList()..sort((a, b) => b.compareTo(a)))
              if (previous != week &&
                  (cells[historyColumns[previous]] ?? '').trim().isNotEmpty)
                previous: cells[historyColumns[previous]]!,
          },
        ),
      );
    }
    if (header == null || week == null) {
      throw const FormatException('前十五行未找到负责人和对应周次的进度表头');
    }
    return WeeklyWorkbook(
      week,
      List.unmodifiable(result),
      sheetPath: sheetPath,
      coveredWeeks: {week, ...sheetWeeks}.toList()..sort(),
    );
  }
}

List<RowChange> planChanges(
  List<TaskRow> rows,
  String author,
  String answer,
  Map<int, WriteMode> overrides,
) => [
  for (final row in rows)
    RowChange(
      row,
      overrides[row.number] ?? row.defaultMode,
      row.progress,
      switch (overrides[row.number] ?? row.defaultMode) {
        WriteMode.skip => row.progress,
        WriteMode.overwrite => answer,
        WriteMode.append => '${row.progress}\n【$author】\n$answer',
      },
    ),
];

String patchWorksheet(String sheet, Iterable<RowChange> changes) {
  final pending = {
    for (final change in changes)
      if (change.mode != WriteMode.skip) change.row.number: change,
  };
  final rowPattern = RegExp(r'<row\b([^>]*?)(?:/>|>([\s\S]*?)</row\s*>)');
  final cellPattern = RegExp(r'<c\b([^>]*?)(?:/>|>([\s\S]*?)</c\s*>)');
  final patched = sheet.replaceAllMapped(rowPattern, (match) {
    var rowAttributes = match.group(1)!;
    final rowNo = int.tryParse(_attribute(rowAttributes, 'r') ?? '');
    final change = pending.remove(rowNo);
    if (change == null) return match[0]!;
    var content = match.group(2) ?? '';
    final cellAddress = change.row.cell;
    final cells = cellPattern.allMatches(content).toList();
    final existing = cells.where(
      (c) => _attribute(c.group(1)!, 'r') == cellAddress,
    );
    final cell = existing.firstOrNull;
    final attributes = _removeAttribute(
      cell?.group(1) ?? ' r="$cellAddress"',
      't',
    );
    final escaped = _escape(change.after);
    final replacement =
        '<c$attributes t="inlineStr"><is>'
        '<t xml:space="preserve">$escaped</t></is></c>';
    if (cell != null) {
      content = content.replaceRange(cell.start, cell.end, replacement);
    } else {
      final next = cells.where((c) {
        final address = _attribute(c.group(1)!, 'r');
        return address != null &&
            _columnIndex(address) > _columnIndex(cellAddress);
      }).firstOrNull;
      final offset = next?.start ?? cells.lastOrNull?.end ?? 0;
      content = content.replaceRange(offset, offset, replacement);
    }

    final lines = change.after
        .split('\n')
        .fold<int>(
          0,
          (sum, line) => sum + max(1, (line.runes.length / 35).ceil()),
        );
    if (lines > 4) {
      final height =
          double.tryParse(_attribute(rowAttributes, 'ht') ?? '') ?? 0;
      rowAttributes = _removeAttribute(
        _removeAttribute(rowAttributes, 'ht'),
        'customHeight',
      );
      rowAttributes +=
          ' ht="${max(height, min(409, lines * 18))}" customHeight="1"';
    }
    return '<row$rowAttributes>$content</row>';
  });
  if (pending.isNotEmpty) throw const FormatException('工作表缺少要写入的行');
  XmlDocument.parse(patched);
  return patched;
}

void writePatchedWorkbook(
  String source,
  String target,
  List<RowChange> changes, [
  String sheetPath = sheetEntry,
]) {
  if (File(source).absolute.path == File(target).absolute.path) {
    throw ArgumentError('请选择新的输出文件');
  }
  if (File(target).existsSync()) throw StateError('输出文件已存在');
  final input = InputFileStream(source);
  final staging = File('$target.part');
  try {
    final archive = ZipDecoder().decodeStream(input);
    final sheet = _readXml(archive, sheetPath);
    if (sheet == null) throw const FormatException('找不到工作表 sheet1.xml');
    final patched = patchWorksheet(sheet, changes);
    final output = OutputFileStream(staging.path);
    try {
      final encoder = ZipEncoder()..startEncode(output);
      for (final entry in archive) {
        final data = entry.name == sheetPath
            ? (ArchiveFile.bytes(entry.name, utf8.encode(patched))
                ..mode = entry.mode
                ..lastModTime = entry.lastModTime)
            : entry;
        encoder.add(data, autoClose: false);
      }
      encoder.endEncode(comment: archive.comment);
    } finally {
      output.closeSync();
    }
    staging.renameSync(target);
  } finally {
    input.closeSync();
    if (staging.existsSync()) staging.deleteSync();
  }
}

String? _readXml(Archive archive, String path) {
  final entry = archive.find(path);
  if (entry == null || !entry.isFile) return null;
  if (entry.size > maxXmlBytes) throw const FormatException('工作表文本超出处理上限');
  return utf8.decode(entry.content);
}

String _inlineText(XmlElement element) => element.descendantElements
    .where((e) => e.name.local == 't')
    .where((e) => e.parentElement?.name.local != 'rPh')
    .map((e) => e.innerText)
    .join();

String _value(XmlElement cell, List<String> strings) {
  if (cell.getAttribute('t') == 'inlineStr') return _inlineText(cell);
  final value =
      cell.childElements
          .where((e) => e.name.local == 'v')
          .firstOrNull
          ?.innerText ??
      '';
  if (cell.getAttribute('t') != 's') return value;
  final index = int.tryParse(value);
  return index == null || index < 0 || index >= strings.length
      ? ''
      : strings[index];
}

String _normalizeName(String name) => name.trim().toLowerCase();

String? _attribute(String source, String name) => RegExp(
  '(?:^|\\s)$name\\s*=\\s*(["\'])(.*?)\\1',
).firstMatch(source)?.group(2);

String _removeAttribute(String source, String name) =>
    source.replaceAll(RegExp('\\s+$name\\s*=\\s*(["\']).*?\\1'), '');

int _columnIndex(String address) {
  var index = 0;
  for (final code in address.codeUnits.takeWhile(
    (code) => code >= 65 && code <= 90,
  )) {
    index = index * 26 + code - 64;
  }
  return index;
}

String _escape(String value) {
  if (value.runes.any(
    (c) =>
        (c < 0x20 && c != 9 && c != 10 && c != 13) ||
        c == 0xfffe ||
        c == 0xffff,
  )) {
    throw const FormatException('答复含有 Excel 不支持的控制字符');
  }
  return value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('\n', '&#10;');
}

String? _dateLabel(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  final excelDay = double.tryParse(value);
  if (excelDay != null && excelDay >= 20000 && excelDay < 80000) {
    final date = DateTime.utc(
      1899,
      12,
      30,
    ).add(Duration(days: excelDay.toInt()));
    return '${date.year}.${date.month.toString().padLeft(2, '0')}.${date.day.toString().padLeft(2, '0')}';
  }
  return value.trim();
}
