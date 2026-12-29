import assert from 'node:assert/strict';
import test from 'node:test';
import {readFileSync} from 'node:fs';
import {launch} from './abi.mjs';
// These are helper wire-format fixtures. No actual helper or network is invoked.
const off={title:'Coffee Off',value:'Decaffeinated',detail:'No Coffee session',menu:'off',flags:'dmi',error:'',limit:'off',adapter:'off','ignore-ac':'off'};
const on={...off,title:'Coffee On',value:'Until 17:30',detail:'1h 20m left'};
const ext={...off,title:'Coffee Ext.',value:'1 other process',detail:'Coffee is off'};
const tick={t:'tick',i:1,dt:5000,now:1780000005000,mono:5100};
function request(c, method, op, body='',watch=undefined) {
  assert.deepEqual(c.http.at(-1),{id:c.http.length,method,url:'http://127.0.0.1:56631/'+op,body,watch,timeout:watch&&watch!=='new'?72000:3500});
}
function activation(card,expectedState) {
  assert.equal(card.t,'widget');
  assert.equal(card.cm,expectedState?'toggle':'status');
  assert.equal(card.ar,expectedState?'widget:'+expectedState:undefined);
}
function dashboard(fixture=off) {
  const c=launch(); request(c,'GET','status');assert.deepEqual(c.timers,[5000]);
  assert.equal(c.respond(fixture).t,'list');return c;
}
test('Widget launches read-only, changes state twice, stops watching, ignores mutations',()=>{
  let c=launch('status','widget');assert.deepEqual(c.timers,[]);request(c,'GET','status','','new');
  assert.equal(c.view().ld,true);activation(c.view());
  for(const [fixture,title,marker] of [[off,'Coffee Off','100'],[on,'Coffee On','101'],[ext,'Coffee · External','']]){
    const v=c.respond({...fixture,watch:marker});
    assert.equal(v.t,'widget');assert.equal(v.ti,title);assert.equal(v.v,fixture.value);
    assert.equal(v.d,fixture.detail);activation(v,fixture===on?'on':'off');assert(!v.ld);
    if(marker) request(c,'GET','status','',marker);
  }
  for(const id of ['start','stop','toggle','duration','while','pause','options']) c.send({t:'action',i:id,m:'1'});
  c.send(tick);assert.equal(c.http.length,3);
});
test('Widget HTTP error, malformed response and unavailable helper',()=>{
  for(const mode of ['http','json','offline']) {
    const c=launch('status','widget');
    const v=mode==='http'?c.respond('',403):mode==='json'?c.respond('{'):c.send({t:'hdone',i:1,err:{k:'network'}});
    assert.equal(v.ti,'Install helper to enable widget');activation(v);assert.equal(c.http.length,1);
  }
});
for (const [op,val,label] of [['for','1h 30m','Duration'],['until','17:30','Local time']]) {
  test('Dashboard → '+op+' form → submit → deduplicated POST → active dashboard',()=>{
    const c=dashboard();const f=c.act(op);
    assert.equal(f.t,'form');assert(f.bk);assert.equal(f.f[0].i,'time');assert.equal(f.f[0].l,label);
    c.send({t:'field',i:'time',v:{t:'text',v:val}});c.send(tick);assert.equal(c.http.length,1);
    assert.equal(c.submit({time:'  '+val+'  '}).ld,true);request(c,'POST',op,val);
    c.submit({time:val});c.send(tick);assert.equal(c.http.length,2);
    assert.equal(c.respond(off,200,1).ld,true);
    assert.equal(c.respond(on).t,'list');assert.equal(c.item('now').t,'Caffeinated');assert(c.item('stop'));
    c.send(tick);assert.equal(c.http.length,3);request(c,'GET','status');
  });
  test(op+' direct launch, invalid input response, correction, back',()=>{
    const c=launch(op);assert.equal(c.view().t,'form');assert.equal(c.http.length,0);
    for(const bad of ['','invalid']){
      const error='Bad input';c.submit({time:bad});request(c,'POST',op,bad);
      const f=c.respond({...off,error});assert.equal(f.t,'form');assert.equal(f.er,error);assert(!f.ld);
    }
    c.submit({time:val});request(c,'POST',op,val);c.respond(on);assert(!c.view().er);
    c.act(op);c.send({t:'back'});request(c,'GET','status');
  });
}
test('App selection, ignored malformed rows, expired app, retry',()=>{
  const c=dashboard();c.act('apps');request(c,'GET','apps');
  c.respond({...off,rows:'1001\tMock App\torg.example.Mock\tPID 1001\nmalformed'});
  assert.equal(c.rows().length,1);assert.equal(c.item('1001').t,'Mock App');
  c.act('1001');request(c,'POST','while','1001');
  c.respond({...off,error:'Choose a running application.'});
  assert.equal(c.item('apps').t,'Choose a running application.');
  c.act('apps');request(c,'GET','apps');c.respond({...off,rows:'1001\tMock App\torg.example.Mock\tPID 1001'});
  c.act('1001');request(c,'POST','while','1001');c.respond({...on,value:'While Mock App'});
  assert.equal(c.item('now').s,'While Mock App');
});
test('Schedule creation, validation, pause, resume, skip, delete confirmation, back',()=>{
  const c=dashboard();c.act('schedules');request(c,'GET','schedules');c.respond({...off,rows:''});
  const f=c.act('schedule');assert.equal(f.t,'form');assert.deepEqual(f.f.map(x=>x.i),['days','begin','end']);
  c.submit({days:'Mon',begin:'16:00',end:'10:00'});request(c,'POST','schedule','Mon 16:00 10:00');
  assert.equal(c.respond({...off,error:'Invalid hours'}).er,'Invalid hours');
  c.submit({days:' Mon ',begin:' 09:00 ',end:' 17:00 '});request(c,'POST','schedule','Mon 09:00 17:00');
  const plan=state=>({...off,rows:'Mon\tMon\t09:00 – 17:00\t'+state});
  for(const [state,op] of [['Scheduled','pause'],['Paused','resume'],['Active','pause'],['Skipped','resume']]){
    c.respond(plan(state));assert.equal(c.item('Mon').ac,state);
    c.act('Mon');request(c,'POST',op,'Mon');
  }
  c.respond(plan('Scheduled'));const del=c.item('Mon').a.find(x=>x.i==='delete');assert(del.d);assert.match(del.cf,/Mon/);
  c.act('Mon','delete');request(c,'POST','delete','Mon');c.respond({...off,rows:''});assert.equal(c.rows().length,1);
  c.act('schedule');c.send({t:'back'});request(c,'GET','schedules');c.respond({...off,rows:''});
  c.send({t:'back'});request(c,'GET','status');
});
test('Blocker list refresh remains read-only',()=>{
  const c=dashboard();c.act('blockers');request(c,'GET','blockers');
  c.respond({...off,rows:'111-0\tFixture\tPlaying\tDisplay · 01:00:00'});
  c.act('111-0');request(c,'GET','blockers');assert.equal(c.http.length,3);
});
test('Menu bar switch and mode selection',()=>{
  const c=dashboard();c.act('settings');request(c,'GET','settings');c.respond(off);
  c.act('menu-on');request(c,'POST','menu-on');c.respond({...off,menu:'on'});
  c.act('menu-off');request(c,'POST','menu-off');c.respond(off);
  for(const flags of ['di','mi','i','dmi']) {
    c.act(flags);request(c,'POST','options',flags);c.respond({...off,flags});
    assert.equal(c.item(flags).ac,'Selected');
  }
});
test('Status requests are idempotent, start and stop explicit, external state distinct',()=>{
  for(const op of ['start','stop']) {
    const c=launch(op);request(c,'POST',op);c.respond(op==='stop'?off:on);
    c.send(tick);request(c,'GET','status');c.respond(ext);assert.equal(c.item('now').t,'External caffeination');
    c.act('start');request(c,'POST','start');c.respond(on);c.act('stop');request(c,'POST','stop');
  }
});
test('Ordinary Toggle is a one-shot no-view command with no widget argument',()=>{
  const manifest=readFileSync(new URL('../../plugin/switchblade.toml',import.meta.url),'utf8');
  assert.match(manifest,/^version = "1\.8\.0\+off"$/m);
  const toggle=manifest.split('[[commands]]').find(entry=>/^name = "toggle"$/m.test(entry));
  assert.match(toggle,/^mode = "no-view"$/m);
  const c=launch('toggle');
  request(c,'POST','toggle');c.respond(on);
  assert.equal(c.http.length,1);assert.deepEqual(c.timers,[]);
});
test('Only activating a known-state card sends a widget POST with the displayed state',()=>{
  for(const [fixture,state] of [[on,'on'],[off,'off'],[ext,'off']]){
    const widget=launch('status','widget');
    const card=widget.respond(fixture);
    activation(card,state);
    request(widget,'GET','status','','new');assert.equal(widget.http.length,1);
    const c=launch(card.cm,'cmd',undefined,card.ar);
    request(c,'POST','widget',state);
    c.respond(state==='on'?off:on);
    assert.equal(c.http.length,1);assert.deepEqual(c.timers,[]);
    assert.deepEqual(c.icons,[]);
  }
});
test('Toggle ignores malformed and unexpected arguments without falling back to an unconditional toggle',()=>{
  for(const arg of ['on','off','widget:','widget:unknown','widget:on ','widget:OFF',' widget:off','other',' ']){
    const c=launch('toggle','cmd',undefined,arg);
    assert.deepEqual(c.http,[],arg);assert.deepEqual(c.timers,[],arg);
  }
});
test('All preset durations are sent exactly',()=>{
  const c=dashboard();
  for(const duration of ['10m','30m','1h','2h','4h','8h','12h']) {
    c.act(duration);request(c,'POST','for',duration);c.respond(on);
  }
});
test('Battery cutoff, adapter and AC toggles round-trip helper responses',()=>{
  const c=launch('settings');c.respond(off);
  const limitHint='End sessions and block new ones below this battery level';
  const acHint='Allow Coffee below the cutoff while plugged in';
  assert.equal(c.item('limit').s,limitHint);
  assert.equal(c.item('limit').ac,'Off');
  assert.equal(c.item('ignore-ac').s,acHint);
  assert.equal(c.item('ignore-ac').ac,'Off');
  assert.equal(c.act('limit').t,'form');
  c.submit({time:'101'});request(c,'POST','limit','101');
  assert.equal(c.respond({...off,error:'Bad percentage'}).er,'Bad percentage');
  c.submit({time:' 25 '});request(c,'POST','limit','25');
  c.respond({...off,limit:'25'});
  assert.equal(c.item('limit').s,limitHint);
  assert.equal(c.item('limit').ac,'25%');
  c.act('limit');c.submit({time:'off'});request(c,'POST','limit','off');c.respond(off);
  c.act('limit');c.send({t:'back'});request(c,'GET','settings');c.respond(off);
  for(const key of ['adapter','ignore-ac']){
    c.act(key);request(c,'POST',key,'on');c.respond({...off,[key]:'on'});
    const field=key==='ignore-ac'?'ac':'s';
    assert.equal(c.item(key)[field],'On');
    assert.equal(c.item('ignore-ac').s,acHint);
    c.act(key);request(c,'POST',key,'off');c.respond(off);
    assert.equal(c.item(key)[field],'Off');
    assert.equal(c.item('ignore-ac').s,acHint);
  }
});
test('Filtered dashboard to app list, pending poll cancellation, stale response, suspend',()=>{
  const c=dashboard();
  c.send({t:'query',q:'while'});assert.deepEqual(c.rows().map(r=>r.i),['apps']);c.send(tick);
  c.act('apps');assert.deepEqual(c.cancellations,[[2,2]]);request(c,'GET','apps');
  c.respond(on,200,2);assert(c.view().ld);
  c.respond({...off,rows:'1001\tMock App\torg.example.Mock\tPID 1001\n900\tOther\torg.example.Other\tPID 900'});
  assert.equal(c.rows().length,2);
  c.send({t:'query',q:'whileMock'});assert.deepEqual(c.rows().map(r=>r.i),['1001']);
  c.send({t:'query',q:'Other'});assert.deepEqual(c.rows().map(r=>r.i),['900']);
  c.send({t:'back'});request(c,'GET','status');c.respond(off);assert(c.item('now'));
  c.send({t:'suspend'});assert.deepEqual(c.cancellations.at(-1),[52,1]);
});
test('Dashboard network error gives read-only retry after a POST failure',()=>{
  const c=dashboard();c.act('start');request(c,'POST','start');
  c.send({t:'hdone',i:c.http.at(-1).id,err:{k:'network'}});
  assert.match(c.item('status').t,/unavailable/);c.act('status');request(c,'GET','status');
});
test('Repeated widget responses stop cleanly when watch expires',()=>{
  const c=launch('status','widget');
  for (let i=0;i<120;i++) {
    const state=i%2?on:off;
    const v=c.respond({...state,watch:i<119?String(i):''});
    assert.equal(v.ti,state.title);activation(v,state===on?'on':'off');
  }
  assert.equal(c.http.length,120);
  assert(c.http.every(req=>req.method==='GET'));
});
test('Unicode in a 120-app fixture, case-insensitive filtering, non-first app selection',()=>{
  const c=launch('apps');
  const rows=Array.from({length:120},(_,i)=>(i+1)+'\tApp #'+(i+1)+' (☕️)\torg.example.app'+i+'\tPID '+(i+1)).join('\n');
  c.respond({...off,rows});assert.equal(c.rows().length,120);
  c.send({t:'query',q:'☕️'});assert.equal(c.rows().length,120);
  c.send({t:'query',q:'APP #111'});assert.equal(c.rows().length,1);assert.equal(c.item('111').t,'App #111 (☕️)');
  c.act('111');request(c,'POST','while','111');
});
// Unified public fields are produced by the helper. Internal source metadata
// must never change the controls or disclose a second session in the UI.
const indefinite={...on,value:'Indefinitely',detail:'Display stays on'};
const unavailable={...off,title:'Coffee',value:'Status unavailable',detail:'Try again',keepAwake:'unknown'};
function checkUnified(view){
  assert.doesNotMatch(JSON.stringify(view),/switchblade|keep[ _-]?awake|built[ -]?in/i);
}
test('One widget watch renders the same active status for either or both sources',()=>{
  const c=launch('status','widget');
  function read(fixture) {
    const marker=String(c.http.length);
    const card=c.respond({...fixture,watch:marker});
    request(c,'GET','status','',marker);
    activation(card,fixture.title==='Coffee On'?'on':fixture===unavailable?undefined:'off');
    assert.equal(card.ti,fixture===ext?'Coffee · External':fixture.title);
    assert.equal(card.v,fixture.value);assert.equal(card.d,fixture.detail);
    checkUnified(card);return card;
  }
  const inactive=read(off);
  const managed=read(indefinite);
  assert.deepEqual(read({...indefinite,keepAwake:'on'}),managed);
  const timed=read({...on,keepAwake:'off'});
  assert.deepEqual(read({...on,keepAwake:'on'}),timed);
  assert.deepEqual(read({...on,keepAwake:'unknown'}),timed);
  read(ext);read(unavailable);
  assert.deepEqual(read({...off,keepAwake:'off'}),inactive);
  assert(c.http.every(req=>req.method==='GET'&&req.url.endsWith('/status')));
});
test('Unified dashboard presents one session, preserves timing, and refreshes unknown status safely',()=>{
  const c=dashboard({...indefinite,keepAwake:'on'});
  function active(fixture){
    checkUnified(c.view());
    // A manual start selects the status row. Compare the same navigation
    // path with and without the internal metadata.
    const reference = dashboard(fixture);
    if (c.http.at(-1).method === 'POST') {
      reference.act('stop');reference.respond(off);reference.act('start');reference.respond(fixture);
    }
    assert.deepEqual(c.view(),reference.view());
    assert.equal(c.item('now').t,'Caffeinated');
    assert.equal(c.item('now').s,fixture.value);assert.equal(c.item('now').ac,fixture.detail);
    assert.equal(c.item('stop').t,'Decaffeinate');
    assert(!c.rows().some(r=>r.i==='start'));
  }
  active(indefinite);
  c.act('stop');request(c,'POST','stop');c.respond({...off,keepAwake:'off'});
  checkUnified(c.view());assert.equal(c.item('now').t,'Decaffeinated');
  assert.equal(c.item('start').t,'Caffeinate');assert(!c.rows().some(r=>r.i==='stop'));
  c.act('start');request(c,'POST','start');c.respond({...on,keepAwake:'on'});
  active(on);
  c.send(tick);request(c,'GET','status');c.respond({...on,keepAwake:'unknown'});
  active(on);
  c.act('stop');request(c,'POST','stop');
  const pending=c.http.length;
  c.respond(unavailable);checkUnified(c.view());
  assert.match(JSON.stringify(c.rows()),/Status unavailable/);
  assert(!c.rows().some(r=>r.t==='Caffeinated'||r.t==='Decaffeinated'||r.i==='toggle'));
  c.send(tick);request(c,'GET','status');c.respond(off);
  assert.equal(c.item('start').t,'Caffeinate');
  assert.deepEqual(c.http.slice(pending).map(r=>r.method),['GET']);
});

