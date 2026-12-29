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
  assert.match(manifest,/^version = "1\.6\.0\+off"$/m);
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
  assert.equal(c.item('limit').s,'Off');assert.equal(c.act('limit').t,'form');
  c.submit({time:'101'});request(c,'POST','limit','101');
  assert.equal(c.respond({...off,error:'Bad percentage'}).er,'Bad percentage');
  c.submit({time:' 25 '});request(c,'POST','limit','25');
  c.respond({...off,limit:'25'});assert.match(c.item('limit').s,/25%/);
  c.act('limit');c.submit({time:'off'});request(c,'POST','limit','off');c.respond(off);
  c.act('limit');c.send({t:'back'});request(c,'GET','settings');c.respond(off);
  for(const key of ['adapter','ignore-ac']){
    c.act(key);request(c,'POST',key,'on');c.respond({...off,[key]:'on'});
    assert.equal(c.item(key).s,'On');
    c.act(key);request(c,'POST',key,'off');c.respond(off);assert.equal(c.item(key).s,'Off');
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
    const c=launch('status','widget','1.6.0+'+suffix);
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
