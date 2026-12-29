import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {binary,launch} from './abi.mjs';

const toggle='switchblade://command/keep_awake';
const installer='https://github.com/ahmadtawakol/switchblade-coffee/releases/latest/download/Coffee-Installer-macOS.zip';
const ids=c=>c.rows().map(r=>r.i);

// This manifest uses only single-line JSON-compatible values and simple tables.
function readManifest(){
  const source=readFileSync(new URL('../../basic/switchblade.toml',import.meta.url),'utf8');
  assert.equal(source.split('\n')[0],'# Coffee for Switchblade | Basic | v1');
  const manifest={commands:[],widgets:[]};
  let table=manifest;
  for(const raw of source.split('\n')){
    const line=raw.trim();
    if(!line||line.startsWith('#')) continue;
    if(line==='[capabilities]'){assert(!manifest.capabilities);table=manifest.capabilities={};continue;}
    if(line==='[[commands]]'||line==='[[widgets]]'){table={};manifest[line.slice(2,-2)].push(table);continue;}
    const pair=line.match(/^(\w+)\s*=\s*(.+)$/);
    assert(pair,'Unsupported manifest line: '+line);
    assert(!Object.hasOwn(table,pair[1]),'Duplicate key: '+pair[1]);
    table[pair[1]]=JSON.parse(pair[2]);
  }
  return manifest;
}

test('Basic package contains just two commands, a setup-only widget and two narrow capabilities',()=>{
  const {capabilities,commands,widgets,...meta}=readManifest();
  assert.deepEqual(meta,{schema:2,abi:1,slug:'coffee',title:'Coffee',version:'1.6.1',icon:'mug',tint:'amber',wasm:'plugin.wasm'});
  assert.deepEqual(capabilities,{open:['switchblade://','https://'],store:true});
  assert.deepEqual(commands.map(({keywords,...command})=>command),[
    {name:'status',title:'Coffee',mode:'view'},
    {name:'toggle',title:'Toggle Caffeinate',mode:'no-view'}
  ]);
  assert.equal(widgets.length,1);assert.equal(widgets[0].title,'Coffee');
  assert(widgets[0].refresh_s>=60);
  assert.doesNotMatch(binary.toString('latin1'),/127\.0\.0\.1|localhost|X-Coffee-Key|COFFEE_LOCAL_KEY/);
});

test('Widget never reads state, writes settings, opens URLs or toggles',()=>{
  const widget=launch(readManifest().widgets[0].name,{type:'widget'});
  const card=widget.view();
  assert.deepEqual(card,{t:'widget',ti:'Install helper to enable widget',ic:'mug',cm:'status',ar:'widget-setup'});
  for(const event of [
    {t:'refresh',r:'poll'},{t:'tick',i:1,dt:5000,now:15000,mono:200},
    {t:'action',i:'toggle',m:'toggle'},{t:'action',i:'download'},
    {t:'launch',tr:{t:'cmd',n:'toggle'},now:100},{t:'resume'},
  ])assert.deepEqual(widget.send(event),card);
  assert.deepEqual(widget.calls,[]);
  const panel=launch(card.cm,{arg:card.ar});
  assert.equal(panel.view().t,'detail');assert.equal(panel.view().ti,'Install Optional Helper');
  assert.equal(panel.view().a[0].t,'Download Installer');
  panel.send({t:'back'});assert.deepEqual(ids(panel),['toggle','helper','dismiss','settings']);
  assert.deepEqual(panel.opened,[]);
});

test('Direct toggle opens Keep Awake once without loading a view or changing the offer',()=>{
  const c=launch('toggle');
  assert.equal(c.view().t,'none');assert.deepEqual(c.calls,[40]);assert.deepEqual(c.opened,[toggle]);
  c.send({t:'refresh',r:'user'});c.send({t:'action',i:'toggle',m:'toggle'});
  assert.deepEqual(c.opened,[toggle]);
  for(const rejected of [launch('toggle',{arg:'unexpected'}),launch('other'),launch('toggle',{type:'inline'})]){
    assert.deepEqual(rejected.calls,[]);
  }
});

test('Dashboard has a working toggle on the first visit alongside both helper choices',()=>{
  const c=launch();
  assert.deepEqual(c.rows().map(r=>r.t),['Toggle Caffeinate','Install Optional Helper…','Continue Without Helper','Coffee Settings']);
  c.send({t:'select',i:'toggle'});c.send({t:'refresh',r:'user'});
  assert.deepEqual(c.calls,[20]);c.act('toggle');
  assert.deepEqual(c.opened,[toggle]);assert.equal(c.store.size,0);
  assert.doesNotMatch(JSON.stringify(c.view()),/Coffee On|Coffee Off|Caffeinated|Decaffeinated/);
  c.act('toggle');assert.deepEqual(c.opened,[toggle,toggle]);
});

