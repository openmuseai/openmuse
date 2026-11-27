import 'dart:io';

import 'package:duskmoon_highlight/tree_sitter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_file_viewer_flutter/src/syntax.dart';

void main() {
  test('real Mobile workspace entry keeps syntax highlighting', () async {
    final source = File(
      '../../app/openmuse_mobile/lib/main.dart',
    ).readAsStringSync();
    await TreeSitterRuntime.ensureInitialized(languages: {'dart'});
    final session = TreeSitterSession(language: 'dart');
    try {
      final captures = session.parse(source).captures;
      debugPrint(
        'Workspace syntax: ${source.length} UTF-16 units, ${captures.length} captures',
      );
    } finally {
      session.dispose();
    }
    final ranges = await highlightViewerCode(source, 'dart');
    expect(ranges, isNotNull);
    expect(ranges, isNotEmpty);
    expect(ranges!.any((r) => r.capture.startsWith('string')), true);
    expect(
      ranges.any(
        (r) =>
            r.from < 20 &&
            r.capture.startsWith('keyword') &&
            source.substring(r.from, r.to) == 'import',
      ),
      true,
    );
    expect(
      viewerSyntaxLines(
        source,
        ranges,
        Brightness.light,
      ).map((line) => TextSpan(children: line).toPlainText()).join('\n'),
      source,
    );
  });

  test(
    'dense code beyond the former capture cap retains colors and text',
    () async {
      final source = List.generate(
        2000,
        (i) => "final item$i = {'key': '你好🙂', 'value': $i};",
      ).join('\n');
      expect(source.length, lessThan(maxHighlightCodeUnits));
      final ranges = await highlightViewerCode(source, 'dart');
      expect(ranges, isNotNull);
      expect(ranges, isNotEmpty);
      expect(ranges!.any((r) => r.capture.startsWith('keyword')), true);
      expect(ranges.any((r) => r.capture.startsWith('string')), true);
      expect(
        viewerSyntaxLines(
          source,
          ranges,
          Brightness.light,
        ).map((line) => TextSpan(children: line).toPlainText()).join('\n'),
        source,
      );
    },
  );
}
