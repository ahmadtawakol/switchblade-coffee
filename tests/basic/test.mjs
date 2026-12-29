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

test('Basic package contains just two commands, a setup-only widget and a single HTTPS host',()=>{
  const {capabilities,commands,widgets,...meta}=readManifest();
  assert.deepEqual(meta,{schema:2,abi:1,slug:'coffee',title:'Coffee',version:'1.8.0',icon:'mug',tint:'amber',wasm:'plugin.wasm'});
  assert.deepEqual(capabilities,{http:['api.github.com'],open:['switchblade://','https://'],store:true});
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
  assert.deepEqual(ids(next),['helper','check-update','updates']);assert(next.view().bk);
  next.act('helper');next.send({t:'back'});assert.deepEqual(ids(next),['helper','check-update','updates']);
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
      assert.match(detail.md,/small scheduled updater/);
      assert.match(detail.md,/keeps no copy of the installer app/);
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
  c.act('settings');assert.deepEqual(ids(c),['helper','check-update','updates']);
  c.send({t:'query',q:'SettingsAuto'});assert.deepEqual(ids(c),['updates']);
  c.act('updates');c.send({t:'back'});assert.deepEqual(ids(c),['helper','check-update','updates']);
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

const latest='https://api.github.com/repos/ahmadtawakol/switchblade-coffee/releases/latest';
const archive='Coffee-Installer-macOS.zip';
const download=v=>'https://github.com/ahmadtawakol/switchblade-coffee/releases/download/v'+v+'/'+archive;
function release(v){
  return {tag_name:'v'+v,draft:false,prerelease:false,assets:[
    {name:'plugin.wasm',state:'uploaded'},
    {name:archive,state:'uploaded',browser_download_url:download(v)}
  ]};
}
const row=(c,id)=>c.rows().find(r=>r.i===id);
const fake=id=>({t:'action',i:id,m:id});

test('The settings check is explicit, uses the host version and checks only the public feed',()=>{
  const c=launch('status',{version:'1.9.9'});
  c.send(fake('check-update'));c.send(fake('download-update'));
  c.act('settings');
  assert.equal(row(c,'check-update').t,'Check for Updates');
  assert.match(row(c,'check-update').s,/1\.9\.9/);
  c.send({t:'refresh',r:'user'}); c.send({t:'resume'}); c.send(fake('download-update'));
  c.send({t:'action',i:'check-update',m:'helper'});
  assert.deepEqual(c.calls,[20]);
  c.send({t:'query',q:'check'});
  assert(c.act('check-update').ld);
  c.send(fake('check-update'));c.send(fake('download-update'));
  assert.deepEqual(c.http,[{id:1,method:'GET',url:latest,body:0,headers:[
    {n:'User-Agent',v:'switchblade-coffee'},{n:'Accept',v:'application/vnd.github+json'}
  ]}]);
  assert(!c.respond(release('1.10.0')).ld);
  assert.match(row(c,'check-update').s,/1\.9\.9.*1\.10\.0 available/);
  assert.match(row(c,'download-update').s,/1\.10\.0.*installer/);
  assert.deepEqual(c.opened,[]);
  c.act('download-update');c.send(fake('download-update'));
  assert.deepEqual(c.opened,[download('1.10.0')]);
  assert.match(row(c,'downloaded').s,/Update Coffee/);
  c.act('downloaded');assert(ids(c).includes('settings'));
  assert.equal(c.store.size,0);
});

test('Basic on 1.7.1 offers the 1.8.0 installer only after a manual check',()=>{
  const c=launch('status',{version:'1.7.1'});
  c.act('settings');assert.deepEqual(c.http,[]);
  c.act('check-update');c.respond(release('1.8.0'));
  assert.match(row(c,'check-update').s,/Installed 1\.7\.1 .*1\.8\.0 available/);
  assert.deepEqual(c.opened,[]);
  c.act('download-update');assert.deepEqual(c.opened,[download('1.8.0')]);
});

test('Equal and older versions never offer a download, newer patch and major versions do',()=>{
  const c=launch();
  c.act('settings');
  for(const v of ['1.8.1','1.8.0','1.7.1','2.0.0','0.20.0']){
    c.act('check-update'); assert(!row(c,'download-update'));
    c.respond(release(v));
    if(v==='1.8.1'||v==='2.0.0') assert(row(c,'download-update'));
    else {
      assert.match(row(c,'check-update').s,/1\.8\.0.*Up to date/);
      assert(!row(c,'download-update'));c.send(fake('download-update'));
    }
    assert.deepEqual(c.opened,[]);
  }
});

test('Malformed, unstable and mismatched release assets cannot trigger a download',()=>{
  const valid=release('2.0.0'), asset=valid.assets[1];
  for(const bad of ['{',{},' '.repeat(262145),{...valid,prerelease:true},{...valid,draft:true},
    {...valid,tag_name:'2.0.0'},release('2'),release('02.0.0'),release('2.0.0-beta'),release('2.0.0/evil'),
    {...valid,assets:[]},{...valid,assets:[asset,asset]},
    {...valid,assets:[{...asset,state:'new'}]},
    {...valid,assets:[{...asset,browser_download_url:'https://example.org/'+archive}]}]){
    const c=launch();c.act('settings');c.act('check-update');c.respond(bad);
    assert.match(row(c,'notice').t,/verify/);assert(!row(c,'download-update'));
    c.send(fake('download-update'));assert.deepEqual(c.opened,[]);
  }
});

test('Cancel on exit and ignore stale responses, including after starting another check',()=>{
  const c=launch();c.act('settings');c.act('check-update');
  c.send({t:'back'});c.act('settings');c.act('check-update');
  c.respond(release('2.0.0'),200,1);
  assert(c.view().ld);assert(!row(c,'download-update'));
  c.send({t:'suspend'});c.send({t:'resume'});c.respond(release('2.0.0'));
  assert(!row(c,'download-update'));assert(!c.view().ld);
  c.act('check-update');c.act('updates');c.respond(release('2.0.0'));
  assert.deepEqual(c.canceled,[1,2,3]);assert.equal(c.view().t,'detail');
  assert.deepEqual(c.opened,[]);
});

test('Network and browser failures leave a retry path and never change preferences',()=>{
  const denied=launch('status',{deny:[1]});denied.act('settings');denied.act('check-update');
  assert.match(row(denied,'notice').t,/Try again/);
  const c=launch('status',{deny:[40]});c.act('settings');c.act('check-update');
  c.send({t:'hdone',i:1,err:{k:'network'}});
  assert.match(row(c,'notice').t,/Try again/);
  c.act('check-update');c.respond({},429);assert.match(row(c,'notice').t,/limit/);
  c.act('check-update');c.respond(release('2.0.0'));assert(!row(c,'notice'));
  c.act('download-update');assert.match(row(c,'notice').t,/download/);
  assert(row(c,'download-update'));assert.equal(c.store.size,0);assert.deepEqual(c.opened,[]);
});
