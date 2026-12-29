import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
// A self-contained subset of CBOR for the ABI's fixed-size arrays and string-keyed maps.
function head(t,n){
  if(n<24)return Buffer.from([t*32+n]);
  let count=n<=255?1:n<=65535?2:n<=4294967295?4:8;
  let b=Buffer.alloc(1+count);
  b[0]=t*32+24+Math.log2(count);
  if(count===8)b.writeBigUInt64BE(BigInt(n),1);else b.writeUIntBE(n,1,count);
  return b;
}
function encode(v){
  if(typeof v==='boolean')return Buffer.from([v?245:244]);
  if(Number.isSafeInteger(v))return head(v<0?1:0,v<0?-v-1:v);
  if(Buffer.isBuffer(v)||typeof v==='string'){
    const bytes=Buffer.from(v);
    return Buffer.concat([head(Buffer.isBuffer(v)?2:3,bytes.length),bytes]);
  }
  if(Array.isArray(v))return Buffer.concat([head(4,v.length),...v.map(encode)]);
  const pairs=Object.entries(v).map(([k,val])=>[encode(k),encode(val)]).sort(([a],[b])=>a.compare(b));
  return Buffer.concat([head(5,pairs.length),...pairs.flat()]);
}
function decode(b){
  let p=0;
  function get(){
    const h=b[p++], t=h>>5;
    let n=h&31;
    if(t===7)return {20:false,21:true,22:null}[n];
    if(n>=24){const k=2**(n-24);n=k===8?Number(b.readBigUInt64BE(p)):b.readUIntBE(p,k);p+=k;}
    if(t===0)return n;
    if(t===1)return -1-n;
    if(t===2||t===3){let bs=b.subarray(p,p+=n);return t===2?bs:bs.toString();}
    if(t===4)return Array.from({length:n},get);
    if(t===5)return Object.fromEntries(Array.from({length:n},()=>[get(),get()]));
    throw Error('unexpected CBOR type');
  }
  let result=get(); assert.equal(p,b.length);return result;
}
const wasm=new WebAssembly.Module(readFileSync(new URL('../../plugin/plugin.wasm',import.meta.url)));
export function launch(name='status',type='cmd',version='1.6.0+off',arg=''){
  let input,reply,output,req=0,pure=false;
  const opened=[],http=[],timers=[],cancellations=[],icons=[],toasts=[];
  const mem=(p,n)=>Buffer.from(api.memory.buffer,p,n);
  const copy=(p,n,src)=>{assert.equal(src.length,n);return src.copy(mem(p,n));};
  const api=new WebAssembly.Instance(wasm,{env:{
    plugin_input_read:(p,n)=>copy(p,n,input),
    plugin_output_write:(p,n)=>{output=Buffer.from(mem(p,n));},
    plugin_host_reply:(p,n)=>copy(p,n,reply),
    plugin_host_call(op,p,n){
      assert(!pure);
      const m=decode(Buffer.from(mem(p,n)));
      if(op===1){
        const headers=Object.fromEntries(m.h.map(({n,v})=>[n,v]));
        assert(headers['X-Coffee-Key']?.length>=32);
        if(headers['X-Coffee-Icon'])icons.push(headers['X-Coffee-Icon']);
        const id=++req;
        http.push({id,method:m.m??'GET',url:m.u,body:m.b?.toString()??'',watch:headers['X-Coffee-Watch'],timeout:m.to??10000});
        reply=encode({t:'req',i:id});
      }else if(op===30){toasts.push(m.m);reply=encode({t:'ok'});}
      else if(op===40){opened.push(m.u);reply=encode({t:'ok'});}
      else if(op===51){timers.push(m.ms);reply=encode({t:'timer',i:timers.length});}
      else if(op===2||op===52){cancellations.push([op,m.i]);reply=encode({t:'ok'});}
      else throw Error('unhandled operation '+op);
      return reply.length;
    }
  }}).exports;
  api.__wasm_call_ctors();assert.equal(api.plugin_abi_version(),1);
  const tr={t:type,n:name};
  if(type==='cmd'&&arg!=='')tr.a=arg;
  input=encode({tr,pl:{s:'coffee',v:version},env:{p:'macos',th:'dark'},now:1780000000000,mono:100});
  const h=api.plugin_init(input.length);assert(h!==0n,output?.toString());
  function view(){
    pure=true;output=null;const status=api.plugin_view(h,0);pure=false;
    assert.equal(status,0,output?.toString());return decode(output);
  }
  function send(ev){
    input=encode(ev);output=null;
    const status=api.plugin_update(h,input.length);assert.equal(status,1,output?.toString());return view();
  }
  function respond(json,status=200,id=http.at(-1).id){
    return send({t:'hdone',i:id,ok:{s:status,b:Buffer.from(typeof json==='string'?json:JSON.stringify(json))}});
  }
  function rows(){return view().sc?.flatMap(s=>s.it??[])??[];}
  function item(id){const row=rows().find(r=>r.i===id);assert(row,'missing item '+id);return row;}
  function act(id,action){
    const row=item(id),a=action?row.a.find(a=>a.i===action):row.a[0];
    assert(a,'missing action '+action);return send({t:'action',i:a.i,m:row.i});
  }
  function submit(fields){return send({t:'submit',f:Object.entries(fields).map(([i,v])=>({i,v:{t:'text',v}}))});}
  return {opened,http,icons,timers,cancellations,toasts,send,respond,view,rows,item,act,submit};
}