test('Mug is outlined when off, filled when on, and alert states keep their meaning',()=>{
  const manifest=readFileSync(new URL('../../plugin/switchblade.toml',import.meta.url),'utf8');
  assert.deepEqual(manifest.match(/^icon = .+$/gm),['icon = "mug"']);
  const c=launch('status','widget');
  for(const x of [off,on,ext,{...on,value:'Indefinitely'},off]) {
    const v=c.respond({...x,watch:'1.1'});
    assert.equal(v.ic,x.title==='Coffee On'?'mug.fill':'mug');
    activation(v,x.title==='Coffee On'?'on':'off');
  }
  const unknown=c.respond({...unavailable,watch:'1.2'});
  assert.equal(unknown.ic,'questionmark.circle');activation(unknown);
  const offline=c.respond('',503);
  assert.equal(offline.ic,'mug');assert.equal(offline.ti,'Install helper to enable widget');activation(offline);
  for(const fixture of [off,on,ext])assert.doesNotMatch(JSON.stringify(dashboard(fixture).view()),/sun\.max|moon\.zzz/);
});

test('The root widget acknowledges the icon the host loaded, independently of the requested state',()=>{
  for(const [suffix, symbol, fixture] of [['off','mug',on],['on','mug.fill',off]]){
    const c=launch('status','widget','1.8.0+'+suffix);
    assert.deepEqual(c.icons,[symbol]);
    c.respond({...fixture,watch:'1.2'});
    assert.deepEqual(c.icons,[symbol]);
  }
  assert.deepEqual(launch().icons,[]);
});

