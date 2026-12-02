enum BlockState { draft, edited, manual }

enum SplitMode { single, structural, semantic, manual }

class AnswerBlock {
  const AnswerBlock(this.text, {this.origin, this.source});

  final String text;
  final String? origin;
  final String? source;

  BlockState get state => origin == null
      ? BlockState.manual
      : origin == text
      ? BlockState.draft
      : BlockState.edited;

  AnswerBlock edit(String text) =>
      AnswerBlock(text, origin: origin, source: source);
}

List<String> splitAnswer(String text, SplitMode mode) {
  if (mode != SplitMode.structural) return [text];
  final marker = RegExp(
    r'(^|[\s；;。])([1-9]\d*[.、．)]|[①②③④⑤⑥⑦⑧⑨⑩]|[一二三四五六七八九十]+是)\s*',
  );
  final markers = marker.allMatches(text).toList();
  if (markers.length >= 2) {
    return [
      if (text.substring(0, markers.first.start).trim().isNotEmpty)
        text.substring(0, markers.first.start).trim(),
      for (var i = 0; i < markers.length; i++)
        text
            .substring(
              markers[i].end,
              i + 1 < markers.length ? markers[i + 1].start : text.length,
            )
            .trim(),
    ].where((part) => part.isNotEmpty).toList();
  }
  final clauses = text
      .split(RegExp(r'[;；]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  return clauses.length >= 3 ? clauses : [text];
}

int characterCount(Iterable<AnswerBlock> blocks) =>
    blocks.map((block) => block.text).join('\n').runes.length;

String renderAnswer(String heading, List<AnswerBlock> blocks, SplitMode mode) {
  final parts = blocks
      .map((b) => b.text.trim())
      .where((text) => text.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '';
  return [
    if (heading.trim().isNotEmpty) heading.trim(),
    if (mode == SplitMode.single || parts.length == 1)
      parts.join('\n')
    else
      for (final (index, text) in parts.indexed) '${index + 1}. $text',
  ].join('\n');
}
