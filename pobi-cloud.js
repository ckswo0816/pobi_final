// POBI 징검다리 노트 - Supabase 연결 (회원, 커뮤니티, 기록을 서버에 저장)
// 공개 키(publishable)는 원래 사이트 코드에 들어가는 값이에요. 비밀 키(secret, service_role)는 절대 넣지 마세요.
const POBI_CFG={
 url:'https://riawwretzokwwqpzwamq.supabase.co',
 key:'sb_publishable_hNixbsFq_JOyiVSNHFEMhQ__Mg4RoKR'
};
const SB=(typeof supabase!=='undefined'&&POBI_CFG.url&&POBI_CFG.key)?supabase.createClient(POBI_CFG.url,POBI_CFG.key,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}}):null;

const CL={
 on:!!SB,
 uid:null,
 admin:false,
 nb:[],          // 이웃이 공개한 화분 [{la,ln,pids}]
 ready:false,
 // 서버 오류를 사람이 읽을 수 있는 말로
 msg(e){if(!e)return '';const m=e.message||String(e);
  if(/Invalid login credentials/i.test(m))return '이메일 또는 비밀번호가 맞지 않아요.';
  if(/Email not confirmed/i.test(m))return '메일함에서 인증 메일의 링크를 먼저 눌러 주세요.';
  if(/already registered|already been registered/i.test(m))return '이미 가입된 이메일이에요. 로그인해 주세요.';
  if(/rate limit|too many/i.test(m))return '요청이 너무 많아요. 잠시 후 다시 시도해 주세요.';
  if(/duplicate key|profiles_nick_key/i.test(m))return '이미 다른 사람이 쓰는 닉네임이에요.';
  if(/row-level security/i.test(m))return '권한이 없거나 이용이 정지된 계정이에요.';
  if(/Failed to fetch|NetworkError/i.test(m))return '인터넷 연결을 확인해 주세요.';
  return m},
 // 내 기록 전체를 서버에서 다시 불러와 S에 채움
 async pullMine(){
  if(!SB||!CL.uid)return;
  const u=CL.uid;
  let [pr,po,lg,at,td,le,od,sb,ad,pl,pk,qq]=await Promise.all([
   SB.from('profiles').select('*').eq('id',u).maybeSingle(),
   SB.from('pots').select('id,pid,last,name').eq('user_id',u).order('id'),
   SB.from('insect_logs').select('id,d,pn,ins,memo,img').eq('user_id',u).order('id'),
   SB.from('attendance').select('d').eq('user_id',u).order('d'),
   SB.from('todo_logs').select('kind').eq('user_id',u).eq('d',today()),
   SB.from('point_ledger').select('d,why,p,key').eq('user_id',u).order('id'),
   SB.from('orders').select('d,item_name,cost,status').eq('user_id',u).order('id'),
   SB.from('subscriptions').select('*').eq('user_id',u).maybeSingle(),
   SB.rpc('is_admin'),
   SB.from('plant_logs').select('id,d,kind,pot_id,pn,memo,img').eq('user_id',u).order('id'),
   SB.from('perks').select('name,status,created_at').eq('user_id',u).order('id'),
   SB.rpc('my_quests')]);
  // 화분 이름 칸이 아직 DB에 없으면(schema.sql 실행 전) 이름 없이 다시 불러옴
  if(po.error)po=await SB.from('pots').select('id,pid,last').eq('user_id',u).order('id');
  const p=pr.data;if(!p)return;
  const email=(CL.session&&CL.session.user&&CL.session.user.email)||'';
  S.user={id:u,nick:p.nick,email,dong:p.dong||'',loc:p.loc_ok,joined:p.joined,banned:p.banned};
  S.guest=false;
  S.env={space:p.space,floor:p.floor,sun:p.sun,lvl:p.lvl,season:(S.env&&S.env.season)||'전체'};S.skin=p.skin;
  S.pos=p.pos_la!=null?{la:p.pos_la,ln:p.pos_ln}:null;S.posPublic=p.pos_public;
  S.pots=(po.data||[]).filter(o=>plant(o.pid)).map(o=>({id:o.id,pid:o.pid,last:o.last,name:o.name||null}));
  S.logs=(lg.data||[]).map(l=>({id:l.id,date:l.d,pn:l.pn,ins:l.ins,memo:l.memo||'',img:l.img||undefined}));
  S.plogs=(pl.data||[]).map(l=>({id:l.id,date:l.d,kind:l.kind||'free',pot:l.pot_id,pn:l.pn,memo:l.memo||'',img:l.img||undefined}));
  S.att=(at.data||[]).map(x=>x.d);
  const keys=new Set((le.data||[]).map(x=>x.key));
  S.qlist=Array.isArray(qq.data)?qq.data:null;S.qday=today();
  const done={},paid={};(td.data||[]).forEach(x=>done[x.kind]=1);todayQ().forEach(x=>{if(keys.has(`todo:${today()}:${x.k}`))paid[x.k]=1});
  S.todo={date:today(),done,paid};
  S.pts=(le.data||[]).map(x=>({date:x.d,why:x.why,p:x.p}));
  S.spent=(od.data||[]).filter(o=>o.status!=='취소').map(o=>({date:o.d,item:o.item_name,cost:o.cost,status:o.status}));
  const s=sb.data;S.sub=s&&s.active?{start:s.start,first:s.first,cyc:s.cyc,term:s.term||3,pot:s.pot!==false,nut:s.nut,can:s.can,price:s.price,addr:s.addr,addr2:s.addr2||'',memo:s.memo,name:s.name,phone:s.phone,paidM:s.paid_m}:null;
  S.flags={log:keys.has('firstlog')?1:0,post:keys.has('firstpost')?1:0,cmt:keys.has('firstcmt')?1:0,kit:keys.has('kit')?1:0};
  S.gifts=(pk.data||[]).map(x=>({date:String(x.created_at).slice(0,10),name:x.name,status:x.status}));
  CL.admin=!!ad.data;
  CL.saveCache();
 },
 // 새로고침해도 로그인 화면이 바로 보이도록, 내 정보 일부를 이 기기에 잠깐 저장 (사진은 빼고)
 CACHE:'pobi_cloud_cache',
 saveCache(){try{if(!CL.uid||!S.user)return;const c=Object.assign({},S,{posts:[],logs:(S.logs||[]).map(l=>Object.assign({},l,{img:undefined})),plogs:(S.plogs||[]).map(l=>Object.assign({},l,{img:undefined}))});localStorage.setItem(CL.CACHE,JSON.stringify({uid:CL.uid,admin:CL.admin,S:c}))}catch(e){}},
 loadCache(){try{return JSON.parse(localStorage.getItem(CL.CACHE)||'null')}catch(e){return null}},
 clearCache(){try{localStorage.removeItem(CL.CACHE)}catch(e){}},
 hasSession(){try{const ref=new URL(POBI_CFG.url).hostname.split('.')[0];return !!localStorage.getItem(`sb-${ref}-auth-token`)}catch(e){return false}},
 // 커뮤니티 글 목록 (비회원도 읽기 가능)
 async pullFeed(){
  if(!SB)return;
  // 커뮤니티는 회원만: 로그인 전에는 서버에서 글을 받지 않음
  if(!CL.uid){S.posts=[];return}
  const [ps,cs,lk]=await Promise.all([
   SB.from('post_feed').select('*').order('id',{ascending:false}).limit(200),
   SB.from('comments').select('id,post_id,parent_id,user_id,nick,text,hidden,created_at').order('id').limit(2000),
   CL.uid?SB.from('post_likes').select('post_id').eq('user_id',CL.uid):Promise.resolve({data:[]})]);
  if(ps.error){console.warn(ps.error);return}
  const mine=new Set((lk.data||[]).map(x=>x.post_id)),d=t=>t?String(t).slice(0,10):'';
  const vis=x=>!x.hidden||CL.admin;
  const cm=(cs.data||[]).filter(vis);
  // 작성자 등급 뱃지
  const uids=[...new Set([...(ps.data||[]).map(p=>p.user_id),...cm.map(c=>c.user_id)].filter(Boolean))];
  const B=new Map();if(uids.length){const r=await SB.rpc('badges',{uids});(r.data||[]).forEach(x=>B.set(x.id,{skin:x.skin,g:x.g,st:x.st}))}
  S.posts=(ps.data||[]).filter(vis).map(p=>({id:p.id,nick:p.nick,topic:p.topic,text:p.text,img:p.img||undefined,likes:p.likes,views:p.views,
   b:B.get(p.user_id),liked:mine.has(p.id),date:p.is_example?'예시':d(p.created_at),mine:!!CL.uid&&p.user_id===CL.uid,hidden:p.hidden,
   cm:cm.filter(c=>c.post_id===p.id&&!c.parent_id).map(c=>({id:c.id,b:B.get(c.user_id),nick:c.nick,text:c.text,date:d(c.created_at),mine:!!CL.uid&&c.user_id===CL.uid,
    re:cm.filter(r=>r.parent_id===c.id).map(r=>({id:r.id,b:B.get(r.user_id),nick:r.nick,text:r.text,date:d(r.created_at),mine:!!CL.uid&&r.user_id===CL.uid}))}))}));
 },
 async pullMap(){
  if(!SB)return;
  const {data}=await SB.rpc('public_pots');
  CL.nb=(data||[]).map(x=>({la:x.la,ln:x.ln,pids:(x.pids||[]).filter(id=>plant(id))})).filter(x=>x.pids.length);
 }
};