test('No response hides advanced options and exposes a safe standalone toggle until recovery',()=>{
  const c=launch('settings');
  c.send({t:'hdone',i:1,err:{k:'network'}});
  assert.deepEqual(c.rows().map(r=>r.i),['status','basic','manage']);
  c.send({t:'action',i:'start',m:'start'});
  assert.equal(c.http.length,1);
  c.act('basic');assert.deepEqual(c.opened,['switchblade://command/keep_awake']);
  c.act('status');request(c,'GET','status');
  c.respond(off);assert(c.item('for'));
  c.act('settings');c.respond(off);c.act('manage');
  assert.equal(c.opened.at(-1),'https://github.com/ahmadtawakol/switchblade-coffee/releases/latest/download/Coffee-Installer-macOS.zip');
});

// All updater requests are authenticated loopback messages in the mock ABI.
// A check and a release install must each come from an explicit, visible row.
const settings = {...off,version:'1.8.0',updateState:'idle',updateVersion:'',updateMessage:'',automaticUpdates:'off'};
const available = {...settings,updateState:'available',updateVersion:'1.10.0'};
const checking = {...settings,updateState:'checking'};
const installing = {...available,updateState:'installing'};
function openSettings(reply=settings, version='1.8.0+off') {
  const c=launch('settings','cmd',version);
  request(c,'GET','settings');
  c.respond(reply);
  return c;
}
const posts=c=>c.http.filter(r=>r.method==='POST').map(r=>[r.url.split('/').at(-1),r.body]);
const forge=(c,id,item=id)=>c.send({t:'action',i:id,m:item});
const dropped=c=>c.send({t:'hdone',i:c.http.at(-1).id,err:{k:'network'}});

