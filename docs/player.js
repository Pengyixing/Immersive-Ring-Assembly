'use strict';
const repo = 'https://github.com/Pengyixing/Immersive-Ring-Assembly';
const byId = id => document.getElementById(id);
const video = byId('film');
const start = byId('play');
const revision = '0798a8a0';
function asset(id,ext){
 const path=(ext==='jpg'?'images/':'media/')+id+'.'+ext;
 return id==='inside-the-ring' && location.protocol!=='file:' ? path+'?v='+revision : path;
}
const catalog = [
 ['inside-the-ring',177,'Inside the ring','沉浸式管片拼装','macOS · visionOS · XREAL',
 'Can the key look aligned and still be 1.434 m short? Watch the three-axis check, follow the gripper and see how a synthetic trial separates command latency, video delay and motion feedback.',
 '正面看似对齐，为什么还差 1.434 米？从模型三轴对位、手柄震动到 XREAL 独立同看，跟随举重钳完成一环。最后用一条合成记录，分清指令回执、画面延迟和动作反馈。'],
 ['cutaway',54,'The ring in cutaway','剖面看一环','macOS',
 'Track one segment at a time from the overhead hoist to the trolley. The ring diagram shows the occupied seats and the shrinking opening at the crown.',
 '沿剖面追踪吊机卸片和小车送片。环位图记录已装块位，拱顶的缺口逐片缩小。'],
 ['walkway',36,'Walkway alignment','走台观察与对位','visionOS',
 'Compare the left and right walkways. A change in viewpoint reveals the joint while the axial, radial and angular readouts stay in the same model coordinates.',
 '在左右走台之间切换，观察取片和回转。站位改变后，轴向、半径、回转读数仍采用同一套模型坐标。'],
 ['manual-control',41,'Hands and gripper','双手与举重钳','visionOS',
 'Replayed hand inputs show a manual approach to A1, followed by a separate automatic demo in which the left hand moves and the right hand pauses playback.',
 '前半段用手势输入回放演示自由操钳、接近 A1 和对孔。后半段切入自动演示，左手移动观察位置，右手控制暂停与继续。'],
 ['free-view',29,'Move during playback','演示中自由漫游','visionOS',
 'Approach the pin, orbit the gripper and look up at the crown. Moving the observer leaves the assembly timeline free to continue.',
 '靠近锁销，绕钳检查，再抬头观察封顶。演示会在换站和漫游时继续播放。'],
 ['key-segment',27,'The final K segment','K 块封顶','macOS',
 'Look for the K marking. The narrow key travels on its own, rotates toward the crown and slides axially between the two adjacent segments.',
 '找到带 K 标记的封顶块。它独立进场，转到拱顶，再沿隧道轴向嵌入两片邻接块之间。'],
 ['shared-view',24,'Same station, separate views','同一站位，独立转头','XREAL · Unity',
 'The viewer renderer switches between Native, Wide and Overview at a fixed station. A simulated head turn then looks along both railings. This clip shows the renderer output, not footage through the lenses.',
 '固定取片位，依次切换原生、广角、全览。随后模拟同看者左右转头，观察两侧栏杆。画面由接收端 Unity 渲染，未通过镜片实拍。']
];
const chapters=[
 [5,'Three axes','三轴偏差'],[20,'360° view','现场全景'],[41,'Gripper','手动控钳'],
 [59,'Haptics','震动提示'],[67,'Pause','暂停检查'],[91,'XREAL','独立同看'],
 [108,'The key','K 块封顶'],[115,'Axial gap','轴向差值'],[128,'Review','试验复盘'],[156,'P95','时延统计']
];
const gallery=[['walkway-panel','A1 from the left walkway','从左侧走台观察 A1'],['sense','Gripper mode and the alignment target','控钳模式与对位目标'],['complete','Ten seated segments with the key at the crown','十片合环，K 块位于拱顶']];
let lang='en', index=-1;
const zh=()=>lang==='zh';
const tr=(e,c)=>zh()?c:e;
const time=n=>Math.floor(n/60)+':'+String(n%60).padStart(2,'0');
const el=(tag,txt)=>{const item=document.createElement(tag);if(txt)item.textContent=txt;return item};
const image=(id,alt)=>{const im=el('img');im.src=asset(id,'jpg');im.alt=alt;return im};
function jump(t){
 function seek(){video.currentTime=t;play()}
 if(video.readyState>=1)seek();else video.addEventListener('loadedmetadata',seek,{once:true});
}
function play(){
 video.play().catch(()=>{if(video.paused)start.hidden=false});
}
function mark(){
 let active=-1;
 chapters.forEach(([s],i)=>{if(s<=video.currentTime)active=i});
 Array.from(byId('markers').children).forEach((c,i)=>c.setAttribute('aria-current',String(active===i)));
}
function localize(){
 document.documentElement.lang=tr('en','zh-CN');
 byId('brand').textContent=tr('Immersive assembly','沉浸式拼装');
 byId('language').textContent=tr('中文','English');
 byId('language').lang=tr('zh-CN','en');
 byId('repository').href=repo+tr('','/blob/main/README.zh-CN.md');
 byId('browse').textContent=tr('Film library','视频目录');
 byId('stills').textContent=tr('From the visionOS simulator','visionOS 模拟器画面');
 byId('credit').textContent=tr('Training model · Synthetic trial data · Original score · AI English narration in the overview','模拟训练 · 复盘数据为合成示例 · 原创配乐 · 介绍片采用 AI 英文配音');
 byId('script').textContent=tr('Transcript ↗','双语文稿 ↗');
 byId('markers').setAttribute('aria-label',tr('Chapters','介绍片章节'));
 byId('error').textContent=tr('Unable to play here. Try the MP4 link above.','播放失败，请尝试上方的 MP4 链接。');
 byId('photos').replaceChildren(...gallery.map(([id,e,c])=>{
  const link=el('a'),fig=el('figure');
  link.href='images/'+id+'.jpg';
  fig.append(image(id,''),el('figcaption',tr(e,c)+' ↗'));
  link.append(fig);return link;
 }));
 byId('list').replaceChildren(...catalog.map(([id,length,e,c,device],i)=>{
  const b=el('button'), text=el('span');
  b.className='clip';b.type='button';text.append(el('strong',tr(e,c)),el('small',device+' · '+time(length)));
  b.append(image(id,''),text);
  b.onclick=()=>{if(i!==index)load(i,true);else play(); if(matchMedia('(max-width:960px)').matches)byId('title').scrollIntoView({block:'start'})};
  return b;
 }));
}
function url(save){
 const u=new URL(location.href);
 u.searchParams.set('film',catalog[index][0]);
 u.searchParams.set('lang',lang);
 u.searchParams.delete('t');
 if(location.protocol!=='file:')history[save?'pushState':'replaceState']({},'',u);
}
function load(i,run=false){
 const changed=index!==i;
 index=i;
 const [id,len,e,c,platform,about,aboutCN]=catalog[i];
 const text=tr(e,c);
 byId('title').textContent=text;
 document.title=text+' · TSJY';
 byId('label').textContent=(i===0?tr('Overview film','介绍片'):tr('Short film','短片'))+'   /   '+time(len);
 byId('summary').textContent=tr(about,aboutCN);
 byId('source').textContent=i===0?tr('English audio · EN + 中文 captions','英文配音 · 中英双语字幕'):platform+'   /   '+tr('EN + 中文','中英双语');
 byId('srt').hidden=i!==0;
 byId('srt').href='transcripts/inside-the-ring.en.srt'+(location.protocol==='file:'?'':'?v='+revision);
 byId('srt').textContent=tr('↓ English SRT','↓ 英文字幕');
 byId('file').href=asset(id,'mp4');
 byId('script').href=repo+'/blob/main/docs/transcripts/'+id+'.md';
 start.setAttribute('aria-label',tr('Play ','播放')+text);
 if(changed){
  if(video.getAttribute('src')!==asset(id,'mp4')){
   video.pause();video.poster=asset(id,'jpg');
   video.src=asset(id,'mp4');video.load();
  }
  byId('error').hidden=!video.error;
  start.hidden=false;
 }
 Array.from(byId('list').children).forEach((b,n)=>b.setAttribute('aria-current',String(n===index)));
 byId('markers').replaceChildren(...(i===0?chapters:[]).map(([t,a,b])=>{
  const btn=el('button'), stamp=el('span',time(t));
  stamp.className='stamp'; btn.type='button';btn.append(stamp,tr(a,b));btn.onclick=()=>jump(t);return btn;
 }));
 mark();if(run){url(true);play()}
}
function sync(){
 const params=new URLSearchParams(location.search);
 lang=params.get('lang')==='zh'?'zh':'en';
 const i=Math.max(0,catalog.findIndex(([id])=>id===params.get('film')));
 localize();load(i);
 const t=Number(params.get('t'));
 if(t>0 && t<catalog[i][1])video.currentTime=t;
}
start.onclick=play;
video.onplaying=()=>start.hidden=true;
video.onended=()=>start.hidden=false;
video.onerror=()=>{start.hidden=true;byId('error').hidden=false};
video.ontimeupdate=mark;
byId('language').onclick=()=>{lang=tr('zh','en');localize();load(index);url(false)};
window.onpopstate=sync;
sync();
