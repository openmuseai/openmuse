import 'dart:convert';
import 'dart:io';
import 'package:muse_content_store/io.dart';
import 'package:muse_original_sync/muse_original_sync.dart';

Future<void> main(List<String> args) async {
  final saved = (await FileSnapshotStore(File(args.single)).read())!;
  final restored = OriginalSyncJournalState.fromJson(
    (saved['syncJournal'] as Map).cast<String, Object?>(),
  );
  // Probe input is synthetic. This helper is not part of the product or logs
  // credentials; production recovery/export needs a separate explicit UI flow.
  stdout.writeln(
    jsonEncode({
      'docState': saved['docState'],
      'syncJournal': restored.toJson(),
    }),
  );
}
