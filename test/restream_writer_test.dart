import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weekly_task_assist/core/workbook.dart';

import 'workbook_fixture.dart';

void main() {
  test('批量回填保留大嵌入条目和工作表外文件', () {
    final folder = Directory.systemTemp.createTempSync('weekly-zip-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final source = '${folder.path}/source.xlsx';
    final target = '${folder.path}/target.xlsx';
    const embedding = 'xl/embeddings/oleObject1.bin';
    final random = Random(48);
    final data = Uint8List.fromList(
      List.generate(2 * 1024 * 1024, (_) => random.nextInt(256)),
    );
    final input = Archive()
      ..add(ArchiveFile.bytes(sheetEntry, utf8.encode(sampleSheet)))
      ..add(ArchiveFile.bytes(stringsEntry, utf8.encode(sampleStrings)))
      ..add(ArchiveFile.bytes(embedding, data));
    File(source).writeAsBytesSync(ZipEncoder().encodeBytes(input));
    final book = WeeklyWorkbook.read(source, {'张锦涛'});
    final changes = planChanges(book.rows, '张锦涛', '进度已核对', {
      42: WriteMode.overwrite,
    });
    writePatchedWorkbook(source, target, changes);
    final workbook = WeeklyWorkbook.read(target, {'张锦涛'});
    expect(workbook.rows[1].progress, '进度已核对');
    expect(workbook.rows[2].progress, '进度已核对');
    expect(workbook.rows[3].progress, '进度已核对');
    final stream = InputFileStream(target);
    try {
      final contents = ZipDecoder().decodeStream(stream);
      expect(contents.find(embedding)!.content, orderedEquals(data));
      expect(utf8.decode(contents.find(stringsEntry)!.content), sampleStrings);
    } finally {
      stream.closeSync();
    }
    expect(WeeklyWorkbook.read(source, {'张锦涛'}).rows[1].progress, isEmpty);
  });
}
