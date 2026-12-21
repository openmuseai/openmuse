import {build} from 'esbuild'
import {resolve, join, dirname} from 'node:path'
import {fileURLToPath, pathToFileURL} from 'node:url'
import {readFile, writeFile, mkdir, readdir} from 'node:fs/promises'
import {createHash} from 'node:crypto'
const repo=resolve(dirname(fileURLToPath(import.meta.url)),'../..')
const closure=resolve(process.env.OPENMUSE_DSH_CLOSURE||join(repo,'target/dsh-closure'))
const modules=join(closure,'node_modules'), output=join(repo,'packages/openmuse_remote_agent_frontend/assets')
const hash=bytes=>createHash('sha256').update(bytes).digest('hex')
const sourceLock=await readFile(join(repo,'third_party/dsh/package-lock.json'))
if(hash(await readFile(join(closure,'package-lock.json')))!==hash(sourceLock)) throw Error('DSH closure lock differs; rebuild scripts/build_dsh_closure.py first')
const {bootInjections,orderByModuleGraph}=await import(pathToFileURL(join(modules,'@deepseek-ai/dsh-client-modules/lib/index.js')))
const entries=new Map(), provenance=[],licenses=[]
async function visit(id){
  if(entries.has(id))return
  const pkg=join(modules,id),p=JSON.parse(await readFile(join(pkg,'package.json'),'utf8')),c=p.dsh?.client
  if(!c||!/^0\.2\.0-rc\.2(?:-openmuse\.\d+)?$/.test(p.version)||p.license!=='MIT')throw Error('Unexpected DSH client package: '+id)
  let file=p.exports['./client'];if(typeof file!=='string')file=file.default
  const js=await readFile(join(pkg,file),'utf8'),rev=hash(js)
  entries.set(id,{id,url:'./bootstrap.js?rev='+rev,rev,inject:c.inject,external:c.external,immediately:c.immediately,js})
  provenance.push({id,version:p.version,license:p.license,clientSha256:rev})
  licenses.push(id+'@'+p.version+'\n'+await readFile(join(pkg,'LICENSE'),'utf8'))
  for(const child of [...(c.inject??[]),...(c.external??[]).map(n=>n.replace(/\/client$/,''))])await visit(child)
}
for(const name of ['dsh-client-modules','dsh-client-ui-chat','dsh-client-ui-conversation','dsh-client-ui-theme','dsh-client-ui-tool','dsh-client-ui-deliverables'])await visit('@deepseek-ai/'+name)
const customId='openmuse-cloud-carrier'
entries.set(customId,{id:customId,url:'./bootstrap.js?rev=carrier',rev:'carrier',inject:['@deepseek-ai/dsh-client-ui-conversation','@deepseek-ai/dsh-client-ui-workspace','@deepseek-ai/dsh-client-ui-theme'],js:`window.__ModuleLoader__.load({id:${JSON.stringify(customId)},factory:()=>({inject:['connection','sessions','uiWorkspace','conversation','locale','theme','sidebarRightTabs','sidebarRight','slots'],apply:ctx=>window.__OpenMuseCloudCarrier(ctx)})});`})
const rows=orderByModuleGraph([...entries.values()]),revision=hash(rows.map(r=>r.rev).join(''))
const graph={rev:revision,entries:rows.map(({js,...r})=>r),batches:[{phase:'bootstrap',url:'./bootstrap.js?rev='+revision,rev:revision,entries:rows.map(r=>r.id)}]}
const queue=bootInjections(graph).filter(r=>r.kind==='script').map(r=>r.text).join('\n')
// Use Connection's public composition API. The physical carrier's loopback
// address is not ownership of the remote Host. This logical location is used
// only for trust classification; it is never a network destination.
const connectionComposition=`(()=>{
const register=window.__ModuleLoader__.load.bind(window.__ModuleLoader__);
window.__ModuleLoader__.load=registration=>{
 if(registration.id==='@deepseek-ai/dsh-client-connection'){
  const factory=registration.factory;
  registration={...registration,factory:require=>{
   const api=factory(require);
   if(typeof api.installConnection!=='function')throw Error('DSH_CONNECTION_COMPOSITION_UNAVAILABLE');
   return {...api,apply:ctx=>api.installConnection(ctx,{transport:window.__DSH_TRANSPORT__,location:{hostname:'remote-agent.invalid'}})};
  }};
 }
 register(registration);
};
})();`
await mkdir(output,{recursive:true})
await writeFile(join(output,'bootstrap.js'),queue+';\n'+connectionComposition+';\n'+rows.map(r=>r.js).join('\n')+'\nwindow.__DSH_BOOT__='+JSON.stringify(graph)+';\n')
const bundle=await build({metafile:true,entryPoints:[join(repo,'web/dsh-pane/src/remote-entry.js')],outfile:join(output,'entry.js'),bundle:true,minify:true,format:'esm',target:'es2022',define:{'process.env.CORDIS_SHARED':'undefined','process.versions.node':'"0.0.0"','process.execArgv':'[]'},alias:{'node:module':join(repo,'web/dsh-pane/src/node-module-stub.js')},loader:{'.woff2':'dataurl','.woff':'dataurl','.ttf':'dataurl'},legalComments:'eof'})
// esbuild may emit literal trailing tabs in multiline character tables.
// Escape them in the generated source before computing the artifact hashes.
const entryPath=join(output,'entry.js')
const source=await readFile(entryPath,'utf8')
await writeFile(entryPath,source.replace(/\t(?=\n)/g,'\\t'))
const kernelPackages = new Map()
for (const input of Object.keys(bundle.metafile.inputs)) {
  if (!input.includes('node_modules/')) continue
  let dir = dirname(resolve(input))
  while (dir !== dirname(dir)) {
    try {
      const p = JSON.parse(await readFile(join(dir, 'package.json'), 'utf8'))
      if (p.name && !kernelPackages.has(p.name)) {
        const files = (await readdir(dir)).filter(n => /^(?:licen[cs]e|copying|notice|ofl)(?:[.-]|$)/i.test(n))
        if (!files.length) throw Error('BUNDLED_LICENSE_MISSING: '+p.name)
        for (const name of files) licenses.push(p.name+'@'+p.version+' / '+name+'\n'+await readFile(join(dir,name),'utf8'))
        kernelPackages.set(p.name,{id:p.name,version:p.version,license:p.license})
      }
      break
    } catch (error) { if (error.code !== 'ENOENT') throw error }
    dir = dirname(dir)
  }
}
const sourceInputs = {}
for (const name of ['web/dsh-pane/build-remote.mjs','web/dsh-pane/package-lock.json','web/dsh-pane/src/remote-entry.js','web/dsh-pane/src/cloud-carrier.js','web/dsh-pane/src/cloud-transport.js','web/dsh-pane/src/node-module-stub.js']) sourceInputs[name]=hash(await readFile(join(repo,name)))
const entryHash=hash(await readFile(join(output,'entry.js'))),cssHash=hash(await readFile(join(output,'entry.css'))),bootstrapHash=hash(await readFile(join(output,'bootstrap.js')))
await writeFile(join(output,'index.html'),`<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'"><title>DSH</title><link rel="icon" href="data:,"><link rel="stylesheet" href="./entry.css?v=${cssHash}"><script src="./bootstrap.js?v=${bootstrapHash}"></script></head><body style="margin:0;height:100vh"><div id="root" style="height:100%"></div><script type="module" src="./entry.js?v=${entryHash}"></script></body></html>`)
await writeFile(join(output,'LICENSES.txt'),licenses.join('\n\n'))
const artifacts={};for(const name of ['bootstrap.js','entry.js','entry.css','index.html','LICENSES.txt'])artifacts[name]=hash(await readFile(join(output,name)))
await writeFile(join(output,'provenance.json'),JSON.stringify({schema:'openmuse.dsh-frontend/1',dshVersion:'0.2.0-rc.2',lockSha256:hash(sourceLock),packages:provenance,kernelPackages:[...kernelPackages.values()],sourceInputs,artifacts},null,2)+'\n')
console.log(JSON.stringify({dshVersion:'0.2.0-rc.2',packages:provenance.length,artifacts}))
