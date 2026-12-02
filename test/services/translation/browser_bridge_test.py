"""One real-DOM fixture for the bundled script; not a mobile WebView verdict.

Run: python3 test/services/translation/browser_bridge_test.py
Uses an installed Chrome in a disposable profile and a loopback-only fixture.
"""
import http.server
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = (ROOT / 'assets/nodelane_reader.js').read_text(encoding='utf-8').replace(
    '__NODELANE_CONFIG__', '{token:"fixture"}')
FIXTURE = r'''
<html><body style="margin:0"><pre id="result">pending</pre>
<script>
const windows = [], actions = [], reading = [], textChanges = [];
window.flutter_inappwebview = {callHandler: async (name, value) => { if (value.reading) reading.push(value.reading); else if (value.action) actions.push(value); else if (value.textChanged) textChanges.push(value.textChanged); else windows.push(value); return true; }};
</script><script>__SCRIPT__</script><script>
const assert = (value, text) => { if (!value) throw Error(text); };
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const call = (operation, args) => window.__nodelaneReader.call('fixture', operation, args);
const rejects = async (run, code) => {
  let error; try { await run(); } catch (value) { error=value; }
  assert(error?.message===code, 'expected '+code+', got '+error?.message);
};
const readInput = async item => {
  const meta=await call('inputBegin',item), chunks=[]; let offset=0;
  while(offset<meta.size) {
    const data=await call('inputChunk',{id:item.id,offset}), length=atob(data).length;
    assert(length<=128*1024,'oversized bridge chunk'); chunks.push({data,offset}); offset+=length;
  }
  await call('inputEnd',{});
  return {meta,chunks};
};
__PAINT_FIXTURE__
(async () => {
  const canvas = document.createElement('canvas'); canvas.width=512; canvas.height=768;
  const pixels = canvas.getContext('2d').createImageData(512,768);
  let seed=7;
  for(let at=0;at<pixels.data.length;at++) { seed=(seed*1664525+1013904223)>>>0; pixels.data[at]=at%4===3?255:seed>>>24; }
  canvas.getContext('2d').putImageData(pixels,0,0);
  const blob = await new Promise(resolve => canvas.toBlob(resolve,'image/jpeg',.9));
  const url = URL.createObjectURL(blob);
  const img = document.createElement('img'); img.src=url; img.style='display:block;width:256px;height:384px';
  document.body.append(img); await img.decode();
  for(let i=0;i<5;i++) { const el=img.cloneNode(); document.body.append(el); }
  await call('state',{active:true,translated:true}); await wait(250);
  const item=windows.at(-1).items[0];
  assert(item.kind==='pixels' && item.url==='', 'Blob should use the shared pixel transport');
  assert(await call('validate',item),'current source cannot be validated');
  assert(windows.at(-1).items.length<=4,'unbounded discovery');
  const neighbour=img.nextElementSibling;
  document.body.insertBefore(neighbour,img); await wait(250);
  const reordered=windows.at(-1).items.find(value=>value.id===item.id);
  assert(reordered?.revision===item.revision && !('slot' in reordered),'DOM order became translation identity');
  document.body.insertBefore(img,neighbour); await wait(250);
  let rejected=false; try { await window.__nodelaneReader.call('stale','state',{}); } catch { rejected=true; }
  assert(rejected,'stale document token accepted');
  const live=await readInput(item);
  assert(atob(live.chunks[0].data).slice(1,4)==='PNG','Blob input must consistently use decoded PNG pixels');
  URL.revokeObjectURL(url);
  await rejects(async () => { try { await fetch(url); } catch (_) { throw Error('revoked'); } },'revoked');
  // Gecko extension pixel buffers can expose bytes while disallowing subarray's species constructor.
  const species=Object.getOwnPropertyDescriptor(Uint8Array.prototype,'constructor');
  const modern=Object.getOwnPropertyDescriptor(Uint8Array.prototype,'toBase64');
  let meta,chunks;
  try {
    Object.defineProperty(Uint8Array.prototype,'constructor',{configurable:true,get(){throw Error('foreign constructor');}});
    Object.defineProperty(Uint8Array.prototype,'toBase64',{configurable:true,value:undefined});
    ({meta,chunks}=await readInput(item));
  } finally {
    Object.defineProperty(Uint8Array.prototype,'constructor',species);
    if(modern)Object.defineProperty(Uint8Array.prototype,'toBase64',modern);else delete Uint8Array.prototype.toBase64;
  }
  assert(JSON.stringify(live)===JSON.stringify({meta,chunks}),'revocation changed the input bytes');
  assert(chunks.length>1,'fixture must cross chunk boundaries');
  const toBlob=HTMLCanvasElement.prototype.toBlob;
  let temporary;
  for (const encode of [function(){throw new DOMException('tainted','SecurityError');},function(done){done(null);}]) {
    HTMLCanvasElement.prototype.toBlob=function(done){temporary=this;encode.call(this,done);};
    await rejects(()=>call('inputBegin',item),'SOURCE_MISSING');
    assert(temporary.width===0 && temporary.height===0,'failed capture retained canvas pixels');
  }
  HTMLCanvasElement.prototype.toBlob=toBlob;
  assert((await readInput(item)).meta.size===meta.size,'failed capture blocked retry');
  await call('resultBegin',{...item,size:33*1024*1024});
  await call('resultAbort',{});
  let finish;
  HTMLCanvasElement.prototype.toBlob=function(done){temporary=this;finish=()=>done(blob);};
  const pending=call('inputBegin',item);
  await rejects(()=>call('inputBegin',item),'RESOURCE_LIMIT');
  await call('state',{active:false,translated:false});
  await call('state',{active:true,translated:true});
  finish(); await rejects(()=>pending,'BRIDGE_INVALID');
  assert(temporary.width===0 && temporary.height===0,'cancelled capture retained canvas pixels');
  HTMLCanvasElement.prototype.toBlob=toBlob;
  assert((await readInput(item)).meta.size===meta.size,'cancelled capture blocked next input');
  const original=img.src, top=img.getBoundingClientRect().top, before=scrollY;
  await call('resultBegin',{...item,size:meta.size});
  for(const chunk of chunks) await call('resultChunk',{id:item.id,...chunk});
  await call('resultEnd',{id:item.id});
  assert(img.style.content.startsWith('url('),'image replacement missing');
  const readyUrl=img.style.content;
  for(let i=0;i<3;i++) {
    await call('state',{active:true,translated:false});
    assert(!img.style.content,'switch to original waited for a transfer');
    await call('state',{active:true,translated:true});
    assert(img.style.content===readyUrl && scrollY===before,'switch reloaded a warm result or moved the viewport');
  }
  assert(JSON.stringify(await readInput(item))===JSON.stringify({meta,chunks}),'translation replacement contaminated original pixels');
  assert(img.src===original && img.getBoundingClientRect().top===top && scrollY===before,'source or reading anchor mutated');
  const theme={surface:'#1e242c',ink:'#f0f3f8',line:'#353e4a',accent:'#006eff',error:'#ff8888',inset:8,gap:8,padding:12,radius:24,tap:44,fontSize:13,reduceMotion:true};
  // A cosmetic filter can hide high-z-index inline overlays on the page.
  const filter=document.createElement('style'); filter.textContent='[style*="z-index:"] { display:none !important }';
  document.head.append(filter);
  const failed={...item,label:'翻译失败\n连接失败，请重试',detail:'连接失败，请重试',issue:true,working:false,action:'retry',actionLabel:'重试',actionSemanticLabel:'重试此图片'};
  await call('state',{active:true,translated:true,theme,items:[failed]});
  let badge=document.querySelector('[data-nodelane-overlay="status"]');
  assert(badge,'image status missing');
  assert(badge.getBoundingClientRect().height>0,'page filter hid the per-image status');
  assert(badge.shadowRoot.querySelector('[role=status]').innerText.includes('连接失败，请重试'),'touch users cannot see the failure reason');
  assert(badge.style.getPropertyValue('--surface')===theme.surface,'native theme tokens missing');
  assert(Math.abs(badge.getBoundingClientRect().left-img.getBoundingClientRect().left-8)<1,'badge not on image top-left');
  assert(img.src===original && img.getBoundingClientRect().top===top && scrollY===before,'status changed reading position');
  let button=badge.shadowRoot.querySelector('button');
  assert(button.getAttribute('aria-label')==='重试此图片','localized image action missing');
  await call('state',{active:true,translated:true,theme,items:[{...failed,label:'Translation failed',actionLabel:'Retry',actionSemanticLabel:'Retry this image'}]});
  assert(button.textContent==='Retry' && button.getAttribute('aria-label')==='Retry this image','locale switch did not update visible and accessible actions');
  button.click(); button.click(); await wait(1);
  assert(actions.length===1 && actions[0].id===item.id && actions[0].action==='retry','single image retry duplicated or misrouted');
  await call('state',{active:true,translated:true,theme,items:[{...failed,label:'额度不足',detail:'',action:'upgrade',actionLabel:'升级'}]});
  assert(badge.shadowRoot.querySelector('[role=status]').innerText==='额度不足' && button.textContent==='升级','quota badge added a generic failure');
  const hit=button.getBoundingClientRect();
  assert(badge.shadowRoot.elementFromPoint(hit.x+hit.width/2,hit.y+hit.height/2)===button,'visible image action is not tappable');
  button.click(); await wait(1);
  assert(actions.length===1,'a scripted click opened the external pricing page');
  const verify={...failed,label:'状态待确认',action:'verify',actionLabel:'核实'};
  await call('state',{active:true,translated:false,items:[verify]});
  assert(!badge.isConnected && !img.style.content && scrollY===before,'original mode kept the badge or changed position');
  button.click(); await wait(1);
  assert(actions.length===1,'detached original-mode action fired');
  await call('state',{active:true,translated:true,items:[verify]});
  badge=document.querySelector('[data-nodelane-overlay="status"]'); button=badge.shadowRoot.querySelector('button');
  button.click(); await wait(1);
  assert(actions.at(-1).action==='verify','unknown result creates retry instead of verifying');
  await call('state',{active:true,translated:true,items:[{...failed,label:'正在翻译',working:true,action:null,actionLabel:'',retainResult:false}]});
  assert(!img.style.content && badge.getBoundingClientRect().height>0 && badge.shadowRoot.querySelector('[role=status]').innerText==='正在翻译','working status hidden on the original image');
  assert(button.hidden && button.disabled,'running translation allows resubmission');
  filter.remove();
  for (const label of ['已翻译','无可译文字']) {
    await call('state',{active:true,translated:true,items:[{...failed,label,visible:false,menu:true,action:null,actionLabel:''}]});
    assert(!document.querySelector('[data-nodelane-overlay="status"]'),'completed image has corner controls');
    img.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true})); await wait(1);
    assert(actions.at(-1).action==='menu' && actions.at(-1).id===item.id,'long-press menu directly regenerated or targeted a different image');
    await wait(810);
  }
  const beforeHold=actions.length;
  img.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true,button:0,isPrimary:true,pointerId:1,clientX:20,clientY:20}));
  assert(await call('imageMenuClaimed',{}),'native link menu stole a translated image press');
  img.dispatchEvent(new PointerEvent('pointermove',{bubbles:true,pointerId:1,clientX:20,clientY:60}));
  await wait(580);
  assert(actions.length===beforeHold,'scroll gesture opened image menu');
  img.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true,button:0,isPrimary:true,pointerId:1,clientX:20,clientY:20}));
  await wait(580);
  assert(actions.length===beforeHold+1 && actions.at(-1).action==='menu','stationary long press did not open menu');
  img.dispatchEvent(new PointerEvent('pointerup',{bubbles:true,pointerId:1}));
  await call('state',{active:true,translated:true,items:[{...failed,label:'无可译文字',visible:false,menu:false,action:null}]});
  assert(!document.querySelector('[data-nodelane-overlay="status"]'),'empty image controls leaked');
  assert(!img.style.getPropertyValue('-webkit-touch-callout'),'image callout style not restored');
  const saved=await call('anchor',{});
  scrollTo(0,800); await call('restore',saved); await wait(1000);
  assert(Math.abs(scrollY-before)<2,'cold tab anchor restoration failed');
  await call('state',{active:true,translated:false});
  assert(!img.style.content,'original toggle failed');
  HTMLCanvasElement.prototype.toBlob=function(done){temporary=this;finish=()=>done(blob);};
  const replaced=call('inputBegin',item);
  img.src=URL.createObjectURL(blob); await img.decode();
  finish(); await rejects(()=>replaced,'SOURCE_CHANGED');
  assert(temporary.width===0 && temporary.height===0,'replaced capture retained canvas pixels');
  HTMLCanvasElement.prototype.toBlob=toBlob;
  rejected=false; try { await call('resultBegin',{...item,size:meta.size}); } catch { rejected=true; }
  assert(rejected,'stale element revision accepted');
  await call('state',{active:true,translated:true,items:[failed]});
  assert(!document.querySelector('[data-nodelane-overlay="status"]'),'stale image status survived replacement');
  await call('state',{active:false,translated:true});
  const count=windows.length; dispatchEvent(new Event('scroll')); await wait(250);
  assert(windows.length===count,'hidden page submitted work');
  assert(!document.querySelector('[data-nodelane-overlay]'),'hidden display leaked');
  // No minimum size, DOM-index cutoff, CSS-mode exclusion or data/canvas opt-in.
  for (const image of document.querySelectorAll('img,canvas')) image.remove();
  for (let i=0;i<520;i++) {
    const hidden=document.createElement('img'); hidden.style.display='none'; document.body.append(hidden);
  }
  const tiny=document.createElement('canvas'); tiny.width=9; tiny.height=7;
  tiny.getContext('2d').fillRect(0,0,9,7);
  const dataImage=new Image(); dataImage.src=tiny.toDataURL();
  dataImage.style='display:block;width:24px;height:30px;object-fit:cover;transform:rotate(15deg)';
  document.body.append(dataImage); await dataImage.decode(); scrollTo(0,0);
  await call('state',{active:true,translated:true}); await wait(250);
  const dataItem=windows.at(-1).items.find(value=>value.kind==='pixels');
  assert(dataItem && dataItem.url==='' && dataItem.revision.length<20,'small data image beyond 512 elements was not compactly discovered');
  const rectOf=HTMLImageElement.prototype.getBoundingClientRect;
  let queries=0;
  HTMLImageElement.prototype.getBoundingClientRect=function(){queries++;return rectOf.call(this);};
  const reports=windows.length; dispatchEvent(new Event('scroll')); await wait(250); await call('anchor',{});
  delete HTMLImageElement.prototype.getBoundingClientRect;
  assert(windows.length>reports && queries>0 && queries<20,'scroll/anchor measured distant or hidden images');
  const dataInput=await readInput(dataItem), rect=dataImage.getBoundingClientRect();
  await call('resultBegin',{...dataItem,size:dataInput.meta.size});
  for(const chunk of dataInput.chunks) await call('resultChunk',{id:dataItem.id,...chunk});
  await call('resultEnd',{id:dataItem.id});
  const displayed=dataImage.getBoundingClientRect();
  assert(dataImage.style.content && Math.abs(rect.width-displayed.width)<.1 && Math.abs(rect.height-displayed.height)<.1,'CSS transform/cover geometry changed');
  assert(dataImage.src===tiny.toDataURL(),'data image source changed');
  const decode=HTMLImageElement.prototype.decode;
  let decoded;
  HTMLImageElement.prototype.decode=function(){return new Promise(yes=>{decoded=()=>decode.call(this).then(yes);});};
  async function startResult() {
    await call('resultBegin',{...dataItem,size:dataInput.meta.size});
    for(const chunk of dataInput.chunks) await call('resultChunk',{id:dataItem.id,...chunk});
    return {end:call('resultEnd',dataItem)};
  }
  try {
    const warm=dataImage.style.content;
    const first=await startResult();
    assert(dataImage.style.content===warm,'old paint removed before replacement decoded');
    await call('state',{active:true,translated:false});
    decoded(); await first.end;
    assert(!dataImage.style.content,'late decode overrode original selection');
    await call('state',{active:true,translated:true});
    assert(dataImage.style.content && dataImage.style.content!==warm,'finished hidden result did not become immediately available');
    const replaced=await startResult();
    await call('state',{active:true,translated:false,scope:2});
    await call('state',{active:true,translated:true,scope:2});
    decoded(); await rejects(()=>replaced.end,'SOURCE_CHANGED');
    await rejects(()=>call('resultBegin',{...dataItem,size:1}),'SOURCE_CHANGED');
    assert(!dataImage.style.content,'cached result crossed accounts');
  } finally { HTMLImageElement.prototype.decode=decode; }
  await call('resultBegin',{...dataItem,scope:2,size:3});
  await call('resultChunk',{id:dataItem.id,offset:0,data:'YWJj'});
  await rejects(()=>call('resultEnd',dataItem),'INVALID_RESULT');
  assert(!dataImage.style.content,'failed decode replaced the original image');
  await call('state',{active:true,translated:false});
  assert(!dataImage.style.content && dataImage.style.objectFit==='cover' && dataImage.style.transform==='rotate(15deg)','original CSS not restored');
  dataImage.remove();
  tiny.style='display:block;width:24px;height:30px;transform:rotate(10deg)'; document.body.append(tiny);
  await call('state',{active:true,translated:true}); await wait(300);
  const canvasItem=windows.at(-1).items.find(value=>value.kind==='pixels');
  assert(canvasItem,'readable small/uniform canvas required an opt-in');
  const canvasInput=await readInput(canvasItem), pixelsBefore=tiny.toDataURL();
  await call('resultBegin',{...canvasItem,size:canvasInput.meta.size});
  for(const chunk of canvasInput.chunks) await call('resultChunk',{id:canvasItem.id,...chunk});
  await call('resultEnd',{id:canvasItem.id});
  const preview=tiny.nextElementSibling;
  assert(preview?.dataset.nodelaneOverlay==='translation' && getComputedStyle(preview).transform===getComputedStyle(tiny).transform,'canvas replacement lost its transform');
  assert(tiny.toDataURL()===pixelsBefore,'canvas pixels changed by translation');
  tiny.getContext('2d').fillStyle='red'; tiny.getContext('2d').fillRect(0,0,9,7);
  await wait(800);
  assert(!preview.isConnected,'redrawn canvas still shows the previous translation');
  const changedCanvas=windows.at(-1).items.find(value=>value.id===canvasItem.id);
  assert(changedCanvas.revision!==canvasItem.revision,'same-size canvas repaint retained old identity');
  await rejects(()=>call('validate',canvasItem),'SOURCE_CHANGED');
  await rejects(()=>call('resultBegin',{...canvasItem,size:canvasInput.meta.size}),'SOURCE_CHANGED');
  await call('state',{active:false,translated:false});
  assert(!document.querySelector('[data-nodelane-overlay]'),'canvas display leaked on pause');
  const panel=document.createElement('canvas');
  panel.style='display:block;width:100%;height:200vh'; document.body.append(panel);
  const link=document.createElement('a'); link.href='/gallery/2'; link.textContent='Next';
  document.body.append(link); scrollTo(0,0);
  await call('state',{active:false,reading:true}); await wait(260);
  assert(reading.at(-1).chapter===false,'a gallery with a generic next link was called a chapter');
  document.title='Episode 7';
  panel.style='display:block;width:24px;height:24px'; await wait(250);
  assert(!reading.at(-1).chapter,'a chapter title and an icon are not a comic page');
  panel.style='display:block;width:min(40vw,70vh);height:80vh'; await wait(250);
  assert(panel.getBoundingClientRect().width<innerWidth/2 && reading.at(-1).chapter,
    'a height-fitted canvas in a landscape spread was not recognized');
  panel.style='display:block;width:100%;height:200vh';
  panel.dataset.pageNumber='7'; link.href='/read/2'; link.textContent='Next chapter'; await wait(260);
  assert(reading.at(-1).chapter && !reading.at(-1).nextChapter,'next chapter offered before the chapter end');
  scrollTo(0,document.documentElement.scrollHeight); await wait(260);
  assert(reading.at(-1).nextChapter===link.href,'chapter end without reliable next link');
  const other=link.cloneNode(true);other.href='/read/3';document.body.append(other);await wait(260);
  assert(reading.at(-1).nextChapter===null,'ambiguous chapter target suggested');
  other.remove();link.href='https://external.example/read/2';await wait(260);
  assert(reading.at(-1).nextChapter===null,'cross-site chapter target suggested');
  scrollTo(0,panel.offsetTop+innerHeight*.4);await wait(200);
  const clip=await call('anchor',{});
  assert(clip.page===7 && clip.fraction>0 && clip.fraction<1,'clip lacks image position');
  panel.before(tiny.cloneNode());panel.style.height='300vh';scrollTo(0,0);
  await call('restore',clip);await wait(250);
  const reopened=await call('anchor',{});
  assert(reopened.page===7 && Math.abs(reopened.fraction-clip.fraction)<.01,'reflow changed the clipped image position');
  const strip=document.createElement('div');
  strip.style='position:fixed;inset:0;overflow:auto;display:flex';
  document.body.replaceChildren(document.querySelector('#result'),strip);
  for(let i=1;i<=3;i++){
    const img=document.createElement('canvas');img.dataset.pageNumber=i;
    img.style='flex:none;width:100vw;height:160vh';strip.append(img);
  }
  document.body.append(link);link.href='/read/2';link.style='position:fixed;bottom:0';
  strip.scrollTo(innerWidth,innerHeight/3);await wait(260);
  assert(reading.at(-1).chapter && !reading.at(-1).nextChapter,'horizontal chapter offered next before the last panel');
  const horizontal=await call('anchor',{});assert(horizontal.page===2,'horizontal clip chose an offscreen panel');
  strip.scrollTo(0,0);await call('restore',horizontal);await wait(260);
  assert(Math.abs(strip.scrollLeft-innerWidth)<2 && Math.abs(strip.scrollTop-innerHeight/3)<2,'inner scroller lost image position');
  await checkTextTranslation();
  await preparePaintFixture();
  document.getElementById('result').textContent='NODELANE_BRIDGE_PASS';
})().catch(error => document.getElementById('result').textContent='NODELANE_BRIDGE_FAIL: '+error.message);
</script></body></html>
'''.replace('__SCRIPT__', SCRIPT).replace('__PAINT_FIXTURE__',
    Path(__file__).with_name('browser_paint_fixture.js').read_text(encoding='utf-8') +
    Path(__file__).with_name('browser_text_fixture.js').read_text(encoding='utf-8'))


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = FIXTURE.encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


