'use strict';
const repo = 'https://github.com/Pengyixing/Immersive-Ring-Assembly';
const byId = id => document.getElementById(id);
const video = byId('film');
const start = byId('play');
const revision = '563b6d4b';
function asset(id,ext){
 const path=(ext==='jpg'?'images/':'media/')+id+'.'+ext;
 return id==='inside-the-ring' && location.protocol!=='file:' ? path+'?v='+revision : path;
}
const catalog = [
 ['inside-the-ring',158,'Inside the Ring','沉浸式管片拼装','Mac · Vision Pro · XREAL',
 'The key segment looks aligned from the front, yet it still has 1.434 m to travel. See the operator and the XREAL observer check different angles. Once the ring closes, see how the Mac builds the backdrop and which machine signals are still needed.',
 '正面看似对齐，K 块沿轴向还差 1.434 米。操作员用 Vision Pro 盯住锁销，复核员用 XREAL 转头检查另一侧拼缝。十片合环后，片尾展示 Mac 如何生成点云背景，以及真机同步还需要哪些反馈。'],
 ['cutaway',54,'Full-ring cutaway','整环剖面','macOS',
 'Track one segment at a time from the overhead hoist to the trolley. The ring diagram shows the occupied seats and the shrinking opening at the crown.',
 '沿剖面追踪吊机卸片和小车送片。环位图记录已装块位，拱顶的缺口逐片缩小。'],
 ['walkway',36,'Walkway alignment','走台对位','visionOS',
 'Compare the left and right walkways. A change in viewpoint reveals the joint while the axial, radial and angular readouts stay in the same model coordinates.',
 '在左右走台之间切换，观察取片和回转。站位改变后，轴向、半径、回转读数仍采用同一套模型坐标。'],
 ['manual-control',41,'Manual gripper control','手动控钳','visionOS',
 'Replayed hand inputs show a manual approach to A1, followed by a separate automatic demo in which the left hand moves and the right hand pauses playback.',
 '前半段用手势输入回放演示自由操钳、接近 A1 和对孔。后半段切入自动演示，左手移动观察位置，右手控制暂停与继续。'],
 ['free-view',29,'Free movement','自由漫游','visionOS',
 'Approach the pin, orbit the gripper and look up at the crown. Moving the observer leaves the assembly timeline free to continue.',
 '靠近锁销，绕钳检查，再抬头观察封顶。演示会在换站和漫游时继续播放。'],
 ['key-segment',27,'Key insertion','K 块封顶','macOS',
 'Look for the K marking. The narrow key travels on its own, rotates toward the crown and slides axially between the two adjacent segments.',
 '找到带 K 标记的封顶块。它独立进场，转到拱顶，再沿隧道轴向嵌入两片邻接块之间。'],
 ['shared-view',24,'Independent views','协同复核','XREAL · Unity',
 'A read-only observer checks both sides from the operator’s station. Compare Native, Wide and Overview. The Unity receiver simulates the head turn.',
 '复核员在操作员的同一站位独立转头，查看两侧走台。比较原生、广角、全览三档取景。转头画面由只读接收端在 Unity 中模拟。']
];
const chapters=[
 [0,'Opening','开场'],
 [5,'Three axes','三轴偏差'],
 [20,'Fixed camera','固定机位'],
 [33,'Delivery','逐片送片'],
 [41,'Gripper control','手动控钳'],
 [59,'Haptics','振动提示'],
 [67,'Pin alignment','锁销对位'],
 [91,'XREAL observer','协同复核'],
 [108,'Key insertion','K 块封顶'],
 [115,'Axial gap','轴向归零'],
 [128,'Panorama to model','全景点云'],
 [141,'PLC sync goals','真机同步展望']
];
const gallery=[['walkway-panel','A1 from the left walkway','从左侧走台观察 A1'],['sense','Gripper mode and the alignment target','控钳模式与对位目标'],['complete','Ten seated segments with the key at the crown','十片合环，K 块位于拱顶']];
let lang='en', index=-1;
const zh=()=>lang==='zh';
const tr=(e,c)=>zh()?c:e;
const time=n=>Math.floor(n/60)+':'+String(n%60).padStart(2,'0');
const el=(tag,txt)=>{const item=document.createElement(tag);if(txt)item.textContent=txt;return item};
const image=(id,alt)=>{const im=el('img');im.src=asset(id,'jpg');im.alt=alt;return im};
function jump(t){
 function seek(){video.currentTime=t;url(false,t);play()}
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
 byId('brand').textContent=tr('Spatial teleoperation','全环空间管控');
 byId('field').textContent=tr('Field trials ↗','现场试验 ↗');
 byId('site-label').textContent=tr('01  /  Unloaded field trials','01  /  现场空载试验');
 byId('site-text').textContent=tr('One camera faced the machine. The site authorized unloaded motion only. See the Mac gateway and PLC evidence in the companion project.', '现场只有一个正面全景机位，试验只允许空载操作。Mac 网关与 PLC 联调记录见前序项目。');
 byId('model-label').textContent=tr('02  /  Offline prototype','02  /  离线全环原型');
 byId('model-text').textContent=tr('Move around the gripper, compare axial, radial and angular offsets, then install all ten segments. A second viewer can turn independently.', '绕到钳头侧面，比较轴向、半径和回转差值，逐片完成十块合环。复核员可独立转头。');
 byId('model-link').textContent=tr('Explore the model ↗','查看模型与控钳方式 ↗');
 byId('model-link').href=repo+tr('','/blob/main/README.zh-CN.md');
 byId('next-label').textContent=tr('03  /  Future synchronization','03  /  真机同步目标');
 byId('next-text').textContent=tr('Live assembly would require permission to carry a load, calibrated clearance and independent machine pose and load feedback.', '带载合环仍需现场授权、净空标定及独立的真机位姿和载荷反馈。离线确认无法证明机械到位。');
 byId('next-link').textContent=tr('Verification scope ↗','查看验证边界 ↗');
 byId('next-link').href=repo+tr('#what-would-live-synchronization-require','/blob/main/README.zh-CN.md#走向真机控态同步还缺什么');
 document.querySelector('meta[name="description"]').content=tr('Watch Inside the Ring (2 min 38 s). Inspect a hidden joint, operate the gripper and close a ten-segment ring in an offline model for Vision Pro, Mac and XREAL.','观看 2 分 38 秒的《沉浸式管片拼装》。在 Vision Pro、Mac 和 XREAL 的离线模型中绕行检查拼缝、控钳对位、协同复核，逐片完成十片合环。');
 byId('language').textContent=tr('中文','English');
 byId('language').lang=tr('zh-CN','en');
 byId('repository').href=repo+tr('','/blob/main/README.zh-CN.md');
 byId('browse').textContent=tr('Film library','视频目录');
 byId('stills').textContent=tr('From the visionOS simulator','visionOS 模拟器画面');
 byId('credit').textContent=tr('Offline prototype · Original score · AI English narration and cover artwork','离线全环原型 · 原创配乐 · AI 英文旁白与封面插画');
 byId('script').textContent=tr('Transcript ↗','双语文稿 ↗');
 byId('markers').setAttribute('aria-label',tr('Chapters','介绍片章节'));
 byId('credits-link').textContent=tr('Film credits ↗','影片与素材说明 ↗');
 byId('credits-link').href=repo+'/blob/main/NOTICES.md'+tr('#public-demonstration-materials','#中文说明');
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
function url(save,t){
 const u=new URL(location.href);
 u.searchParams.set('film',catalog[index][0]);
 u.searchParams.set('lang',lang);
 if(save||t===0)u.searchParams.delete('t');
 else if(t>0)u.searchParams.set('t',String(t));
 if(location.protocol!=='file:')history[save?'pushState':'replaceState']({},'',u);
}
function load(i,run=false){
 const changed=index!==i;
 index=i;
 const [id,len,e,c,platform,about,aboutCN]=catalog[i];
 const text=tr(e,c);
 byId('title').textContent=text;
 document.title=text+tr(' · Spatial teleoperation prototype',' · 全环空间管控原型');
 byId('label').textContent=(i===0?tr('Offline full-ring prototype','离线全环原型'):tr('Short film','短片'))+'   /   '+time(len);
 byId('summary').textContent=tr(about,aboutCN);
 byId('source').textContent=i===0?tr('English narration · EN + 中文 captions','英文旁白 · 中英双语字幕'):platform+'   /   '+tr('EN + 中文','中英双语');
 byId('srt').hidden=i!==0;
 byId('srt').href='transcripts/inside-the-ring.en.srt'+(location.protocol==='file:'?'':'?v='+revision);
 byId('srt').textContent=tr('↓ English SRT','↓ 英文字幕');
 byId('zh-srt').hidden=i!==0;
 byId('zh-srt').href='transcripts/inside-the-ring.zh-CN.srt'+(location.protocol==='file:'?'':'?v='+revision);
 byId('zh-srt').textContent=tr('↓ Chinese SRT','↓ 中文字幕');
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
 if(t>0 && t<catalog[i][1]){
  video.currentTime=t;
  mark();
 }
}
start.onclick=play;
video.onplaying=()=>start.hidden=true;
video.onended=()=>start.hidden=false;
video.onerror=()=>{start.hidden=true;byId('error').hidden=false};
video.ontimeupdate=mark;
video.onseeked=mark;
byId('language').onclick=()=>{lang=tr('zh','en');localize();load(index);url(false)};
window.onpopstate=sync;
sync();