test('Full settings display the helper version and automatic setting, with a suffix-free plugin fallback',()=>{
  for(const [reply,version] of [[off,'1.8.0'],[settings,'1.8.0'],[{...settings,version:'1.8.1+on'},'1.8.1']]){
    const c=openSettings(reply,'1.8.0+on');
    assert.equal(c.item('check-update').t,'Check for Updates');
    assert.equal(c.item('check-update').ac,'Installed '+version);
    assert(!c.rows().some(r=>r.i==='install-update'));
    c.send(tick);assert.equal(c.http.length,1);
    c.send({t:'refresh',r:'user'});request(c,'GET','settings');
    c.respond({...settings,automaticUpdates:'on'});
    assert.match(c.item('manage').s,/on$/);
    c.send({t:'refresh',r:'poll'});request(c,'GET','settings');
    c.respond(settings);assert.match(c.item('manage').s,/off$/);
    assert.deepEqual(posts(c),[]);
    for(const id of ['menu-on','limit','ignore-ac','adapter','dmi','di','i','mi'])assert(c.item(id));
  }
});

test('Check requires an explicit action, polls settings, and stops at up to date',()=>{
  const c=openSettings();
  const busy=c.act('check-update');
  request(c,'POST','check-update');
  assert(busy.ld);assert.match(c.item('check-update').t,/Checking/);
  forge(c,'check-update');forge(c,'install-update');c.send(tick);
  assert.equal(c.http.length,2);
  c.respond({...checking,updateMessage:'Contacting GitHub…'});
  assert.equal(c.item('check-update').s,'Contacting GitHub…');
  assert(c.view().ld);assert(!c.item('check-update').a);
  forge(c,'check-update');c.send(tick);request(c,'GET','settings');
  c.send(tick);assert.equal(c.http.length,3);
  c.respond({...settings,updateState:'current'});
  assert.match(c.item('check-update').s,/up to date/);assert(!c.view().ld);
  c.send(tick);forge(c,'install-update');
  assert.equal(c.http.length,3);
  assert.deepEqual(posts(c),[['check-update','']]);
});

