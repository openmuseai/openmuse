// Keep the canonical renderer shared by local DSH and remote DSH carriers.
// Remote task journals predating timestamp support use 0 for unknown time;
// presenting that sentinel as 1970 invents a user-visible timestamp.
import {createHash} from 'node:crypto'
import {mkdtemp,readFile,writeFile,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join,resolve,dirname} from 'node:path'
import {fileURLToPath} from 'node:url'
import {execFileSync} from 'node:child_process'
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..'),vendor=join(root,'third_party/dsh')
const integrity='sha512-1rsCHGvWNLaO6B6t1fJa8Qsov0OvJC6bnhpyK2NmDCaLu9uzb4dC4DxCH3OzmJwJkEByHrb3j3l9kbpaV+dTCw=='
const url='https://registry.npmjs.org/@deepseek-ai/dsh-client-ui-chat/-/dsh-client-ui-chat-0.2.0-rc.2.tgz'
const temp=await mkdtemp(join(tmpdir(),'muse-dsh-chat-'))
try{
 const response=await fetch(url,{redirect:'error'});if(!response.ok)throw Error('UPSTREAM_UNAVAILABLE')
 const bytes=Buffer.from(await response.arrayBuffer())
 if('sha512-'+createHash('sha512').update(bytes).digest('base64')!==integrity)throw Error('UPSTREAM_INTEGRITY_MISMATCH')
 const archive=join(temp,'upstream.tgz');await writeFile(archive,bytes);execFileSync('tar',['-xzf',archive,'-C',temp])
 const pkg=join(temp,'package'),sourcePath=join(pkg,'lib/client.js'),source=await readFile(sourcePath,'utf8')
 const from='const clockEl = time === void 0 ? null :',to='const clockEl = time === void 0 || time === 0 ? null :'
 if(source.split(from).length!==2)throw Error('PINNED_CLOCK_SOURCE_CHANGED')
 const patched=source.replace(from,to),manifest=JSON.parse(await readFile(join(pkg,'package.json'),'utf8'))
 if(manifest.version!=='0.2.0-rc.2'||manifest.license!=='MIT')throw Error('UPSTREAM_IDENTITY_MISMATCH')
 manifest.version='0.2.0-rc.2-openmuse.1';await writeFile(sourcePath,patched);await writeFile(join(pkg,'package.json'),JSON.stringify(manifest,null,2)+'\n')
 const pack=JSON.parse(execFileSync('npm',['pack','--json','--ignore-scripts','--pack-destination',join(vendor,'tarballs')],{cwd:pkg,encoding:'utf8'}))[0]
 const sha=b=>createHash('sha256').update(b).digest('hex')
 await writeFile(join(vendor,'patches/chat-unknown-timestamp.json'),JSON.stringify({schema:'openmuse.vendor-patch/2',upstream:'@deepseek-ai/dsh-client-ui-chat@0.2.0-rc.2',repository:manifest.repository,license:manifest.license,upstreamIntegrity:integrity,sourceClientSha256:sha(source),patchedClientSha256:sha(patched),patches:[[from,to]],file:pack.filename,sha256:sha(await readFile(join(vendor,'tarballs',pack.filename))),reason:'Unknown remote-journal event time is absent, never the Unix epoch; known native DSH timestamps are unchanged.'},null,2)+'\n')
 console.log(pack.filename)
}finally{await rm(temp,{recursive:true,force:true})}
