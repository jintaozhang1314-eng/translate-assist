import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:xml/xml.dart';

const materialExtensions = {'txt', 'csv', 'md', 'docx', 'xlsx', 'pptx'};
String materialExtension(String name) => name.split('.').last.toLowerCase();

String extractMaterialText(String path, String name) {
  final ext = materialExtension(name);
  if (const {'txt', 'csv', 'md'}.contains(ext)) {
    final input = File(path).openSync();
    try {
      return utf8.decode(input.readSync(512 * 1024), allowMalformed: true);
    } finally {
      input.closeSync();
    }
  }
  if (!materialExtensions.contains(ext)) return '';
  final input = InputFileStream(path);
  try {
    final archive = ZipDecoder().decodeStream(input);
    final buffer = StringBuffer();
    var remaining = 8 * 1024 * 1024;
    List<String> strings = [];
    Iterable<XmlElement> elements(XmlNode node, String tag) =>
        node.descendantElements.where((e) => e.name.local == tag);
    XmlDocument? read(ArchiveFile entry) {
      if (entry.size > remaining || entry.size > 4 * 1024 * 1024) return null;
      remaining -= entry.size;
      return XmlDocument.parse(utf8.decode(entry.content));
    }

    final shared = archive.find('xl/sharedStrings.xml');
    if (ext == 'xlsx' && shared != null) {
      final xml = read(shared);
      if (xml != null) {
        strings = elements(
          xml,
          'si',
        ).map((e) => elements(e, 't').map((t) => t.innerText).join()).toList();
      }
    }
    for (final entry in archive) {
      if (buffer.length > 512 * 1024) break;
      if (entry.name != 'word/document.xml' &&
          !RegExp(
            r'^ppt/slides/slide\d+\.xml$|^xl/worksheets/sheet\d+\.xml$',
          ).hasMatch(entry.name)) {
        continue;
      }
      final xml = read(entry);
      if (xml == null) continue;
      if (ext == 'xlsx') {
        for (final row in elements(xml, 'row')) {
          final values = <String>[];
          for (final cell in elements(row, 'c')) {
            final value = elements(cell, 'v').firstOrNull?.innerText ?? '';
            final index = int.tryParse(value);
            values.add(switch (cell.getAttribute('t')) {
              's' =>
                index != null && index >= 0 && index < strings.length
                    ? strings[index]
                    : '',
              'inlineStr' => elements(cell, 't').map((e) => e.innerText).join(),
              _ => value,
            });
          }
          buffer.writeln(values.where((v) => v.isNotEmpty).join(' '));
          if (buffer.length > 512 * 1024) break;
        }
      } else {
        for (final para in elements(xml, 'p')) {
          buffer.writeln(elements(para, 't').map((e) => e.innerText).join());
          if (buffer.length > 512 * 1024) break;
        }
      }
    }
    return buffer.toString();
  } finally {
    input.closeSync();
  }
}