if __name__ == '__main__':
    chrome = os.environ.get('CHROME_BINARY') or shutil.which('chromium') or (
        str(Path(os.environ.get('PROGRAMFILES', 'C:/Program Files')) / 'Google/Chrome/Application/chrome.exe')
        if os.name == 'nt' else '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with tempfile.TemporaryDirectory(prefix='nodelane-dom-') as profile:
            browser = subprocess.Popen([chrome, '--headless', '--disable-gpu', '--no-first-run',
                '--no-default-browser-check', '--no-proxy-server', f'--user-data-dir={profile}',
                '--remote-debugging-port=0', 'about:blank'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                port_file = Path(profile) / 'DevToolsActivePort'
                for _ in range(100):
                    if port_file.exists(): break
                    time.sleep(.1)
                port = port_file.read_text().splitlines()[0]
                node = os.environ.get('NODE_BINARY') or shutil.which('node') or '/Users/wy/.local/opt/node/bin/node'
                probe = r'''
const endpoint=process.argv[1], url=process.argv[2];
const tab=await (await fetch(endpoint+'/json/new?'+encodeURIComponent(url),{method:'PUT'})).json();
const ws=new WebSocket(tab.webSocketDebuggerUrl), pending=new Map(); let seq=0;
ws.onmessage=event=>{const value=JSON.parse(event.data);if(value.id){pending.get(value.id)?.(value);pending.delete(value.id);}};
await new Promise((resolve,reject)=>{ws.onopen=resolve;ws.onerror=reject;});
const send=(method,params)=>new Promise(resolve=>{const id=++seq;pending.set(id,resolve);ws.send(JSON.stringify({id,method,params}));});
let status='pending';
for(let attempt=0;attempt<150;attempt++) {
 const result=await send('Runtime.evaluate',{expression:'document.getElementById("result")?.textContent',returnByValue:true});
 status=result.result?.result?.value??'pending';
 if(status!=='pending') break;
 await new Promise(resolve=>setTimeout(resolve,100));
}
const evaluate=async expression=>{
 const r=(await send('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true})).result;
 if(r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description??r.exceptionDetails.text);
};
try {
 if(status!=='NODELANE_BRIDGE_PASS') throw Error(status);
 for(const [mode,width] of [['original',360],['original',540],['translated',540],['translated',360],['restored',360],['translated',360]]) {
   await evaluate(`paintLayout('${mode}',${width})`);
   const {data}=(await send('Page.captureScreenshot',{format:'png'})).result;
   await evaluate(`checkPaint('${mode}',${width},'${data}')`);
 }
 await evaluate('window.__nodelaneReader.dispose()');
} catch(e) { console.error(e.message); process.exitCode=1; }
finally { await send('Browser.close',{}); ws.close(); }
'''
                run = subprocess.run([node, '--input-type=module', '-e', probe,
                    f'http://127.0.0.1:{port}', f'http://127.0.0.1:{server.server_port}'], capture_output=True, text=True, timeout=35)
                if run.returncode: raise SystemExit(run.stdout.strip() or run.stderr[:1000])
                print('PASS: in-place page text, dynamic updates, restore and scroll position; image paint, actions, chunks, chapters and anchors')
            finally:
                try:
                    browser.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    browser.terminate()
                    browser.wait(timeout=10)
    finally:
        server.shutdown()
        server.server_close()