test('Continuing without the helper hides the offer across launches but keeps setup accessible',()=>{
  const c=launch();c.act('dismiss');
  assert.deepEqual(ids(c),['toggle','settings']);assert.deepEqual(c.calls,[20,21]);
  assert.equal(c.store.size,1);assert.deepEqual(c.opened,[]);
  const next=launch('status',{store:c.store});
  assert.deepEqual(ids(next),['toggle','settings']);next.act('settings');
  assert.deepEqual(ids(next),['helper','updates']);assert(next.view().bk);
  next.act('helper');next.send({t:'back'});assert.deepEqual(ids(next),['helper','updates']);
  next.send({t:'back'});assert.deepEqual(ids(next),['toggle','settings']);
  assert.deepEqual(next.calls,[20]);next.act('toggle');assert.deepEqual(next.opened,[toggle]);
});

for(const path of ['helper','updates']){
  test(path+' opens the shared installer only after a separate Download action',()=>{
    const c=launch();
    if(path==='updates') c.act('settings');
    const before=ids(c);
    const detail=c.act(path);
    assert.equal(detail.t,'detail');assert.equal(detail.bk,true);
    assert.match(detail.md,/prebuilt macOS installer from GitHub/);
    assert.match(detail.md,/Open the ZIP.*open Coffee Installer.*confirm/i);
    if(path==='helper')assert.match(detail.md,/starts at login/);
    else {
      assert.equal(detail.ti,'Automatic Updates');
      assert.match(detail.md,/once a day/);assert.match(detail.md,/signed updates/);
      assert.match(detail.md,/without the Coffee helper/);
    }
    assert.equal(detail.a[0].t,'Download Installer');
    c.send({t:'back'});assert.deepEqual(ids(c),before);assert.deepEqual(c.opened,[]);
    c.act(path);c.send({t:'action',i:'download',m:'stale'});assert.deepEqual(c.opened,[]);
    const sent=c.primary();assert.deepEqual(c.opened,[installer]);assert.match(sent.md,/downloads/);
    c.send({t:'action',i:'download'});assert.deepEqual(c.opened,[installer]);
    c.primary();assert.deepEqual(ids(c),before);assert.equal(c.store.size,0);
    assert.deepEqual(c.calls,[20,40]);
  });
}

test('Filtering one page does not hide setup on the next',()=>{
  const c=launch();c.send({t:'query',q:'Settings'});assert.deepEqual(ids(c),['settings']);
  c.act('settings');assert.deepEqual(ids(c),['helper','updates']);
  c.send({t:'query',q:'SettingsAuto'});assert.deepEqual(ids(c),['updates']);
  c.act('updates');c.send({t:'back'});assert.deepEqual(ids(c),['helper','updates']);
  c.send({t:'back'});assert.deepEqual(ids(c),['toggle','helper','dismiss','settings']);
  assert.deepEqual(c.opened,[]);
});

test('Invalid or stale actions cannot start downloads or trigger Keep Awake',()=>{
  const c=launch();
  for(const event of [
    {t:'action',i:'download'},{t:'action',i:'toggle',m:'helper'},
    {t:'action',i:'updates',m:'updates'},{t:'action',i:installer,m:installer},
    {t:'submit',f:[]},{t:'query',q:installer}
  ]) c.send(event);
  c.send({t:'query',q:''});c.act('settings');c.send({t:'action',i:'toggle',m:'toggle'});
  assert.deepEqual(c.calls,[20]);
});

test('Denied store or open operations keep recovery actions available',()=>{
  const c=launch('status',{deny:[20,21,40]});
  assert(ids(c).includes('notice'));c.act('notice');assert(!ids(c).includes('notice'));
  c.act('dismiss');assert(ids(c).includes('helper'));assert(ids(c).includes('notice'));
  c.act('toggle');assert.match(c.rows().find(r=>r.i==='notice').t,/Keep Awake/);
  c.act('helper');const failed=c.primary();
  assert.match(failed.md,/try again/);assert.equal(failed.a[0].i,'download');
  assert.deepEqual(c.opened,[]);assert.equal(c.store.size,0);
});