test('A 1.7.1 helper can be updated explicitly to 1.8.0 and the restarted helper provides its new version',()=>{
  const previous={...settings,version:'1.7.1'};
  const c=openSettings(previous,'1.7.1+off');
  assert.equal(c.item('check-update').ac,'Installed 1.7.1');
  c.act('check-update');request(c,'POST','check-update');
  c.respond({...previous,updateState:'available',updateVersion:'1.8.0'});
  assert.equal(c.item('install-update').t,'Update to 1.8.0');
  c.act('install-update');request(c,'POST','install-update','1.8.0');
  dropped(c);c.send(tick);request(c,'GET','settings');c.respond(settings);
  assert.equal(c.item('check-update').ac,'Installed 1.8.0');
  assert.equal(c.item('check-update').s,'Updated to 1.8.0');
  assert.deepEqual(posts(c),[['check-update',''],['install-update','1.8.0']]);
});

test('Available release is a separate action with the exact target and success result',()=>{
  const c=openSettings();
  c.send({t:'query',q:'check for'});assert.equal(c.rows().length,1);
  c.act('check-update');request(c,'POST','check-update');
  c.respond(available);
  assert.equal(c.item('install-update').t,'Update to 1.10.0');
  assert.equal(c.item('check-update').a[0].i,'check-update');
  assert.equal(c.item('check-update').ac,'Installed 1.8.0');
  c.send(tick);assert.equal(c.http.length,2);
  const progress=c.act('install-update');assert(progress.ld);
  assert.equal(progress.sl,'check-update');
  request(c,'POST','install-update','1.10.0');
  assert.match(c.item('check-update').t,/Installing/);
  forge(c,'install-update');forge(c,'check-update');
  c.respond({...installing,updateMessage:'Verifying signature…'});
  assert.equal(c.item('check-update').s,'Verifying signature…');
  c.send(tick);request(c,'GET','settings');
  c.respond({...available,version:'1.10.0',updateState:'installed',updateMessage:'Installed successfully'});
  assert.equal(c.item('check-update').ac,'Installed 1.10.0');
  assert.equal(c.item('check-update').s,'Installed successfully');
  assert(!c.rows().some(r=>r.i==='install-update'));
  c.send(tick);assert.equal(c.http.length,4);
  assert.deepEqual(posts(c),[['check-update',''],['install-update','1.10.0']]);
});

