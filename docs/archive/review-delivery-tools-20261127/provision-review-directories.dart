import 'dart:io';
import 'dart:convert';
import 'package:muse_resource_center_io/muse_resource_center_io.dart';
import 'package:muse_resource_center/muse_resource_center.dart';
Future<void> main() async {
 final index=File('/Users/mac/Library/Application Support/com.openmuseai.office.ciqa/resource-center/2f6611648a3e48b39f50769c4e114377ca4288aa161d68212635595377eccaa3/mount-a074eeb2b4ddf070ac53627f2167fb04d212cc2e6e1a0f7cafd6f99eafa8f4b1.json');
 final state=jsonDecode(await index.readAsString()) as Map;
 final provider=await FileTreeResourceProvider.open(root:Directory(state['root']),index:FileResourceStateStore(index),scope:state['scope'],workspace:'openmuse.local.default',deviceRef:'desktop.0dad13ff2cc2bb43ad40106d9697eac0dd53451f',deviceLabel:'Review QA Desktop',workspaceLabel:'Workspace',mountLabel:'openmuse-io',generation:()=>1);
 final access=ResourceAccess(scope:state['scope'],audience:'review-test-provisioning',generation:1,expiresAtMs:DateTime.now().millisecondsSinceEpoch+60000,operations:{ResourceOperation.read,ResourceOperation.describe});
 final page=await provider.list('root',access);
 final bindings=[for(final e in page.entries) if(e.isDirectory && ['Muse-Client','Muse-Repository-Review'].contains(e.name)) {'sourceKey':provider.source.key,'nodeRef':e.nodeRef,'repositoryId':e.name=='Muse-Client'?'openmuse':'repository-review'}];
 final folder=Directory('/Users/mac/Library/Application Support/com.openmuseai.office.ciqa/OpenMuse/remote-mcp-apps');
 final profile=File('${folder.path}/apps.json'),apps=jsonDecode(await profile.readAsString()) as List;
 final app=apps.singleWhere((a)=>a['id']=='io.openmuse.repository-review') as Map;
 app['hostCapabilities']=[...(app['hostCapabilities'] as List? ?? []).where((c)=>c!='directories.read'),'directories.read'];app['hostDirectorySources']=[provider.source.key];app['hostRepositoryBindings']=bindings;
 await profile.writeAsString(const JsonEncoder.withIndent('  ').convert(apps));
 print(jsonEncode({'sourceKeys':1,'existingRepositoryBindings':bindings.length,'pathsExposedToApp':false}));
}
