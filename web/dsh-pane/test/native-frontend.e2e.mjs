import http from 'node:http'
import {once} from 'node:events'
import {readFile,writeFile,mkdir,mkdtemp,access} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join,resolve,dirname,extname,sep} from 'node:path'
import {fileURLToPath} from 'node:url'
import assert from 'node:assert/strict'
import {chromium} from 'playwright-core'
import {startGatewayFixture} from './support/gateway-fixture.mjs'
const here=dirname(fileURLToPath(import.meta.url)),root=resolve(here,'../../../')
const site=join(here,'../test_app/build/web'),out=process.env.OPENMUSE_TEST_ARTIFACTS||await mkdtemp(join(tmpdir(),'muse-dsh-e2e-'))
await mkdir(out,{recursive:true})
const baseHref=(await readFile(join(site,'index.html'),'utf8')).match(/<base href="([^"]+)"/)?.[1]
if(!baseHref?.startsWith('/')||!baseHref.endsWith('/')||baseHref.includes('..'))throw Error('FIXTURE_BASE_HREF_INVALID')
const mime={'.js':'text/javascript','.mjs':'text/javascript','.css':'text/css','.html':'text/html','.json':'application/json','.wasm':'application/wasm','.woff2':'font/woff2','.ttf':'font/ttf','.otf':'font/otf','.png':'image/png','.svg':'image/svg+xml'}
const staticServer=http.createServer(async(req,res)=>{
  const pathname=decodeURIComponent(new URL(req.url,'http://fixture').pathname)
  if(!pathname.startsWith(baseHref)){res.writeHead(404).end();return}
  const relative=pathname.slice(baseHref.length)
  const file=resolve(site,relative||'index.html')
  if(!file.startsWith(site+sep)){res.writeHead(403).end();return}
  try{res.setHeader('content-type',mime[extname(file)]||'application/octet-stream');res.end(await readFile(file))}catch{res.writeHead(404).end()}
})
staticServer.listen(0,'127.0.0.1');await once(staticServer,'listening')
const origin=`http://127.0.0.1:${staticServer.address().port}`,fixture=await startGatewayFixture(origin)
const candidates=[process.env.OPENMUSE_TEST_CHROME,process.env.CHROME_EXECUTABLE,'/Applications/Google Chrome.app/Contents/MacOS/Google Chrome','/usr/bin/google-chrome','/usr/bin/chromium'].filter(Boolean)
let executablePath
for(const candidate of candidates){try{await access(candidate);executablePath=candidate;break}catch{}}
if(!executablePath)throw Error('CHROME_EXECUTABLE_REQUIRED')
const browser=await chromium.launch({executablePath,headless:true})
const consoleErrors=[],pageErrors=[],checks=[],expectedRetirementErrors=[]
let retiring=false
const result={scope:'Real gateway + Flutter controller + native DSH frontend; loopback account, model, provider and shared-resource substitutes. Not a production/real sandbox or store acceptance.',browser:browser.version(),checks,consoleErrors,pageErrors,expectedRetirementErrors}
let page
try{
 page=await browser.newPage({viewport:{width:1280,height:900},timezoneId:'Asia/Shanghai'})
 page.on('console',m=>{if(m.type()!=='error')return;const error={text:m.text(),location:m.location()};
  if(retiring&&m.text().includes('404')&&m.location().url.startsWith(fixture.origin+'/api/openmuse/remote-agent/v1/leases/')&&/\/events\?after=\d+$/.test(m.location().url))expectedRetirementErrors.push(error);
  else consoleErrors.push(error)
 })
 page.on('pageerror',e=>pageErrors.push(e.stack))
 const state=()=>page.evaluate(()=>JSON.parse(window.openMuseCloudTestState||'{}'))
 const wait=async predicate=>{for(let i=0;i<100;i++){if(await predicate())return;await page.waitForTimeout(100)}throw Error('CONDITION_TIMEOUT')}
 await page.goto(origin+baseHref+'?gateway='+encodeURIComponent(fixture.origin))
 await wait(async()=>{const s=await state();return s.context&&!s.loading})
 const frame=page.frameLocator('iframe[title="DSH"]'),editor=frame.locator('[contenteditable="true"]')
 await editor.waitFor({timeout:30000})
 assert.equal(await frame.locator('body').getByText('1970', {exact:false}).count(),0)
 checks.push('native frontend mounted through the real Flutter Web carrier')

 if(process.env.OPENMUSE_TRACE_CARRIER)await frame.locator('body').evaluate(()=>{
 const rpc=window.__DSH_TRANSPORT__.rpc,call=rpc.call.bind(rpc),open=rpc.open.bind(rpc);window.carrierDiagnostic=[];
 rpc.call=async(...args)=>{const result=await call(...args);if(args[1]==='session/prompt')window.carrierDiagnostic.push({request:args[2],result});return result};
 rpc.open=async function*(...args){for await(const value of open(...args)){if(args[1]==='session/follow')window.carrierDiagnostic.push({follow:value});yield value}};
 });

 await page.getByRole('button',{name:'Task B',exact:true}).click();await page.waitForTimeout(300);
 await page.getByRole('button',{name:'Task A',exact:true}).click();await page.waitForTimeout(300);

 await editor.fill('Preserve declined draft')
 await editor.press('Enter')
 await page.getByRole('button',{name:'Cancel',exact:true}).click()
 await wait(async()=>(await state()).draft==='Preserve declined draft')
 assert.equal(fixture.metrics.allocations,0);assert.equal(fixture.metrics.prompts.length,0)
 await wait(async()=>(await editor.innerText()).includes('Preserve declined draft'))
 checks.push('denied consent sends no model prompt or lease allocation and preserves draft')
 await editor.press('Enter')
 await page.getByRole('button',{name:'Allow and send',exact:true}).click()
 await frame.getByText('Native response 1',{exact:true}).waitFor({timeout:15000})
 assert.equal(fixture.metrics.allocations,1);assert.equal(fixture.metrics.prompts.length,1)
 await wait(async()=>(await state()).running===false)
 await wait(async()=>await frame.locator('[data-chat-flow-key]').getByText('Preserve declined draft',{exact:true}).count()===1)
 checks.push('native composer sends once through the authenticated gateway, renders SDK response without duplicate echo')
 // Native deliverable card routes the exact recorded resource back to Host.
 await frame.getByRole('button',{name:'Preview Document.docx in sidebar',exact:true}).click()
 await page.getByRole('button',{name:'Close',exact:true}).waitFor({timeout:10000})
 await page.screenshot({path:join(out,'resource-preview.png')})
 await page.getByRole('button',{name:'Close',exact:true}).click()
 assert.equal(fixture.metrics.previewCalls,1)
 checks.push('native artifact card opens the authorized task resource via Host preview')

 await editor.fill('Hold fixture turn');await editor.press('Enter')
 await wait(async()=>(await state()).running===true)
 retiring=true
 await frame.getByRole('button',{name:'Stop generating',exact:true}).click()
 await wait(async()=>(await state()).running===false&&fixture.metrics.deletions===1)
 await wait(async()=>await frame.getByText('Stopped',{exact:true}).count()>0)
 checks.push('native stop releases the runtime and shows a durable interrupted turn')
 await editor.fill('Task A native draft')
 await wait(async()=>(await state()).draft==='Task A native draft')
 const before=await state(),beforePrompts=fixture.metrics.prompts.length
 // Even a valid nonce cannot authorize a message from the parent rather than
 // the exact child frame WindowProxy.
 await page.evaluate(context=>{
  const iframe=document.querySelector('iframe[title="DSH"]'),nonce=new URL(iframe.src).hash.slice(1)
  window.postMessage(JSON.stringify({channel:'openmuse.dsh.frontend/v1',nonce,kind:'request',id:999,method:'send',input:{context,text:'forged'}}),location.origin)
 },before.context)
 await page.waitForTimeout(100);assert.equal(fixture.metrics.prompts.length,beforePrompts)
 assert.equal((await state()).draft,'Task A native draft')
 checks.push('forged source with a valid nonce cannot invoke the semantic bridge')
 await page.getByRole('button',{name:'Task B',exact:true}).click()
 await wait(async()=>(await state()).context!==before.context)
 await wait(async()=>!(await editor.innerText()).includes('Task A native draft'))
 assert.equal(await frame.getByText('Native response 1',{exact:true}).count(),0)
 await editor.fill('Task B native draft')
 await page.getByRole('button',{name:'Task A',exact:true}).click()
 await wait(async()=>(await editor.innerText()).includes('Task A native draft'))
 assert.equal(fixture.metrics.prompts.length,beforePrompts)
 checks.push('task switching isolates transcripts and restores unsent native drafts without sending')
 await page.getByRole('button',{name:'Toggle theme',exact:true}).click()
 await frame.locator('body[data-ds-dark-theme]').waitFor()
 await page.locator('iframe[title="DSH"]').screenshot({path:join(out,'native-web-dark.png')})
 await page.getByRole('button',{name:'Toggle theme',exact:true}).click()
 await page.getByRole('button',{name:'Toggle language',exact:true}).click()
 await frame.getByRole('button',{name:/发送/}).waitFor()
 await page.locator('iframe[title="DSH"]').screenshot({path:join(out,'native-web-zh.png')})
 checks.push('same native components follow Host light/dark and Chinese/English preferences')
 await page.setViewportSize({width:900,height:760})
 await editor.waitFor()
 assert.equal(await frame.locator('html').evaluate(e=>e.scrollWidth<=e.clientWidth),true)
 await page.locator('iframe[title="DSH"]').screenshot({path:join(out,'native-web-narrow.png')})
 await page.setViewportSize({width:1280,height:900})
 checks.push('native composer and transcript fit a narrower Desktop/Web window without horizontal overflow')

 await page.getByRole('button',{name:'Toggle language',exact:true}).click()
 retiring=true;fixture.retireLeases();await wait(async()=>fixture.metrics.deletions===1)
 await page.waitForTimeout(500)
 await page.getByRole('button',{name:'Toggle page',exact:true}).click()
 await page.waitForTimeout(300)
 const hiddenReads=fixture.metrics.taskReads
 await page.waitForTimeout(5500)
 assert.equal(fixture.metrics.taskReads,hiddenReads)
 await page.getByRole('button',{name:'Toggle page',exact:true}).click()
 await wait(async()=>fixture.metrics.taskReads>hiddenReads)
 await wait(async()=>(await editor.innerText()).includes('Task A native draft'))
 checks.push('retained native page stops task polling while hidden and catches up on return with draft intact')
 const foreign=await fixture.request('bob','/tasks/'+fixture.taskA.id)
 assert.equal(foreign.status,404);await foreign.body?.cancel()
 await page.getByRole('button',{name:'Switch account',exact:true}).click()
 await wait(async()=>{const s=await state();return s.account==='bob'&&!s.loading})
 await page.waitForTimeout(500)
 assert.equal(await frame.getByText('Native response 1',{exact:true}).count(),0)
 assert.equal((await state()).draft,'')
 assert.equal(fixture.metrics.prompts.length,beforePrompts)
 checks.push('account replacement tears down old UI, denies foreign task access, and clears old drafts')
 await page.getByRole('button',{name:'Sign out',exact:true}).click()
 await page.getByText('Signed out',{exact:true}).waitFor()
 assert.equal(await page.locator('iframe[title="DSH"]').count(),0)
 assert.equal(fixture.metrics.deletions,1,'view teardown must not cancel accepted work')
 checks.push('unmount releases the native carrier without cancelling server work')
 assert.deepEqual(pageErrors,[])
 assert.deepEqual(consoleErrors,[])
 result.passed=true
}catch(error){result.passed=false;result.failure=error.stack;
 try {result.diagnostic=await page.frameLocator('iframe[title="DSH"]').locator('body').evaluate(()=>({frames:window.carrierDiagnostic,body:document.body.innerText}));await page.screenshot({path:join(out,'failure.png')})}catch{}
 throw error}
finally{
 result.metrics=fixture.metrics
 result.sourceArtifacts=JSON.parse(await readFile(join(root,'packages/openmuse_remote_agent_frontend/assets/provenance.json'),'utf8'))
 await writeFile(join(out,'result.json'),JSON.stringify(result,null,2))
 await browser.close();await fixture.close();staticServer.closeAllConnections();staticServer.close()
 console.log(JSON.stringify({passed:result.passed,checks:checks.length,artifacts:out,failure:result.failure}))
}