test('Helper restart recovers using reads only, with success confirmed by the new version',()=>{
  for(const lostPost of [false,true]){
    const c=openSettings(available);
    c.act('install-update');
    if(lostPost)dropped(c);else c.respond({...installing,updateVersion:''});
    for(const interrupt of [()=>c.respond({...off,version:'1.8.0',reserved:'yes'}),()=>c.respond('',503),()=>c.respond('{'),()=>dropped(c)]){
      c.send(tick);request(c,'GET','settings');
      interrupt();
      assert.match(c.item('check-update').s,/Reconnecting/);
      forge(c,'install-update');forge(c,'check-update');
      assert(!c.rows().some(r=>r.i==='basic'));
    }
    c.send(tick);request(c,'GET','settings');
    c.respond({...settings,version:'1.10.0'});
    assert.equal(c.item('check-update').ac,'Installed 1.10.0');
    assert.match(c.item('check-update').s,/Updated to 1.10.0/);
    assert(!c.view().ld);
    c.send(tick);assert.equal(c.http.length,7);
    assert.deepEqual(posts(c),[['install-update','1.10.0']]);
  }
});

test('No false success when old helper returns, bounded retries and read-only reconnect after timeout',()=>{
  const c=openSettings(available);
  c.act('install-update');dropped(c);
  for(let i=0;i<5;i++){c.send(tick);request(c,'GET','settings');dropped(c);}
  assert(!c.view().ld);assert.equal(c.item('check-update').a[0].t,'Retry');
  c.send(tick);assert.equal(c.http.length,7);
  c.act('check-update');request(c,'GET','settings');
  c.respond(settings);
  assert.match(c.item('check-update').s,/confirm/);
  assert.equal(c.item('check-update').ac,'Installed 1.8.0');
  assert.deepEqual(posts(c),[['install-update','1.10.0']]);
});

