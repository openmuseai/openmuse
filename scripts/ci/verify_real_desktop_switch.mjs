// Verifies fixed real-client evidence; this does not replay GUI interactions.
import {readFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {resolve,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'../..');
const base=resolve(root,'docs/evidence/1.0.4/2026-12-02-real-desktop-cloud-switch');
const data=JSON.parse(await readFile(resolve(base,'receipt.json'),'utf8'));
function check(value,message){if(!value)throw Error(message);}
for(const item of data.files){const file=resolve(root,item.path);check(file.startsWith(root+'/'),'Unsafe path');check(createHash('sha256').update(await readFile(file)).digest('hex')===item.sha256,'Changed evidence/source: '+item.path);}
for(const client of ['web','mobile']){
 const result=data.clients[client];check(result.realDesktop&&result.locationDrafts&&result.taskDrafts&&result.workspaceRestored,'Missing real '+client+' switching evidence');
 for(const location of ['desktop','cloud']){const task=result.continuation[location];check(task.accepted&&task.runningWhenAway&&task.completed&&task.sameTask,'Missing continued '+client+' '+location+' task');}
}
check(data.webRequestAudit.captured>0&&data.webRequestAudit.navigationCancellationRequests===0,'Missing request audit');
check(data.clients.web.subjectHash!==data.clients.mobile.subjectHash,'QA users must differ');
check(data.tests.every(t=>t.exitCode===0),'A required check failed');
console.log(JSON.stringify({passed:true,scope:'fixed real Desktop/Mobile/Web switch evidence and source integrity',guiReplayed:false,formalRelease:false,filesVerified:data.files.length}));
