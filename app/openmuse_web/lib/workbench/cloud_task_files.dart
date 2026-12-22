import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:genoffice_pptx_flutter/genoffice_pptx_flutter.dart';
import 'package:openmuse_i18n/openmuse_i18n.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'task_save_stub.dart' if (dart.library.js_interop) 'task_save_web.dart';

// The startup font only covers UI translations. Share one same-origin load
// across slide previews, but allow retry after a transient network failure.
const _documentFamily = 'OpenMuse Document Han';
Future<void>? _documentFont;

Future<void> _loadDocumentFont() async {
  try {
    final loader = FontLoader(_documentFamily)
      ..addFont(rootBundle.load('assets/fonts/NotoSansCJKsc-Regular.otf'));
    await loader.load();
  } catch (_) {
    _documentFont = null;
    rethrow;
  }
}

Future<void> saveTaskFile(
  BuildContext context,
  RemoteAgentController agent,
  TaskArtifact file,
) async {
  final generation = agent.viewContext;
  bool current() =>
      context.mounted &&
      agent.mounted &&
      agent.viewContext == generation &&
      agent.selectedTask == file.task &&
      agent.selectedWorkspace == file.workspace;
  try {
    final saved = await pickAndSave(
      file,
      () => agent.downloadArtifact(file),
      current,
    );
    if (!context.mounted || !current() || saved == null) return;
    final strings = stringsOf(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? strings.resourcecenterSaved()
              : strings.commonBrowserDownload(),
        ),
      ),
    );
  } catch (_) {
    if (context.mounted && current()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(stringsOf(context).commonFileDownloadFailed())),
      );
    }
  }
}

Future<void> showTaskFile(
  BuildContext context,
  RemoteAgentController agent,
  TaskArtifact file,
) async {
  final generation = agent.viewContext;
  final slides = file.name.toLowerCase().endsWith('.pptx');
  final document = file.name.toLowerCase().endsWith('.docx');
  if (!slides && !document) return saveTaskFile(context, agent, file);
  final Future<Widget> preview = slides
      ? (
          agent.downloadArtifact(file),
          _documentFont ??= _loadDocumentFont(),
        ).wait.then(
          (result) => DefaultTextStyle.merge(
            style: const TextStyle(fontFamilyFallback: [_documentFamily]),
            child: GenOfficePptxViewer(
              bytes: result.$1.bytes,
              title: file.name,
            ),
          ),
        )
      : agent
            .preview(file.ref)
            .then(
              (data) => SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: SelectableText(
                  ((data['preview'] as Map?)?['text'] ??
                          (data['paragraphs'] as List?)?.join('\n\n') ??
                          data['text'] ??
                          '')
                      .toString(),
                ),
              ),
            );
  var saving = false;
  await showDialog<void>(
    context: context,
    builder: (dialog) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 1080,
        height: 720,
        child: ListenableBuilder(
          listenable: agent,
          builder: (context, _) {
            if (agent.viewContext != generation ||
                agent.selectedTask != file.task) {
              return Center(
                child: CloseButton(onPressed: () => Navigator.pop(dialog)),
              );
            }
            final strings = stringsOf(context);
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 8,
                    horizontal: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      StatefulBuilder(
                        builder: (context, update) => TextButton.icon(
                          onPressed: saving
                              ? null
                              : () async {
                                  update(() => saving = true);
                                  try {
                                    await saveTaskFile(context, agent, file);
                                  } finally {
                                    if (context.mounted) {
                                      update(() => saving = false);
                                    }
                                  }
                                },
                          icon: const Icon(Icons.download_outlined),
                          label: Text(strings.commonDownload()),
                        ),
                      ),
                      CloseButton(onPressed: () => Navigator.pop(dialog)),
                    ],
                  ),
                ),
                Expanded(
                  child: FutureBuilder<Widget>(
                    future: preview,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Center(
                          child: Text(strings.resourcecenterFailed()),
                        );
                      }
                      return snapshot.data ??
                          const Center(child: CircularProgressIndicator());
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