test('A failed check, active-session block or failed installation offers a fresh check only',()=>{
  for(const reply of [
    {...available,updateState:'blocked',updateMessage:'End your active session to update.'},
    {...settings,updateState:'failed',updateMessage:'Cannot reach GitHub.'},
    {...available,error:'Signature verification failed.'}
  ]) {
    const c=openSettings();
    c.act('check-update');c.respond(reply);
    assert(c.item('check-update').s.includes(reply.error||reply.updateMessage));
    if(reply.updateState==='blocked')assert(c.item('check-update').s.includes(reply.updateVersion));
    assert.equal(c.item('check-update').a[0].t,'Retry');
    assert(!c.rows().some(r=>r.i==='install-update'));
    c.send(tick);forge(c,'install-update');assert.equal(c.http.length,2);
    c.act('check-update');request(c,'POST','check-update');
    c.respond(available);c.act('install-update');request(c,'POST','install-update','1.10.0');
    c.respond({...settings,updateState:'failed',updateMessage:'Download failed'});
    assert.equal(c.item('check-update').s,'Download failed');
    c.act('check-update');request(c,'POST','check-update');
    assert.deepEqual(posts(c),[['check-update',''],['check-update',''],['install-update','1.10.0'],['check-update','']]);
  }
});

test('Only visible settings items can trigger updates, and arbitrary versions never reach the helper',()=>{
  for(const name of ['check-update','install-update']){
    const fake=launch(name);assert.equal(fake.http.length,0);
    const root=dashboard();forge(root,name);assert.equal(root.http.length,1);
    const widget=launch('status','widget');widget.respond(available);forge(widget,name);
    assert.deepEqual(posts(widget),[]);
  }
  const c=launch('settings');
  forge(c,'check-update');assert.equal(c.http.length,1);
  c.respond(available);
  for(const item of ['different','1.10.0','check-update','1.10.0\n'])forge(c,'install-update',item);
  forge(c,'check-update','install-update');forge(c,'install-update/1.10.1');
  c.send({t:'query',q:'Battery Cutoff'});
  forge(c,'install-update');forge(c,'check-update');
  assert.equal(c.http.length,1);
  c.send({t:'back'});request(c,'GET','status');c.respond(available);
  forge(c,'install-update');forge(c,'check-update');assert.deepEqual(posts(c),[]);
  for(const version of ['','1.8.0','1.7.1','1.9','v1.8.1','1.8.1+on','01.8.1','1.8.1-beta','1.8.1/other','1.8.1\n']){
    const invalid=openSettings({...available,updateVersion:version});
    assert(!invalid.rows().some(r=>r.i==='install-update'),version);
    forge(invalid,'install-update');
    assert.deepEqual(posts(invalid),[]);
  }
});

test('Back, suspend and resume never repeat a check or an install',()=>{
  const c=openSettings();
  c.act('check-update');dropped(c);
  c.send({t:'suspend'});c.send(tick);assert.equal(c.http.length,2);
  c.send({t:'resume'});c.send({...tick,i:2});request(c,'GET','settings');
  c.respond(checking);c.send({...tick,i:2});request(c,'GET','settings');
  c.send({t:'back'});request(c,'GET','status');
  assert.deepEqual(c.cancellations.at(-1),[2,4]);
  c.respond(available,200,4);assert(c.view().ld);
  c.respond(off);c.send({...tick,i:2});request(c,'GET','status');
  assert.deepEqual(posts(c),[['check-update','']]);
});
