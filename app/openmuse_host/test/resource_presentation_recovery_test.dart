import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_host/src/host/workspace_controller.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'resource_session_ownership_test.dart' as fixture;
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('workspace presentation follows fresh recovery while its notification subscription stays removable on the original handle', () async {
    final base = fixture.session([]), next = fixture.session([]);
    final record = ResourceRecord.fromJson({...base.record.toJson(), 'readOnly': true});
    final root = ResourceEditorSession(opened:OpenedResource(reference:record.reference(),content:ResourceContent(record,[],sourceOffline:true)),
      allowEditing:false,requestedEditing:true,commitContent:base.commitContent,onOpened:(_){},onChanged:(_){});
    base.dispose();
    final binding = WorkspaceResourceSession(session:root,builder:(_)=>const SizedBox(),confirmClose:()async=>false);
    var changes = 0;
    void changed() { changes++; }
    binding.changes.addListener(changed);
    root.configureSourceRecovery(reload:()async=>next,builder:(_,_)=>const SizedBox());
    next.reportPresentationReady();
    expect(await root.recoverOriginalSource(),isTrue);
    expect(binding.session,same(next));expect(binding.changes,same(root));expect(root.allowEditing,isFalse);
    expect(changes,greaterThan(0));
    binding.changes.removeListener(changed);final previous = changes;
    next.markDirty(true);expect(changes,previous);
    root.dispose();await next.released;
  });
}
