// Integration entry only. Production apps never read this fixture's query
// parameters or use its account credentials/navigation controls.
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';
import 'package:openmuse_remote_agent_frontend/openmuse_remote_agent_frontend.dart';
import 'support/harness_report_stub.dart'
    if (dart.library.js_interop) 'support/harness_report_web.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _Harness());
}

class _Harness extends StatefulWidget {
  const _Harness();
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late RemoteAgentController controller;
  late final SemanticsHandle _semantics;
  bool visible = true, signedOut = false, dark = false, chinese = false;
  String account = 'alice';
  @override
  void initState() {
    super.initState();
    _semantics = SemanticsBinding.instance.ensureSemantics();
    _create();
  }

  void _create() {
    const configured = String.fromEnvironment('TEST_GATEWAY');
    final gateway = configured.isEmpty
        ? Uri.base.queryParameters['gateway']
        : configured;
    if (gateway == null) throw StateError('TEST_GATEWAY_REQUIRED');
    final origin = Uri.parse(gateway);
    if (origin.scheme != 'http' || origin.host != '127.0.0.1')
      throw StateError('LOOPBACK_FIXTURE_REQUIRED');
    final identity = account;
    controller = RemoteAgentController(
      endpoint: RemoteAgentEndpoint(
        origin,
        ({bool forceRefresh = false}) async =>
            'fixture-account-$identity-000000000000',
      ),
    );
    controller.addListener(_changed);
    controller.draft.addListener(_report);
    controller.load();
  }

  void _report() => publishHarnessState({
    'account': account,
    'task': controller.selectedTask,
    'workspace': controller.selectedWorkspace,
    'context': '${controller.selectedWorkspace}/${controller.viewGeneration}',
    'draft': controller.draft.text,
    'loading': controller.loading,
    'running': controller.running,
    'status': controller.status,
  });
  void _changed() {
    _report();
    if (mounted) setState(() {});
  }

  void _disposeController() {
    controller.removeListener(_changed);
    controller.draft.removeListener(_report);
    controller.dispose();
  }

  void _task(bool first) {
    final tasks = controller.tasks;
    if (tasks.isNotEmpty)
      controller.selectTask(first ? tasks.first : tasks.last);
  }

  @override
  void dispose() {
    _disposeController();
    _semantics.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    locale: Locale(chinese ? 'zh' : 'en'),
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
    home: Scaffold(
      body: Column(
        children: [
          Wrap(
            children: [
              TextButton(
                onPressed: () => _task(true),
                child: const Text('Task A'),
              ),
              TextButton(
                onPressed: () => _task(false),
                child: const Text('Task B'),
              ),
              TextButton(
                onPressed: () => setState(() => visible = !visible),
                child: const Text('Toggle page'),
              ),
              TextButton(
                onPressed: () => setState(() => dark = !dark),
                child: const Text('Toggle theme'),
              ),
              TextButton(
                onPressed: () => setState(() => chinese = !chinese),
                child: const Text('Toggle language'),
              ),
              TextButton(
                onPressed: () {
                  _disposeController();
                  setState(() {
                    account = account == 'alice' ? 'bob' : 'alice';
                    _create();
                  });
                },
                child: const Text('Switch account'),
              ),
              TextButton(
                onPressed: () => setState(() => signedOut = true),
                child: const Text('Sign out'),
              ),
            ],
          ),
          Expanded(
            child: signedOut
                ? const Center(child: Text('Signed out'))
                : Stack(
                    children: [
                      if (!visible)
                        const Center(child: Text('Another workspace')),
                      Positioned.fill(
                        child: TickerMode(
                          enabled: visible,
                          child: Offstage(
                            offstage: !visible,
                            child: RemoteAgentDshConversation(
                              controller: controller,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    ),
  );
}
