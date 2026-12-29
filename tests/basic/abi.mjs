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

// A small host for ABI v1. No networking, file writes or executable URL handlers.
export const binary = readFileSync(new URL('../../basic/plugin.wasm',import.meta.url));
const wasm=new WebAssembly.Module(binary);

export function launch(name='status', {type='cmd', arg='', store=new Map(), deny=[], version='1.7.1'}={}){
  let input,reply,output,pure=false;
  const opened=[],calls=[],http=[],canceled=[];
  const mem=(p,n)=>Buffer.from(api.memory.buffer,p,n);
  const copy=(p,n,src)=>{assert.equal(src.length,n);return src.copy(mem(p,n));};
  function host(op,m){
    calls.push(op);
    if(deny.includes(op))return {t:'err',e:{k:'denied'}};
    switch(op){
      case 1: {
        const id=http.length+1;
        http.push({id,method:m.m??'GET',url:m.u,headers:m.h??[],body:m.b?.length??0});
        return {t:'req',i:id};
      }
      case 2:
        canceled.push(m.i);
        return {t:'ok'};
      case 20: // Read key
        return store.has(m.k)?{t:'ob',v:store.get(m.k)}:{t:'ob'};
      case 21: // Save preference
        for(const {k,v} of m.o){assert(Buffer.isBuffer(v));store.set(k,v);}
        return {t:'rev',v:1};
      case 40: // Record an open request without following it.
        opened.push(m.u);
        return {t:'ok'};
      default: assert.fail('Unexpected host call '+op);
    }
  }
  const api=new WebAssembly.Instance(wasm,{env:{
    plugin_input_read:(p,n)=>copy(p,n,input),
    plugin_output_write:(p,n)=>{output=Buffer.from(mem(p,n));},
    plugin_host_reply:(p,n)=>copy(p,n,reply),
    plugin_host_call(op,p,n){
      assert(!pure,'Side effects during rendering');
      const message=decode(Buffer.from(mem(p,n)));
      reply=encode(host(op,message));
      return reply.length;
    }
  }}).exports;
  api.__wasm_call_ctors();
  assert.equal(api.plugin_abi_version(),1);
  const tr={t:type,n:name};
  if(type==='cmd'&&arg)tr.a=arg;
  input=encode({tr,pl:{s:'coffee',v:version},env:{p:'macos',th:'dark'},now:1780000000000,mono:100});
  const handle=api.plugin_init(input.length);
  assert(handle!==0n,output?.toString());
  function view(){
    pure=true;output=null;
    const result=api.plugin_view(handle,0);
    pure=false;
    assert.equal(result,0,output?.toString());
    return decode(output);
  }
  function send(event){
    input=encode(event);output=null;
    const result=api.plugin_update(handle,input.length);
    assert.equal(result,1,output?.toString());
    return view();
  }
  function rows(){return view().sc?.flatMap(s=>s.it??[])??[];}
  function act(id){
    const row=rows().find(r=>r.i===id);
    assert(row,'Missing row '+id);
    return send({t:'action',i:row.a[0].i,m:row.i});
  }
  function primary(){
    const detail=view();
    assert.equal(detail.t,'detail');
    return send({t:'action',i:detail.a[0].i});
  }
  function respond(json,status=200,id=http.at(-1).id){
    return send({t:'hdone',i:id,ok:{s:status,b:Buffer.from(typeof json==='string'?json:JSON.stringify(json))}});
  }
  return {calls,opened,store,view,send,rows,act,primary,http,canceled,respond};
}
