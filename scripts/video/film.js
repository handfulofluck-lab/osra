const LANG=new URLSearchParams(location.search).get('l')||'en',S=STR[LANG],AR=LANG=='ar',M=AR?-1:1;
document.body.dir=AR?'rtl':'ltr';
const st=document.getElementById('st');
const cl=(x,a=0,b=1)=>Math.min(b,Math.max(a,x)),P=(t,a,b)=>cl((t-a)/(b-a)),L=(a,b,p)=>a+(b-a)*p;
const eo=x=>1-(1-x)**3,eo5=x=>1-(1-x)**5,ei=x=>x**3,eio=x=>x<.5?4*x**3:1-(-2*x+2)**3/2,back=x=>x<=0?0:x>=1?1:1+2.2*(x-1)**3+1.2*(x-1)**2;
const key=(t,k,e=eio)=>{if(t<=k[0][0])return k[0][1];for(let i=1;i<k.length;i++)if(t<k[i][0])return L(k[i-1][1],k[i][1],(k[i][2]||e)((t-k[i-1][0])/(k[i][0]-k[i-1][0])));return k[k.length-1][1]};
let sd=7;const R=()=>(sd=(sd*16807)%2147483647)/2147483647,RR=(a,b)=>a+R()*(b-a);
const ic=(n,s,w=2)=>`<svg class="i" width="${s}" height="${s}" viewBox="0 0 24 24" style="stroke-width:${w}">${ICONS[n]||''}</svg>`;
const mark=(s,ring='#7FD6CB',dot='#FFB454',c='')=>`<svg class="${c}" width="${s}" height="${s}" viewBox="0 0 100 100" style="display:block"><path class="rg" d="M76 50 A26 26 0 1 1 50 24" fill="none" stroke="${ring}" stroke-width="12" stroke-linecap="round" pathLength="100"/><circle class="dt" cx="68.4" cy="31.6" r="7.5" fill="${dot}"/></svg>`;
const appIcon=`<div class="ai" style="background:#096A62">${mark('100%','#fff')}</div>`;
function el(par,html='',o={}){const d=document.createElement('div');d.className='e '+(o.c||'');d.innerHTML=html;if(o.w!=null){d.style.width=o.w+'px';d.style.marginLeft=-o.w/2+'px'}if(o.h!=null){d.style.height=o.h+'px';d.style.marginTop=-o.h/2+'px'}if(o.s)d.style.cssText+=';'+o.s;par.appendChild(d);
 if(o.auto){d._auto=1;autos.push(d)}return d}
const autos=[];
function set(d,o){const op=o.o==null?1:o.o;if(op<.004){d.style.visibility='hidden';return}d.style.visibility='visible';d.style.opacity=op>.996?'':op;
 d.style.transform=`translate3d(${(o.x||0).toFixed(2)}px,${(o.y||0).toFixed(2)}px,${(o.z||0).toFixed(2)}px) rotateX(${(o.rx||0).toFixed(3)}deg) rotateY(${(o.ry||0).toFixed(3)}deg) rotateZ(${(o.rz||0).toFixed(3)}deg) scale(${(o.s==null?1:o.s).toFixed(4)})`}
const T=[0,6.4,18.6,28.0,37.6,45.2,54.8,63.2,71.6,79.6],END=T[9];
const CUES=[];const cue=(t,n,v=1,p=0)=>CUES.push([+t.toFixed(3),n,v,p]);
const scenes=[],caps=[];
function scene(i,upd,pre=0,post=0){const d=document.createElement('div');d.className='sc';st.appendChild(d);scenes.push({d,a:T[i]-pre,b:T[i+1]+post,t0:T[i],upd});return d}
function cap(i,str,x,y,w,a,b,o={}){const d=document.createElement('div');d.className='cap';const al=o.al||'start';
 d.style.cssText=`left:${al=='center'?(AR?1920-x-w:x):(AR?1920-x-w:x)}px;top:${y}px;width:${w}px;text-align:${al};font-size:${o.fs||92}px;color:${o.col||'#fff'};${o.st||''}`;
 let acc=false,ws=[];str.split(' ').forEach(q=>{let s=q;if(s.startsWith('*')){acc=true;s=s.slice(1)}let e=false;if(s.endsWith('*')){e=true;s=s.slice(0,-1)}ws.push(`<span class="w"><span style="${acc?`color:${o.acc||'#FFB454'}`:''}">${s}</span></span>`);if(e)acc=false});
 d.innerHTML=ws.join(' ');document.body.insertBefore(d,document.getElementById('wipeA'));caps.push({d,ws:[...d.querySelectorAll('.w>span')],a:T[i]+a,b:T[i]+b,o});return d}
function chip(i,str,x,y,a,b,k=''){const d=document.createElement('div');d.className='lab '+k;d.textContent=str;d.style.cssText=`position:absolute;top:${y}px;${AR?'right':'left'}:${x}px`;document.body.insertBefore(d,document.getElementById('wipeA'));caps.push({d,ws:[],a:T[i]+a,b:T[i]+b,chip:1})}
function note(i,str,a,b,col,side){const d=document.createElement('div');d.className='note';d.textContent=str;if(col)d.style.color=col;if(side)d.style.cssText+=`;${AR?'right:190px;left:auto':'left:190px;right:auto'};width:780px;text-align:start;bottom:56px;line-height:1.45`;document.body.insertBefore(d,document.getElementById('wipeA'));caps.push({d,ws:[],a:T[i]+a,b:T[i]+b,note:1})}
function phone(par,html,scr=''){const d=el(par,'',{w:460,h:940,c:'ph'});let s='';for(let k=9;k>0;k--)s+=`<div class="ly" style="transform:translateZ(${-k*3}px);background:${k==9?'#1b282d':k%2?'#33464d':'#2c3d44'}"></div>`;
 d.innerHTML=s+`<div class="fr"></div><div class="sn" style="${scr}">${html}</div>`;d.sn=d.querySelector('.sn');return d}
const sbar=(time,col)=>`<div class="sb" style="color:${col}"><span>${time}</span><span class="c"></span><span class="r">${ic('signal',19,2.4)}${ic('wifi',19,2.4)}${ic('battery-full',22,2.2)}</span></div>`;
const q=(d,s)=>d.querySelector(s);
const shake=(t,t0,n=.55,a=9)=>t>t0&&t<t0+n?Math.sin((t-t0)*95)*a*(1-(t-t0)/n):0;

/* ============ 1. storm ============ */
{const it=[];const u=t=>t;
const d=scene(0,(t)=>{
 const slow=key(t,[[0,0],[1.2,1500],[3.7,4300],[4.4,4560],[5.5,4660],[6.4,4700]],x=>x);
 const v=slow+ (t<4.4?0:0);
 const fr=P(t,4.1,4.6);const dive=ei(P(t,5.55,6.4));
 set(d,{rz:Math.sin(t*.5)*1.6,ry:M*Math.sin(t*.4)*3});
 it.forEach((b,i)=>{let z=b.z+v;const near=P(z,900,500),far=P(z,-5600,-4200);
  const pf=1800/(1800-Math.min(z,1200)),bx=b.x*pf,by=b.y*pf;const ctr=1-P(Math.abs(bx),620,900),cty=1-P(Math.abs(by),110,210);let o=near*far*(1-.78*fr)*(1-dive)*(1-.86*ctr*cty);set(b.d,{x:b.x+Math.sin(t*.8+i)*14,y:b.y+Math.cos(t*.7+i*2)*12,z,rx:b.rx,ry:b.ry+Math.sin(t*.6+i)*4,rz:b.rz,o})});
 const bz=bad.z+v,ap=P(t,3.9,4.5);
 set(bad.d,{x:L(bad.x,0,eio(P(t,4.1,5.2))),y:L(bad.y,80,eio(P(t,4.1,5.2)))*(1-dive),z:L(bz,120,eio(P(t,4.1,5.2)))+dive*1720,rz:shake(t,4.45,.6,2.4),s:1+.06*Math.sin(t*9)*ap*(1-dive)});
 badB.style.background=ap>.02?`rgb(${L(29,125,ap)},${L(43,22,ap)},${L(49,29,ap)})`:'';badB.style.borderColor=`rgb(${L(53,255,ap)},${L(71,139,ap)},${L(79,124,ap)})`;badB.style.boxShadow=`0 0 ${90*ap}px rgba(255,90,80,${.75*ap})`;badB.style.color=`rgb(${L(207,255,ap)},${L(220,255,ap)},${L(224,255,ap)})`;
});
const kinds=['','t','','a',''];const icn=['message-circle','camera','music','clapperboard','gamepad-2','headphones','search','image','bell','video'];
for(let i=0;i<74;i++){let x,y;do{x=RR(-1900,1900);y=RR(-1050,1050)}while(Math.abs(x)<520&&Math.abs(y)<230);
 const tx=i%3==2?`<div class="tile flat" style="width:150px;height:150px;border-radius:38px;box-shadow:none;background:${['#0b5f57','#22343c','#5b4a20','#1d3f63','#4b2b57'][i%5]};color:#eafffb">${ic(icn[i%10],72,1.8)}</div>`:`<div class="sbub ${kinds[i%5]}">${S.storm[i%S.storm.length]}</div>`;
 it.push({d:el(d,tx,{c:'flat',s:'translate:-50% -50%'}),x,y,z:-RR(0,1)*5200+300,rx:RR(-10,10),ry:RR(-26,26),rz:RR(-7,7)})}
const badD=el(d,`<div class="sbub" style="font-size:44px;padding:28px 46px;border-width:3px">${S.stormBad}</div>`,{c:'flat',s:'translate:-50% -50%;padding:160px'});const badB=badD.firstChild,bad={d:badD,x:-420*M,y:-250,z:-5300};
cap(0,S.h1a,160,455,1600,.35,2.35,{al:'center',fs:112,cx:1});cap(0,S.h1b,160,455,1600,2.5,4.0,{al:'center',fs:112});cap(0,S.h1c,160,235,1600,4.45,5.75,{al:'center',fs:112,acc:'#FF8B7C'});
cue(0,'whoosh_long',.8);cue(.35,'text',.5);for(let i=0;i<9;i++)cue(.5+i*.4+(i%3)*.07,'fly',.35+.1*(i%3),i%2?-.6:.6);cue(2.5,'text',.5);cue(4.15,'stop',1);cue(4.45,'alarmlow',.9);cue(5.5,'dive',1)}

/* ============ 2. message ============ */
{const LW=434;
const d=scene(1,(t)=>{
 const tap=7.35;
 set(d,{x:0});
 // child phone
 const inn=eo5(P(t,-.1,1.0));const mv=eio(P(t,5.3,6.2)),out=ei(P(t,7.7,8.5));
 set(A,{x:M*(L(-520,-560,mv)-out*1500),y:L(1200,0,inn)+Math.sin(t*1.1)*8,z:L(-600,-50,inn)-mv*70+eio(P(t,3.3,4.2))*50*(1-mv),rx:L(38,2,inn)+Math.sin(t*.8)*1.5,ry:M*(L(52,20,inn)+Math.sin(t*.7)*4+mv*8+out*50),rz:M*L(-10,-1.5,inn)+shake(t,3.35,.3,.7)});
 [[m1,.55,0],[m2,1.2,1],[m3,2.1,0],[lk,2.3,0],[m4,3.3,0]].forEach(([m,a])=>{const p=back(P(t,a,a+.32));m.style.opacity=P(t,a,a+.12);m.style.transform=`translateY(${(1-p)*36}px) scale(${.7+.3*p})`});
 typ.style.opacity=(t>1.55&&t<2.1)||(t>2.7&&t<3.3)?1:0;typ.style.top=t<2.2?'330px':'616px';[...typ.children].forEach((c,i)=>c.style.transform=`translateY(${Math.sin(t*12-i*.9)*4}px)`);
 // scan
 const sc=P(t,4.05,4.75);scan.style.top=L(-160,960,eio(sc))+'px';scan.style.opacity=sc>0&&sc<1?1:0;
 const dim=P(t,4.4,4.8);dimr.style.opacity=.66*dim;m4.style.visibility=t>4.6?'hidden':'visible';
 // lifted bubble
 const li=back(P(t,4.6,5.1)),sh=ei(P(t,5.75,6.15));
 set(lift,{x:M*L(0,40,li)+M*sh*320,y:L(0,-30,li)-sh*140,z:L(2,170,li)+sh*120,s:L(1,1.32,li)*(1-sh),rz:shake(t,4.75,.4,1.5),o:t>4.6&&t<6.15?1:0});
 set(tag,{x:M*30,y:34,z:190+Math.sin(t*2)*4,s:back(P(t,5.0,5.35))*(1-sh),o:t>5.0&&t<6.12?1:0});
 // orb
 for(let k=0;k<tr.length;k++){const p=eio(P(t-k*.018,5.95,6.55));const x=L(-330,430,p),y=L(-30,-150,p)-Math.sin(p*Math.PI)*330,z=200;set(tr[k],{x:M*x,y,z,s:(1-k/tr.length),o:t>5.95&&p<1&&t<6.75?(1-k/tr.length)*.9:0})}
 // parent phone
 const pi=eo5(P(t,5.4,6.5)),z2=eio(P(t,tap,8.5));
 set(B,{x:M*(L(1500,430,pi)+z2*-25),y:Math.sin(t*1.0+1)*7+shake(t,6.55,.6,7)*.4+z2*165-eio(P(t,9.6,10.4))*225,z:L(-300,-60,pi)+z2*430,rx:Math.sin(t*.6)*1.5,ry:M*(L(-60,-20,pi)+z2*8+Math.sin(t*.65)*3),rz:M*1.5+shake(t,6.55,.6,2.2)});
 B.style.translate=`0 ${-ei(P(t,11.75,12.2))*1500}px`;const n=back(P(t,6.55,6.95)),ex=eio(P(t,tap+.05,tap+.5));
 set(nt,{y:L(-250,-150,n),z:70+Math.sin(t*2)*3,s:L(.6,1.1,n)*(1+ex*.05)-.05*Math.sin(P(t,tap-.15,tap+.1)*Math.PI),o:P(t,6.55,6.7)*(1-P(t,tap+.02,tap+.2))});
 dt.style.clipPath=`inset(${L(270,0,ex)}px ${L(20,0,ex)}px ${L(520,0,ex)}px ${L(20,0,ex)}px round ${L(30,52,ex)}px)`;dt.style.opacity=P(t,tap,tap+.12);
 [...dt.querySelectorAll('.s')].forEach((c,i)=>{const a=[7.6,7.72,7.9,8.15,8.6,9.7,9.9,10.1,10.3][i],p=eo(P(t,a,a+.45));c.style.opacity=p;c.style.transform=`translateY(${(1-p)*40}px)`});
 fl.style.boxShadow=`0 0 0 ${4+Math.sin(t*6)*2*P(t,8.6,9)}px rgba(163,36,43,${.35*P(t,8.6,8.9)*(1-P(t,9.6,9.9))})`;
 set(rip,{x:0,y:-150,z:120,s:.2+P(t,tap-.12,tap+.35)*2,o:t>tap-.12?.7*(1-P(t,tap,tap+.35)):0});
},0,.0);
const A=phone(d,`${sbar('16:41','#e9eff1')}
 <div style="position:absolute;inset:0;background:#111b20"></div>
 <div style="position:absolute;left:0;right:0;top:0;height:138px;background:#1a272d;padding:62px 20px 0;display:flex;gap:14px;align-items:center;color:#e9eff1"><div style="transform:scaleX(${M})">${ic('arrow-left',28)}</div><div class="av" style="width:50px;height:50px;font-size:23px">${S.friend[0]}</div><div><div style="font-size:25px;font-weight:600;line-height:1.2">${S.friend}</div><div style="font-size:16px;color:#7FD6CB">${S.online}</div></div><div style="margin-inline-start:auto;display:flex;gap:22px;opacity:.75">${ic('phone',25)}${ic('video',27)}</div></div>
 <div class="bub in" id="m1" style="top:166px;inset-inline-start:18px">${S.m1}</div><div class="bub out" id="m2" style="top:240px;inset-inline-end:18px">${S.m2}</div>
 <div class="bub in" id="m3" style="top:330px;inset-inline-start:18px">${S.m3}</div>
 <div class="bub in" id="lk" style="top:408px;inset-inline-start:18px;padding:12px;width:330px;white-space:normal"><div style="height:74px;border-radius:14px;background:linear-gradient(120deg,#46324d,#7a3e8e 60%,#c96a12);display:flex;align-items:center;justify-content:center;color:#fff">${ic('link',34)}</div><div style="font-size:21px;font-weight:600;margin:9px 6px 2px">${S.link}</div><div style="height:12px;width:130px;border-radius:6px;background:#51646d;margin:7px 6px 5px"></div></div>
 <div class="bub in" id="typ" style="padding:17px 20px;inset-inline-start:18px;display:flex;gap:7px"><i style="width:11px;height:11px;border-radius:50%;background:#9fb1b9"></i><i style="width:11px;height:11px;border-radius:50%;background:#9fb1b9"></i><i style="width:11px;height:11px;border-radius:50%;background:#9fb1b9"></i></div>
 <div class="bub in" id="m4" style="max-width:none;top:616px;inset-inline-start:18px;font-size:25px;font-weight:600">${S.m4}</div>
 <div style="position:absolute;left:16px;right:16px;bottom:24px;height:62px;border-radius:34px;background:#1f2d34;display:flex;align-items:center;justify-content:space-between;padding:0 22px;color:#7d9099">${ic('smile',28)}${ic('mic',28)}</div>
 <div id="dimr" style="position:absolute;inset:0;background:#081013;opacity:0"></div>
 <div id="scan" style="position:absolute;left:0;right:0;height:160px;background:linear-gradient(180deg,transparent,rgba(127,214,203,.35) 88%,#d6fffa 98%,transparent)"></div>`);
const [m1,m2,m3,lk,typ,m4,dimr,scan]=['m1','m2','m3','lk','typ','m4','dimr','scan'].map(i=>q(A,'#'+i));
const lift=el(A,`<div class="bub in" style="position:relative;max-width:none;background:#8d1a22;border:2.5px solid #ff9a8c;font-weight:600;box-shadow:0 0 70px rgba(255,80,70,.65),0 30px 60px rgba(0,0,0,.5)">${S.m4}</div>`,{c:'flat',s:`left:${AR?'auto':'31px'};right:${AR?'31px':'auto'};top:627px;width:max-content;transform-origin:${AR?'100%':'0%'} 50%`});
const tag=el(A,`<div class="chip" style="background:#FFB454;color:#2a1a00;font-size:27px;padding:13px 24px;box-shadow:0 18px 44px rgba(0,0,0,.45)">${ic('cigarette',31)}${S.topic}</div>`,{c:'flat',s:`left:${AR?'auto':'90px'};right:${AR?'90px':'auto'};top:700px;width:max-content`});
const tr=[];for(let k=0;k<16;k++)tr.push(el(d,`<div style="width:46px;height:46px;border-radius:50%;background:radial-gradient(circle,#fff,#FFB454 45%,rgba(255,180,84,0) 72%)"></div>`,{w:46,h:46,c:'flat'}));
const lock=`<div style="position:absolute;inset:0;background:radial-gradient(120% 70% at 30% 10%,#1a7a70,#0b3f3b 55%,#07211f)"></div><div style="position:absolute;top:92px;left:0;right:0;text-align:center;color:#fff"><div style="font-size:88px;font-weight:600;line-height:1;direction:ltr">16:42</div><div style="font-size:21px;margin-top:10px;opacity:.9">${S.day}</div></div>`;
window.LOCK=lock;
const head=(t)=>`<div style="display:flex;align-items:center;gap:14px;font-size:25px;font-weight:700;padding-top:64px"><span style="transform:scaleX(${M})">${ic('arrow-left',28)}</span>${t}</div>`;window.HEAD=head;
const B=phone(d,`${sbar('16:42','#8fa8a3')}${lock}<div class="dt" style="position:absolute;inset:0;background:#F4F8F6;padding:0 20px">
 ${head(S.nT1)}
 <div class="s" style="display:flex;align-items:center;gap:13px;margin-top:20px"><div class="av" style="width:54px;height:54px;font-size:25px">${S.kid2[0]}</div><div><div style="font-size:23px;font-weight:700;line-height:1.25">${S.kid2}</div><div style="font-size:18px;color:#4A6360">WhatsApp · ${S.chatWith}</div></div></div>
 <div class="s" style="margin-top:16px;font-size:18px;color:#4A6360">${S.topicL}</div>
 <div class="s" style="margin-top:7px"><span class="chip" style="background:#FFF0D2;color:#5E3300;border:1.5px solid #e2b566">${ic('cigarette',23)}${S.topic}</span></div>
 <div class="s" style="background:#fff;border:1.5px solid #c9d6d3;border-radius:20px;padding:15px 17px;margin-top:16px"><div style="font-size:16px;color:#4A6360">${S.earlier}</div><div style="font-size:20px;margin-top:4px">${S.m3}</div></div>
 <div class="s fl" style="background:#fdeceb;border:2.5px solid #A3242B;border-radius:20px;padding:16px 18px;margin-top:13px"><div style="font-size:16px;font-weight:600;color:#A3242B;display:flex;gap:8px;align-items:center">${ic('triangle-alert',20,2.3)}${S.flagged} · ${S.received}</div><div style="font-size:29px;font-weight:700;margin-top:8px;line-height:1.35">${S.m4}</div></div>
 <div class="s" style="font-size:24px;font-weight:700;margin-top:26px">${S.coach}</div>
 ${[S.c1,S.c2,S.c3].map(c=>`<div class="s" style="display:flex;gap:12px;font-size:21px;line-height:1.4;margin-top:15px;color:#096A62"><span style="padding-top:2px">${ic('check',22,2.8)}</span><span style="color:#153B36">${c}</span></div>`).join('')}
 </div>`);
const dt=q(B,'.dt'),fl=q(B,'.fl');
const nt=el(B,`<div class="not">${appIcon}<div><b>${S.nT1}</b><p>${S.nB1}</p></div><span class="n">${S.now}</span></div>`,{w:430,h:120,c:'flat',s:'left:50%;top:50%'});
const rip=el(B,`<div style="width:120px;height:120px;border-radius:50%;border:5px solid #FFB454;background:rgba(255,180,84,.25)"></div>`,{w:120,h:120,c:'flat',s:'left:50%;top:50%'});
chip(1,S.phoneOf2,900,322,.6,5.45);chip(1,S.phoneP,190,322,7.8,12.0,'p');
cap(1,S.h2a,900,400,880,.7,4.05,{fs:104});cap(1,S.h2b,900,400,880,4.55,5.45,{fs:104});
cap(1,S.h2c,190,395,900,7.95,9.2,{fs:104});cap(1,S.h2d,190,395,860,8.75+.55,10.45-.6,{fs:104});cap(1,S.h2e,190,395,820,9.95,12.0,{fs:104});
note(1,S.nAnd,1,7.2);note(1,S.nAnd,7.7,11.9,0,1);
const b=T[1];cue(b,'whoosh',.8);[.55,1.2,2.1,3.3].forEach((x,i)=>cue(b+x,i==1?'sent':'msg',i==3?1:.7,-.3*M));[1.6,1.75,1.9,2.75,2.9,3.05].forEach(x=>cue(b+x,'tick',.3,-.3*M));cue(b+3.35,'sub',.9);cue(b+4.05,'scan',.9);cue(b+4.6,'lift',.9);cue(b+5.0,'stamp',.9);cue(b+5.75,'suck',.7);cue(b+5.95,'fly',1,0);cue(b+5.4,'whoosh',.6,.5*M);cue(b+6.55,'notify',1,.35*M);cue(b+7.3,'tap',.9,.3*M);cue(b+7.4,'open',.7,.3*M);cue(b+8.6,'thud',.6);[9.7,9.9,10.1,10.3].forEach(x=>cue(b+x,'tick',.55));cue(b+11.8,'whoosh',.9)}

/* ============ 3. search ============ */
{const Q=[...S.query];const t0=.55,t1=2.75;
const d=scene(2,(t)=>{
 const n=Math.floor(P(t,t0,t1)*Q.length+1e-6);txt.textContent=Q.slice(0,n).join('');cur.style.opacity=t<3.2&&(t<t1?1:Math.sin(t*14)>0)?1:0;
 const pull=eio(P(t,2.3,3.5)),mv=eio(P(t,4.3,5.3)),out=ei(P(t,6.2,7.0));
 const follow=P(t,t0,t1);
 set(TB,{x:M*(L(L(200,-150,follow),-10,pull)-mv*330-out*1700),y:L(385,30,pull)+Math.sin(t)*6,z:L(1010,-120,pull)-mv*330,rx:L(16,4,pull)+Math.sin(t*.7)*1.4,ry:M*(L(L(-20,14,follow),12,pull)+mv*14+out*30+Math.sin(t*.6)*2),rz:M*L(-4,0,pull)});
 const rs=eo(P(t,2.95,3.5));res.style.opacity=rs;res.style.transform=`translateY(${(1-rs)*60}px)`;
 txt.style.opacity=1-.75*P(t,3.7,3.85);const f=P(t,3.45,3.75);bar.style.borderColor=`rgb(${L(58,255,f)},${L(74,120,f)},${L(83,105,f)})`;bar.style.boxShadow=`0 0 ${60*f}px rgba(255,90,80,${.6*f})`;bar.style.background=`rgb(${L(31,110,f)},${L(43,24,f)},${L(50,30,f)})`;
 const sp=P(t,3.05,3.6);scan.style.left=L(-20,110,eio(M>0?sp:1-sp))+'%';scan.style.opacity=sp>0&&sp<1?1:0;
 const lp=back(P(t,3.7,4.15)),sh=ei(P(t,4.75,5.1));
 set(lift,{y:-60*lp-sh*60,z:2+190*lp,x:M*sh*300,s:(1+.12*lp)*(1-sh),o:t>3.7&&t<5.1?1:0});
 for(let k=0;k<tr.length;k++){const p=eio(P(t-k*.018,4.95,5.5));set(tr[k],{x:M*L(-150,430,p),y:L(-240,-160,p)-Math.sin(p*Math.PI)*200,z:220,s:1-k/tr.length,o:t>4.95&&p<1&&t<5.7?.9*(1-k/tr.length):0})}
 const pi=eo5(P(t,4.4,5.5)),z2=eio(P(t,6.2,7.2));
 set(B,{x:M*(430-z2*30),y:L(1250,0,pi)+Math.sin(t+1)*7+z2*175,z:L(100,-60,pi)+z2*430,rx:L(-40,0,pi),ry:M*(L(-40,-18,pi)+z2*6+Math.sin(t*.65)*3),rz:M*1.5+shake(t,5.5,.6,2.2)});
 const nn=back(P(t,5.5,5.9)),ex=eio(P(t,6.3,6.75));
 set(nt,{y:L(-250,-150,nn),z:70,s:L(.6,1.1,nn),o:P(t,5.5,5.65)*(1-P(t,6.27,6.45))});
 dt.style.clipPath=`inset(${L(270,0,ex)}px ${L(20,0,ex)}px ${L(520,0,ex)}px ${L(20,0,ex)}px round ${L(30,52,ex)}px)`;dt.style.opacity=P(t,6.25,6.37);
 [...dt.querySelectorAll('.s')].forEach((c,i)=>{const p=eo(P(t,6.5+i*.17,6.95+i*.17));c.style.opacity=p;c.style.transform=`translateY(${(1-p)*40}px)`});
 set(rip,{x:0,y:-150,z:120,s:.2+P(t,6.13,6.6)*2,o:t>6.13?.7*(1-P(t,6.25,6.6)):0});
 const oo=ei(P(t,8.95,9.4));B.style.translate=`0 ${oo*1300}px`;
},.0,.1);
const thumbs=['linear-gradient(135deg,#1d3f63,#0b5f57)','linear-gradient(135deg,#5b4a20,#7a3e8e)','linear-gradient(135deg,#22343c,#1f4e9a)','linear-gradient(135deg,#4b2b57,#a3242b)','linear-gradient(135deg,#0b5f57,#c96a12)','linear-gradient(135deg,#3d5a2a,#1d3f63)'];
const TB=el(d,'',{w:1240,h:820});let lay='';for(let k=7;k>0;k--)lay+=`<div style="position:absolute;inset:0;border-radius:46px;background:#2c3d44;transform:translateZ(${-k*3}px)"></div>`;
TB.innerHTML=lay+`<div style="position:absolute;inset:0;border-radius:46px;background:#05090a;border:3px solid #4d6269"></div><div style="position:absolute;inset:18px;border-radius:32px;overflow:hidden;background:#0f171b">
 <div style="position:absolute;top:34px;${AR?"right":"left"}:36px;font-size:34px;font-weight:700;color:#fff" dir="ltr">${S.yt}</div>
 <div id="bar" style="position:absolute;top:24px;inset-inline-start:226px;width:890px;height:70px;border-radius:40px;border:2.5px solid #3A4A53;display:flex;align-items:center;gap:18px;padding:0 28px;font-size:34px;color:#fff;overflow:hidden">${ic('search',34,2.3)}<span style="white-space:pre"><span id="txt"></span><i id="cur" style="display:inline-block;width:3px;height:38px;background:#7FD6CB;vertical-align:-7px;margin:0 3px"></i></span><div id="scan" style="position:absolute;top:0;bottom:0;width:130px;background:linear-gradient(90deg,transparent,rgba(214,255,250,.75),transparent)"></div></div>
 <div id="res" style="position:absolute;top:128px;left:36px;right:36px;display:grid;grid-template-columns:repeat(3,1fr);gap:28px 26px;filter:blur(5px)">${thumbs.map(g=>`<div><div style="height:206px;border-radius:20px;background:${g};display:flex;align-items:center;justify-content:center;color:rgba(255,255,255,.6)">${ic('clapperboard',60)}</div><div style="height:16px;border-radius:8px;background:#40525b;margin-top:15px;width:88%"></div><div style="height:13px;border-radius:8px;background:#2b3a41;margin-top:10px;width:55%"></div></div>`).join('')}</div></div>`;
const [txt,cur,bar,scan,res]=['txt','cur','bar','scan','res'].map(i=>q(TB,'#'+i));
const lift=el(TB,`<div style="display:flex;align-items:center;gap:18px;padding:18px 32px;border-radius:44px;background:#8d1a22;border:3px solid #ff9a8c;color:#fff;font-size:36px;font-weight:600;white-space:nowrap;box-shadow:0 0 80px rgba(255,80,70,.65),0 40px 80px rgba(0,0,0,.5)">${ic('search',36,2.5)}${S.query}</div>`,{c:'flat',s:`left:${AR?'auto':'238px'};right:${AR?'238px':'auto'};top:38px;width:max-content`});
const tr=[];for(let k=0;k<16;k++)tr.push(el(d,`<div style="width:46px;height:46px;border-radius:50%;background:radial-gradient(circle,#fff,#FFB454 45%,rgba(255,180,84,0) 72%)"></div>`,{w:46,h:46,c:'flat'}));
const B=phone(d,`${sbar('16:42','#8fa8a3')}${LOCK}<div class="dt" style="position:absolute;inset:0;background:#F4F8F6;padding:0 20px">${HEAD(S.nT2)}
 <div class="s" style="display:flex;align-items:center;gap:13px;margin-top:22px"><div class="av" style="width:54px;height:54px;font-size:25px">${S.kid1[0]}</div><div><div style="font-size:23px;font-weight:700;line-height:1.25">${S.kid1}</div><div style="font-size:18px;color:#4A6360">${S.engine}</div></div></div>
 <div class="s" style="background:#fdeceb;border:2.5px solid #A3242B;border-radius:20px;padding:20px 20px 22px;margin-top:24px"><div style="font-size:17px;font-weight:600;color:#A3242B;display:flex;gap:9px;align-items:center">${ic('search',21,2.5)}${S.searched}</div><div style="font-size:30px;font-weight:700;margin-top:9px;line-height:1.35">“${S.query}”</div></div>
 <div class="s" style="font-size:22px;font-weight:700;margin-top:30px">${S.coach}</div>
 ${[S.c1,S.c3].map(c=>`<div class="s" style="display:flex;gap:12px;font-size:20px;line-height:1.4;margin-top:15px;color:#096A62"><span style="padding-top:2px">${ic('check',24,2.8)}</span><span style="color:#153B36">${c}</span></div>`).join('')}
 <div class="s" style="position:absolute;left:20px;right:20px;bottom:34px;height:64px;border-radius:34px;background:#096A62;color:#fff;font-size:22px;font-weight:600;display:flex;align-items:center;justify-content:center;gap:10px">${ic('check',25,2.6)}${AR?'تأكيد المراجعة':'Mark as reviewed'}</div></div>`);
const dt=q(B,'.dt');
const nt=el(B,`<div class="not">${appIcon}<div><b>${S.nT2}</b><p>${S.nB2}</p></div><span class="n">${S.now}</span></div>`,{w:430,h:120,c:'flat',s:'left:50%;top:50%'});
const rip=el(B,`<div style="width:120px;height:120px;border-radius:50%;border:5px solid #FFB454;background:rgba(255,180,84,.25)"></div>`,{w:120,h:120,c:'flat',s:'left:50%;top:50%'});
cap(2,S.h3a,160,110,1600,.35,2.45,{al:'center',fs:96});chip(2,S.phoneP,190,322,6.6,9.1,'p');cap(2,S.h3b,190,395,900,6.75,7.75,{fs:100});cap(2,S.h3c,190,395,820,7.85,9.1,{fs:108});note(2,S.nAnd,3.4,6.0);note(2,S.nAnd,6.6,9.1,0,1);
const b=T[2];for(let i=0;i<Q.length;i++)if(Q[i]!=' ')cue(b+t0+(i+1)/Q.length*(t1-t0),'key',.55+.3*((i*7)%5)/5,M*L(-.4,.4,i/Q.length));cue(b+2.4,'whoosh',.7);cue(b+2.9,'tap',.7);cue(b+3.05,'scan',.8);cue(b+3.5,'sub',.8);cue(b+3.7,'lift',.9);cue(b+4.75,'suck',.6);cue(b+4.95,'fly',1);cue(b+5.5,'notify',1,.35*M);cue(b+6.2,'tap',.9,.3*M);cue(b+6.3,'open',.7,.3*M);cue(b+6.67,'thud',.55);cue(b+9.05,'wipe',1)}

/* ============ 4. categories (light) ============ */
{const con=['message-square-warning','venetian-mask','heart-handshake','cigarette','flame','eye-off','megaphone'],cat=['eye-off','dices','pill','flame','crosshair','megaphone','heart-handshake','heart','image-off','shuffle','waypoints','skull','bot'];
const c1=[],c2=[];const B0=4.95;
const d=scene(3,(t)=>{
 const col=ei(P(t,4.35,5.0)),inn=eo5(P(t,.25,1.3));
 const tilt=-13;
 const spin=t*34+eio(P(t,.2,1.2))*60;
 const ms=back(P(t,.15,.65));
 set(mk,{y:20,s:ms*(1+.05*Math.sin(t*3))*(1+.25*Math.sin(P(t,4.8,5.2)*Math.PI)),o:1-P(t,5.0,5.25),z:0});
 c1.forEach((c,i)=>{const a=(i/7*360+spin*M)*Math.PI/180,r=L(200,790,inn)*(1-col);const x=Math.sin(a)*r,zz=Math.cos(a)*r*.75;const dep=(Math.cos(a)+1)/2;
  set(c,{x,y:30+Math.cos(a)*r*.25+Math.sin(t*1.4+i)*8,z:zz-150,ry:Math.sin(a)*-22,s:L(.72,1.0,dep)*(1-col*.8)*back(P(t,.3+i*.07,.8+i*.07)),o:P(t,.3+i*.07,.5+i*.07)*(1-P(t,4.75,4.97))});
  c.firstChild.style.filter=`brightness(${L(.86,1,dep)})`;});
 const cam=eio(P(t,5.2,9.6));
 set(wall,{ry:M*L(-13,9,cam),rx:L(10,3,cam),z:L(-60,60,cam),y:80,x:0});
 c2.forEach((c,i)=>{const p=eo5(P(t,B0+i*.035,B0+.6+i*.035));const row=i<5?0:i<9?1:2,n=row==0?5:4,k=row==0?i:row==1?i-5:i-9;const X=(k-(n-1)/2)*322*M,Y=(row-1)*224;
  const sl=6.0+(k+row*.8)*.14,f=back(P(t,sl,sl+.3));const out=ei(P(t,9.0+i*.02,9.5+i*.02));
  set(c,{x:L(0,X,p),y:L(-20,Y,p)+Math.sin(t*1.3+i)*5,z:L(-900,0,p)+Math.sin(t*1.1+i*1.7)*16+Math.sin(P(t,sl,sl+.35)*Math.PI)*70,rz:L((i%2?40:-40),0,p),s:L(.1,1,p),o:P(p,0,.15)});
  const s=c._s;s.style.transform=`scale(${t<sl?0:L(1.9,1,eo(P(t,sl,sl+.16)))})`;s.style.opacity=P(t,sl,sl+.06);const tl=c.firstChild;const g=P(t,sl+.08,sl+.2);tl.style.background=`rgb(${L(255,9,g)},${L(255,106,g)},${L(255,98,g)})`;tl.style.color=g>.5?'#fff':'#153B36';
 });
},0,.05);
const mk=el(d,mark(330,'#096A62','#C96A12'),{w:330,h:330,c:'flat'});
S.con.forEach((s,i)=>c1.push(el(d,`<div class="tile flat" style="width:300px;height:290px"><div style="width:128px;height:128px;border-radius:38px;background:#FFF0D2;color:#8A4B00;display:flex;align-items:center;justify-content:center">${ic(con[i],72,1.9)}</div><div style="font-size:31px;font-weight:700;padding:0 14px;line-height:1.25">${s}</div></div>`,{w:300,h:290,c:'flat'})));
const wall=el(d,'',{w:0,h:0});
S.cat.forEach((s,i)=>{const c=el(wall,`<div class="tile flat" style="width:296px;height:200px;gap:12px">${ic(cat[i],64,1.9)}<div style="font-size:28px;font-weight:700;line-height:1.2;padding:0 10px">${s}</div></div><div class="sl chip" style="position:absolute;top:-17px;inset-inline-end:-12px;background:#FFB454;color:#2a1a00;font-size:19px;padding:7px 15px;box-shadow:0 8px 20px rgba(3,38,34,.3)">${ic('lock',19,2.6)}${S.blocked}</div>`,{w:296,h:200,c:'flat'});c._s=c.querySelector('.sl');c2.push(c)});
cap(3,S.h4a,160,72,1600,.25,4.6,{al:'center',fs:68,col:'#153B36',acc:'#A3242B'});cap(3,S.h4b,160,72,1600,5.0,9.35,{al:'center',fs:72,col:'#153B36',acc:'#096A62'});note(3,S.nWeb,5.2,9.4,'#153B36');
const b=T[3];for(let i=0;i<7;i++)cue(b+.3+i*.07,'pop',.6,(i-3)/4);cue(b+.2,'whoosh',.5);for(let i=0;i<6;i++)cue(b+1.3+i*.52,'fly',.22,i%2?.6:-.6);cue(b+4.35,'suck',.9);cue(b+4.95,'burst',1);for(let i=0;i<13;i++){const row=i<5?0:i<9?1:2,k=row==0?i:row==1?i-5:i-9;cue(b+6.0+(k+row*.8)*.14,'lock',.7,M*(k-2)/3)}cue(b+9.2,'wipe',.9)}

/* ============ 5. apps (teal) ============ */
{const A=[['WhatsApp','message-circle'],['Instagram','camera'],['TikTok','music'],['Snapchat','image'],['YouTube','clapperboard'],['Discord','headphones'],['Roblox','gamepad-2'],['X','at-sign'],['Telegram','messages-square'],['Messenger','message-circle-more'],['Facebook','newspaper'],['Reddit','users-round'],['LINE','message-square'],['Facebook Lite','feather']];
const c=[];
const d=scene(4,(t)=>{
 const g=t=>eio(P(t,1.9,3.0));
 set(d,{ry:M*Math.sin(t*.55)*5,rx:L(0,5,g(t))+Math.sin(t*.7)*1.5,z:ei(P(t,6.95,7.6))*700});
 c.forEach((e,i)=>{const p=eio(P(t,1.7+i*.045,2.8+i*.045));
  const tt=t*1.15-i*.115+.5,a=i*.92+t*1.6,r=560;const hx=Math.cos(a)*r*1.25,hy=Math.sin(a)*r*.62,hz=-3600+tt*2300;const vis=P(hz,-3600,-2600);
  const X=((i%7)-3)*246*M,Y=(i<7?-1:1)*140+70;const wv=Math.sin(t*2.2-(i%7)*.55)*22;
  const on=3.15+(i%7)*.13+(i<7?0:.07);
  set(e,{x:L(hx,X,p),y:L(hy,Y,p),z:L(Math.min(hz,300),wv,p)+Math.sin(P(t,on,on+.35)*Math.PI)*90,ry:L(M*Math.cos(a)*-35,0,p),rx:0,rz:L(Math.sin(a)*18,0,p),o:Math.max(vis,P(p,0,.1))*P(t,.05,.25)*(1-.88*(1-P(p,.3,.8))*(1-P(Math.abs(hx*1800/(1800-Math.min(hz,300))),720,960))*(1-P(Math.abs(hy*1800/(1800-Math.min(hz,300))),130,260))),s:L(1.15,1,p)});
  const w=P(t,on,on+.18);e._k.style.background=w>.5?'#096A62':'#7D8C89';e._k.firstChild.style.transform=`translateX(${26*eo(w)*M}px)`;e._r.style.opacity=P(t,on,on+.1)*(1-P(t,on+.15,on+.7));e._r.style.transform=`scale(${1+.35*P(t,on,on+.7)})`});
},0,0);
A.forEach(([n,i])=>{const e=el(d,`<div class="rr" style="position:absolute;inset:0;border-radius:36px;border:6px solid #FFB454"></div><div class="tile flat" style="width:214px;height:246px;gap:13px;box-shadow:0 24px 50px rgba(0,30,27,.35)"><div style="width:92px;height:92px;border-radius:27px;background:#EAF2F0;color:#096A62;display:flex;align-items:center;justify-content:center">${ic(i,54,1.9)}</div><div style="font-size:26px;font-weight:700" dir="ltr">${n}</div><div class="sw" dir="ltr"><i style="${AR?'left:30px':''}"></i></div></div>`,{w:214,h:246,c:'flat'});e._k=e.querySelector('.sw');e._r=e.querySelector('.rr');c.push(e)});
cap(4,S.h5a,160,455,1600,.25,1.95,{al:'center',fs:108});cap(4,S.h5b,60,105,1800,2.7,7.1,{al:'center',fs:64});cap(4,S.h5c,160,925,1600,4.6,7.1,{al:'center',fs:44,st:'font-weight:600;'});note(4,S.nAnd,2.9,7.1);
const b=T[4];cue(b+.05,'whoosh_long',.8);for(let i=0;i<7;i++)cue(b+.35+i*.2,'fly',.45,i%2?.7:-.7);cue(b+1.9,'whoosh',.7);for(let i=0;i<14;i++)cue(b+3.15+(i%7)*.13+(i<7?0:.07),'switch',.55,M*((i%7)-3)/4);cue(b+6.95,'dive',.9)}

/* ============ 5b. screen time + insights (light) ============ */
{const RL=2*Math.PI*132,TP=2.95,B0=4.85;const CC=['#C96A12','#096A62','#1F4E9A','#7A3E8E'],CD=['#9d5009','#064e48','#163a75','#5a2c6a'];
const DATA=[[70,60,45,30],[95,70,80,30],[55,45,95,25],[105,85,60,45],[80,60,85,35],[165,120,40,85],[140,130,50,70]];
const d=scene(5,(t)=>{
 const inn=eo5(P(t,.12,1.1)),out=ei(P(t,4.45,5.1));
 set(H,{x:M*(L(1500,310,inn)+out*1500),y:Math.sin(t)*7,z:L(-300,-20,inn),ry:M*(L(-70,-20,inn)+Math.sin(t*.7)*4+out*70),rx:2+Math.sin(t*.6)*1.5,rz:M*1.5});
 const fill=eio(P(t,.7,1.7)),bonus=eo5(P(t,TP+.05,TP+.8));
 const left=Math.round(L(L(135,50,fill),80,bonus)),fr=L(L(1,50/135,fill),80/165,bonus);
 num.textContent=left;arc.style.strokeDashoffset=(RL*(1-fr)).toFixed(1);arc.style.stroke=bonus>0&&bonus<1?'#C96A12':'#096A62';num.style.transform=`scale(${1+.12*Math.sin(P(t,TP,TP+.5)*Math.PI)})`;
 us.textContent=t<TP+.05?S.used:S.used2;
 const pp=Math.sin(P(t,TP-.1,TP+.2)*Math.PI);b30.style.transform=`scale(${1-.09*pp})`;const on=P(t,TP,TP+.15);b30.style.background=on>.5?'#096A62':'#D3EBE6';b30.style.color=on>.5?'#fff':'#096A62';
 set(rip,{x:0,y:200,z:60,s:.2+P(t,TP-.1,TP+.35)*2,o:t>TP-.1?.8*(1-P(t,TP,TP+.35)):0});
 set(plus,{x:0,y:-120-eo(P(t,TP+.05,TP+.9))*170,z:150,s:back(P(t,TP+.05,TP+.35)),o:P(t,TP+.05,TP+.12)*(1-P(t,TP+.75,TP+1.1))});
 cd.forEach((c,i)=>{const p=back(P(t,1.25+i*.28,1.7+i*.28));set(c.d,{x:M*c.x,y:c.y+Math.sin(t*1.3+i*2)*7,z:L(-60,130+i*18,p),s:L(.4,.9,p),rz:M*c.r,o:P(t,1.25+i*.28,1.4+i*.28)});
  const w=P(t,1.75+i*.28,1.95+i*.28);if(c.k){c.k.style.background=w>.5?'#096A62':'#7D8C89';c.k.firstChild.style.transform=`translateX(${26*eo(w)*M}px)`}});
 const ci=eo5(P(t,B0-.25,B0+.9));
 set(ch,{x:M*330,y:L(900,330,ci),z:-120+eio(P(t,5.6,9.6))*70,rx:-17,ry:M*(L(-62,-30,ci)+eio(P(t,5.4,9.6))*24)});
 days.forEach((D,i)=>{const g=back(P(t,B0+.35+i*.11,B0+1.05+i*.11));let y=0;D.f.forEach((s,j)=>{const h=DATA[i][j]*1.12*Math.max(0,g);s.forEach(f=>{f.style.height=h.toFixed(1)+'px';f.style.top=(-y-h).toFixed(1)+'px'});y+=h});D.t.style.transform=`translate3d(-37px,${(-y-37).toFixed(1)}px,0) rotateX(90deg)`;D.t.style.opacity=g>.01?1:0});
 lg.forEach((l,i)=>{const p=back(P(t,6.0+i*.13,6.4+i*.13));set(l,{x:M*(-720+(i%2)*252),y:130+Math.floor(i/2)*84,z:20,s:p,o:P(t,6.0+i*.13,6.1+i*.13)})});
 const a1=back(P(t,6.7,7.15)),a2=back(P(t,7.35,7.8));
 set(av,{x:M*(30),y:-385+Math.sin(t*1.2)*6,z:160,s:a1*.96,rz:M*-2,o:P(t,6.7,6.85)});set(dg,{x:M*470,y:-300+Math.sin(t*1.1+2)*7,z:230,s:L(.4,.94,a2),rz:M*2.5,o:P(t,7.35,7.5)});
},0,.02);
const H=phone(d,`${sbar('17:05','#153B36')}<div style="position:absolute;inset:0;padding:70px 22px 0;text-align:center"><div style="font-size:28px;font-weight:700;text-align:start">${S.st}</div><div style="background:#fff;border-radius:28px;margin-top:16px;padding:22px 0 20px"><div style="position:relative;width:300px;height:300px;margin:0 auto"><svg width="300" height="300" viewBox="0 0 300 300"><circle cx="150" cy="150" r="132" fill="none" stroke="#E2EAE8" stroke-width="26"/><circle class="arc" cx="150" cy="150" r="132" fill="none" stroke="#096A62" stroke-width="26" stroke-linecap="round" stroke-dasharray="${RL}" transform="rotate(-90 150 150)"/></svg><div style="position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;line-height:1"><b class="num" style="font-size:104px"></b><span style="font-size:23px;margin-top:9px">${S.left}</span></div></div><div class="us" style="font-size:20px;color:#4A6360;margin-top:14px"></div></div>
 <div style="font-size:20px;font-weight:600;text-align:start;margin:22px 0 12px">${S.add}</div><div style="display:flex;gap:10px">${S.adds.map((x,i)=>`<div class="b${i}" style="flex:1;border-radius:32px;background:#D3EBE6;color:#096A62;font-weight:700;font-size:20px;padding:17px 0;white-space:nowrap">${x}</div>`).join('')}</div><div style="margin-top:20px;background:#fff;border:1.5px solid #dfe8e5;border-radius:20px;padding:16px;font-size:20px;font-weight:600;color:#096A62;display:flex;gap:10px;justify-content:center;align-items:center">${ic('wifi-off',25,2.2)}${S.pause}</div></div>`);
const num=q(H,'.num'),arc=q(H,'.arc'),us=q(H,'.us'),b30=q(H,'.b1');
const rip=el(H,`<div style="width:120px;height:120px;border-radius:50%;border:5px solid #FFB454;background:rgba(255,180,84,.3)"></div>`,{w:120,h:120,c:'flat',s:'left:50%;top:50%'});
const plus=el(H,`<div style="background:#FFB454;color:#2a1a00;border-radius:44px;padding:16px 34px;font-size:44px;font-weight:700;white-space:nowrap;box-shadow:0 20px 44px rgba(120,70,0,.35)">${S.adds[1]}</div>`,{c:'flat',s:'left:50%;top:50%;translate:-50% -50%'});
const cdiv=(icn,bg,fg,a,b,tg)=>`<div style="background:#fff;color:#153B36;border-radius:28px;padding:20px 24px;display:flex;align-items:center;gap:17px;white-space:nowrap;box-shadow:0 24px 54px rgba(3,38,34,.22)"><span style="width:66px;height:66px;border-radius:20px;background:${bg};color:${fg};display:grid;place-items:center">${ic(icn,38,2)}</span><span><b style="font-size:26px;display:block;line-height:1.3">${a}</b><span style="font-size:20px;color:#4A6360">${b}</span></span>${tg?`<span class="sw" dir="ltr" style="margin-inline-start:10px"><i style="${AR?'left:30px':''}"></i></span>`:''}</div>`;
const cd=[['hourglass','#D3EBE6','#096A62',S.lim,S.limv,0,330,-320,2.5],['graduation-cap','#DCE4CC','#3D5A2A',S.modes[0],S.schv,1,366,30,-2],['moon','#C7D0E2','#24345e',S.modes[1],S.bedv,1,-255,330,-2.5]].map(c=>{const e=el(H,cdiv(...c.slice(0,6)),{c:'flat',s:'left:50%;top:50%;translate:-50% -50%;padding:90px'});return{d:e,x:c[6],y:c[7],r:c[8],k:e.querySelector('.sw')}});
const ch=el(d,'',{w:0,h:0});el(ch,`<div style="width:1010px;height:300px;border-radius:36px;background:rgba(9,106,98,.13);border:3px solid rgba(9,106,98,.25)"></div>`,{w:1010,h:300,c:'flat',s:'transform:rotateX(90deg)'});
const days=DATA.map((v,i)=>{const g=el(ch,'',{w:0,h:0,s:`transform:translateX(${M*(i-3)*132}px)`});const fc=(c,tr)=>{const e=document.createElement('div');e.style.cssText=`position:absolute;left:-37px;width:74px;background:${c};transform:${tr};border-radius:3px`;g.appendChild(e);return e};
 const f=v.map((_,j)=>[fc(CC[j],'translateZ(37px)'),fc(CD[j],'rotateY(90deg) translateZ(37px)'),fc(CD[j],'rotateY(-90deg) translateZ(37px)')]);const t=document.createElement('div');t.style.cssText='position:absolute;left:0;top:0;width:74px;height:74px;background:#a267b7;border-radius:3px';g.appendChild(t);
 el(g,`<div style="font-size:34px;font-weight:700;color:#153B36;text-align:center">${S.days[i]}</div>`,{w:90,h:44,c:'flat',s:'transform:translate3d(0,44px,120px)'});return{f,t}});
const lg=S.cats4.map((c,i)=>el(d,`<div style="display:flex;align-items:center;gap:13px;background:#fff;color:#153B36;border-radius:36px;padding:14px 24px;font-size:27px;font-weight:600;white-space:nowrap;box-shadow:0 14px 30px rgba(3,38,34,.13)"><i style="width:25px;height:25px;border-radius:8px;background:${CC[i]}"></i>${c}</div>`,{c:'flat',s:'translate:-50% -50%'}));
const av=el(d,cdiv('chart-no-axes-column','#D3EBE6','#096A62',S.avg,S.avgv,0),{c:'flat',s:'translate:-50% -50%;padding:90px'}),dg=el(d,cdiv('send','#FFF0D2','#8A4B00',S.dig,S.digv,0),{c:'flat',s:'translate:-50% -50%;padding:90px'});
const K={fs:104,col:'#153B36',acc:'#096A62'};cap(5,S.h8a,150,330,760,.45,2.85,K);cap(5,S.h8b,150,330,AR?760:600,3.05,4.6,K);cap(5,S.h8c,150,250,760,5.15,9.4,K);
note(5,S.nEx,1,9.3,'#153B36',1);
const b=T[5];cue(b-.4,'wipe',.8);cue(b+.12,'whoosh',.6,.4*M);for(let i=0;i<9;i++)cue(b+.75+i*.1,'tick',.4,.3*M);[0,1,2].forEach(i=>{cue(b+1.25+i*.28,'pop',.8,.4*M);if(i)cue(b+1.8+i*.28,'switch',.7,.4*M)});cue(b+TP,'tap',1,.3*M);cue(b+TP+.06,'chime',.7,.3*M);cue(b+TP+.1,'lift',.6,.3*M);cue(b+4.45,'whoosh',.8,.5*M);for(let i=0;i<7;i++){cue(b+B0+.4+i*.11,'pop',.75,M*(i-3)/5);cue(b+B0+.75+i*.11,'thud',.22+.03*i,M*(i-3)/5)}for(let i=0;i<4;i++)cue(b+6.0+i*.13,'pop',.45,-.4*M);cue(b+6.7,'pop',.8);cue(b+7.35,'sent',1,.3*M)}

/* ============ 6. SOS ============ */
{const d=scene(6,(t)=>{
 const inn=eo5(P(t,.05,1.0)),pr=1.55,cd=1.75,cs=.36,sent=cd+5*cs;
 const mv=eio(P(t,sent+.05,sent+.8)),low=eio(P(t,5.6,6.6));
 set(d,{z:-low*60});
 set(C,{x:M*(L(-1500,-430,inn)-mv*130),y:Math.sin(t)*7-low*40,z:L(-300,90,inn)+eio(P(t,1.0,1.6))*90*(1-mv)-mv*120+(t>cd&&t<sent?Math.sin(((t-cd)/cs%1)*Math.PI)*26:0),ry:M*(L(60,18,inn)+Math.sin(t*.7)*3),rx:1.5,rz:M*-1.5+shake(t,sent,.5,1.8)});
 const pp=P(t,pr-.12,pr)-P(t,pr,pr+.14);sbtn.style.transform=`scale(${1-.07*pp})`;sbtn.style.background=pp>.3?'#ffd9d4':'#fff';
 set(rip,{x:0,y:212,z:60,s:.2+P(t,pr,pr+.45)*2.2,o:t>pr-.1?.8*(1-P(t,pr,pr+.45)):0});
 const rd=eio(P(t,pr+.08,pr+.3));red.style.clipPath=`circle(${rd*110}% at 50% 72%)`;
 const k=(t-cd)/cs;const n=cl(5-Math.floor(k),1,5);num.textContent=t<sent?n:'';num.style.transform=`scale(${t>cd&&t<sent?1.25-.25*eo(P(k%1,0,.6)):1})`;arc.style.strokeDashoffset=100*P(t,cd,sent);
 done.style.opacity=P(t,sent,sent+.1);done.style.transform=`scale(${back(P(t,sent,sent+.35))})`;sl.style.opacity=1-P(t,sent-.05,sent);sl2.style.opacity=P(t,sent,sent+.15);cc.style.opacity=1-P(t,sent-.05,sent);
 rings.forEach((r,i)=>{const p=P(t,sent+i*.16,sent+1.3+i*.16);set(r,{x:M*L(-430,-560,mv),y:-60,z:120,s:(.2+eo(p)*7)/7,ry:M*18,o:p>0&&p<1?(1-p)*.8:0})});
 const pi=eo5(P(t,sent+.25,sent+1.05));
 set(B,{x:M*L(1500,430,pi),y:Math.sin(t+1)*7-low*40+shake(t,sent+.75,.8,5)*.4,z:L(-300,90,pi),ry:M*(L(-60,-18,pi)+Math.sin(t*.6)*3),rx:1.5,rz:M*1.5+shake(t,sent+.75,.8,2.6)});
 const a=.5+.5*Math.sin(t*9);al.style.boxShadow=`inset 0 0 ${60+60*a}px rgba(255,90,80,${.55*P(t,sent+.7,sent+.9)})`;
 [...B.sn.querySelectorAll('.s')].forEach((c,i)=>{const p=back(P(t,sent+.8+i*.14,sent+1.15+i*.14));c.style.opacity=P(t,sent+.8+i*.14,sent+.95+i*.14);c.style.transform=`scale(${.7+.3*p})`});
 const m=eo5(P(t,5.35,6.6));set(map,{x:0,y:L(1000,400,m),z:-380,rx:66,rz:M*(-10+t*1.8),s:1.3,o:P(t,5.35,5.6)});
 const pd=P(t,6.15,6.55),py=pd<1?L(-760,0,ei(pd)):-Math.abs(Math.sin(P(t,6.55,6.9)*Math.PI))*36;set(pin,{x:0,y:L(1000,400,m)+py-136,z:-370,o:t>6.1?1:0,s:1.5});
 pr1.forEach((r,i)=>{const p=((t-6.55)/1.3-i/3);const q=p<0?0:p%1;r.style.transform=`scale(${.1+q*2.6})`;r.style.opacity=p>0?(1-q)*.9:0});
});
const C=phone(d,`${sbar('17:20','#153B36')}<div style="position:absolute;inset:0;padding:74px 22px 0"><div style="display:flex;align-items:center;gap:13px;font-size:28px;font-weight:700"><div class="av" style="width:50px;height:50px;font-size:23px;background:#096A62;color:#fff">${S.kid1[0]}</div>${S.myday}</div>
 <div style="background:#fff;border-radius:26px;margin-top:20px;height:370px;display:flex;flex-direction:column;align-items:center;padding-top:24px"><div style="position:relative;width:220px;height:220px"><svg width="220" height="220" viewBox="0 0 220 220"><circle cx="110" cy="110" r="94" fill="none" stroke="#E2EAE8" stroke-width="20"/><circle cx="110" cy="110" r="94" fill="none" stroke="#096A62" stroke-width="20" stroke-linecap="round" pathLength="100" stroke-dasharray="38 100" transform="rotate(-90 110 110)"/></svg><div style="position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;font-size:62px;font-weight:700;line-height:1">50<span style="font-size:18px;font-weight:400;margin-top:6px">${S.left}</span></div></div><div style="margin-top:26px;width:352px;height:62px;border-radius:18px;background:#096A62;color:#fff;font-size:21px;font-weight:600;display:flex;align-items:center;justify-content:center">${S.ask}</div></div>
 <div style="display:flex;gap:14px;margin-top:16px">${[['eye',S.see],['chart-no-axes-column',S.act]].map(x=>`<div style="flex:1;height:118px;background:#fff;border-radius:22px;padding:15px;font-size:18px;font-weight:600;line-height:1.25"><div style="color:#096A62;margin-bottom:9px">${ic(x[0],29)}</div>${x[1]}</div>`).join('')}</div>
 <div id="sbtn" style="margin-top:16px;height:78px;border-radius:24px;background:#fff;border:2.5px solid #A3242B;color:#A3242B;font-size:22px;font-weight:700;display:flex;align-items:center;justify-content:center;gap:12px">${ic('siren',32,2.2)}${S.sosBtn}</div></div>
 <div id="red" style="position:absolute;inset:0;background:radial-gradient(90% 60% at 50% 45%,#c22f37,#7d141b);color:#fff;text-align:center;z-index:10"><div id="sl" style="position:absolute;top:150px;left:0;right:0;font-size:33px;font-weight:700">${S.sending}</div>
 <div style="position:absolute;left:57px;top:270px;width:320px;height:320px"><svg width="320" height="320" viewBox="0 0 320 320" style="position:absolute;inset:0"><circle cx="160" cy="160" r="142" fill="none" stroke="rgba(255,255,255,.22)" stroke-width="18"/><circle id="arc" cx="160" cy="160" r="142" fill="none" stroke="#fff" stroke-width="18" stroke-linecap="round" pathLength="100" stroke-dasharray="100" transform="rotate(-90 160 160)"/></svg><div id="num" style="position:absolute;inset:0;display:flex;align-items:center;justify-content:center;font-size:190px;font-weight:700;line-height:1"></div><div id="done" style="position:absolute;inset:0;display:flex;align-items:center;justify-content:center">${ic('check',190,2.6)}</div></div>
 <div id="sl2" style="position:absolute;top:640px;left:0;right:0;font-size:38px;font-weight:700">${S.sent}</div><div id="cc"><div style="position:absolute;top:640px;left:30px;right:30px;font-size:20px;line-height:1.45">${S.calm}</div><div style="position:absolute;top:744px;left:40px;right:40px;height:72px;border-radius:38px;border:2.5px solid #fff;font-size:25px;font-weight:600;display:flex;align-items:center;justify-content:center">${S.cancel}</div></div></div>`);
const [sbtn,red,sl,arc,num,done,sl2,cc]=['sbtn','red','sl','arc','num','done','sl2','cc'].map(i=>q(C,'#'+i));
const rip=el(C,`<div style="width:120px;height:120px;border-radius:50%;border:6px solid #A3242B;background:rgba(163,36,43,.25)"></div>`,{w:120,h:120,c:'flat',s:'left:50%;top:50%'});
const rings=[0,1,2,3].map(()=>el(d,`<div style="width:2100px;height:2100px;border-radius:50%;border:36px solid #ff8b7c"></div>`,{w:2100,h:2100,c:'flat'}));
const B=phone(d,`${sbar('17:20','#fff')}<div style="position:absolute;inset:0;background:radial-gradient(100% 60% at 50% 20%,#8d1a22,#3a0b10 70%,#1c0709)"></div><div id="al" style="position:absolute;inset:0;border-radius:52px"></div><div style="position:absolute;inset:0;color:#fff;text-align:center;padding:110px 26px 0"><div class="s" style="width:150px;height:150px;border-radius:50%;background:#fff;color:#A3242B;margin:0 auto;display:flex;align-items:center;justify-content:center">${ic('siren',84,2)}</div><div class="s" style="font-size:43px;font-weight:700;margin-top:28px;line-height:1.25">${S.nT3}</div><div class="s" style="font-size:24px;margin-top:10px;line-height:1.4">${S.nB3}</div>
 <div class="s" style="margin-top:36px;background:rgba(255,255,255,.12);border:1.5px solid rgba(255,255,255,.35);border-radius:24px;padding:20px;display:flex;gap:13px;align-items:center;font-size:21px;font-weight:600;text-align:start">${ic('map-pin',36,2.2)}${S.loc}</div><div class="s" style="margin-top:20px;height:74px;border-radius:38px;background:#fff;color:#7d141b;font-size:25px;font-weight:700;display:flex;align-items:center;justify-content:center;gap:11px">${ic('map-pin',29,2.4)}${S.open}</div><div class="s" style="margin-top:14px;height:74px;border-radius:38px;border:2.5px solid #fff;font-size:25px;font-weight:700;display:flex;align-items:center;justify-content:center;gap:11px">${ic('phone',27,2.4)}${S.call}</div></div>`);
const al=q(B,'#al');
let ms='';sd=21;const N=2600;ms+=`<rect width="${N}" height="${N}" fill="#13262b"/>`;for(let i=0;i<13;i++)for(let j=0;j<13;j++){const g=R();ms+=`<rect x="${i*200+14}" y="${j*200+14}" width="${g<.25?372:172}" height="172" rx="14" fill="${g>.88?'#1d4a3d':g>.75?'#17383f':'#1a3238'}"/>`}
for(let i=0;i<=13;i++){const w=i%4==2?34:18;ms+=`<path d="M${i*200} 0V${N}M0 ${i*200}H${N}" stroke="${i%4==2?'#3b626a':'#29474e'}" stroke-width="${w}"/>`}ms+=`<path d="M0 1900 C700 1500 1300 1750 1500 1000 S2200 400 2600 300" stroke="#1c5573" stroke-width="86" fill="none"/>`;
const map=el(d,`<svg width="${N}" height="${N}" viewBox="0 0 ${N} ${N}" style="display:block;-webkit-mask-image:radial-gradient(circle,#000 38%,transparent 68%)">${ms}</svg><div style="position:absolute;left:1100px;top:1100px;width:400px;height:400px"><i class="pr"></i><i class="pr"></i><i class="pr"></i></div>`,{w:N,h:N,c:'flat'});
const pr1=[...map.querySelectorAll('.pr')];pr1.forEach(r=>r.style.cssText='position:absolute;inset:60px;border-radius:50%;border:12px solid #ff8b7c;background:rgba(255,139,124,.16)');
const pin=el(d,`<svg width="150" height="190" viewBox="0 0 150 190"><path d="M75 186C40 130 10 108 10 72a65 65 0 0 1 130 0c0 36-30 58-65 114Z" fill="#ff6f61" stroke="#fff" stroke-width="7"/><circle cx="75" cy="72" r="38" fill="#fff"/></svg><div style="position:absolute;left:0;top:37px;width:150px;text-align:center;font-size:44px;font-weight:700;color:#A3242B;line-height:70px">${S.kid1[0]}</div>`,{w:150,h:190,c:'flat'});
cap(6,S.h6a,880,330,900,.45,3.45,{fs:104});cap(6,S.h6b,880,AR?490:580,900,1.5,3.45,{fs:104,acc:'#FF8B7C',st:'color:#FF9A8C;'});
cap(6,S.h6c,665,380,490,4.6,5.75,{al:'center',fs:AR?70:92});cap(6,S.h6d,665,AR?380:320,490,6.0,8.1,{al:'center',fs:AR?74:84});note(6,S.nSos,5.6,8.2);
const b=T[6];cue(b,'boom',.7);cue(b+.05,'whoosh',.7,-.5*M);cue(b+1.5,'press',1);for(let i=0;i<5;i++)cue(b+1.75+i*.36,'beep',.75+.05*i);cue(b+3.55,'shock',1);cue(b+3.8,'whoosh',.6,.5*M);for(let i=0;i<4;i++)cue(b+4.3+i*.36,'siren',.8,.3*M);cue(b+5.35,'whoosh_long',.6);cue(b+6.52,'pin',1);cue(b+7.85,'ping',.35)}

/* ============ 7. always allowed ============ */
{const I=['clapperboard','gamepad-2','message-circle','image','music','shopping-bag','users-round','globe','palette','video','trophy'],C=['#A3242B','#C96A12','#0b7a45','#1F4E9A','#7A3E8E','#8A4B00','#0B5D57','#3b6fb5','#b0447a','#5a3fa0','#6B7775'];
const ap=[],MT=[1.35,2.75,4.0],MC=['#DCE4CC','#C7D0E2','#FFF0D2'],MI=['graduation-cap','moon','wifi-off'];
const d=scene(7,(t)=>{
 const inn=eo5(P(t,.05,1.0)),op=eio(P(t,5.45,6.1)),out=0;
 set(H,{x:M*(L(1500,400,inn)),y:Math.sin(t)*7,z:L(-300,60,inn)+op*90,ry:M*(L(-60,-22,inn)+Math.sin(t*.7)*5+op*10),rx:2+Math.sin(t*.6)*1.5,rz:M*1.5});
 const lk=(i,m)=>back(P(t,MT[0]+.1+i*.045,MT[0]+.35+i*.045));
 ap.forEach((a,i)=>{const p=lk(i),un=0;const pulse=MT.slice(1).reduce((s,m)=>s+Math.sin(P(t,m+.05+i*.02,m+.35+i*.02)*Math.PI),0);
  set(a.d,{x:a.x,y:a.y,z:L(58,8,p)+pulse*34,s:L(1,.94,p),o:1-P(t,5.5,5.7)});
  a.b.style.filter=`grayscale(${p}) brightness(${L(1,.42,cl(p))})`;a.k.style.opacity=P(p,0,.3);a.k.style.transform=`scale(${L(1.9,1+pulse*.25,cl(p))})`});
 const sp=back(P(t,MT[0]+.3,MT[0]+.8));const br=Math.sin(t*4);snm.style.opacity=1-P(t,MT[0]+.2,MT[0]+.4);
 set(sch,{x:sx,y:sy,z:58+sp*130+op*40,s:1+.2*sp+op*1.2,o:1-P(t,5.55,5.8),rz:0});
 sg.style.opacity=sp*(1-op);sg.style.transform=`scale(${1.08+.05*br})`;ck.style.transform=`scale(${sp})`;
 set(rip,{x:sx,y:sy,z:230,s:.2+P(t,5.35,5.8)*2,o:t>5.3?.7*(1-P(t,5.45,5.8)):0});
 const ox=230+sx-13,oy=470+sy-13;ap2.style.clipPath=`circle(${op*1050}px at ${ox}px ${oy}px)`;
 [...ap2.querySelectorAll('.s')].forEach((c,i)=>{const p=eo(P(t,5.8+i*.13,6.2+i*.13));c.style.opacity=p;c.style.transform=`translateY(${(1-p)*40}px)`});
 md.forEach((m,i)=>{const a=P(t,MT[i],MT[i]+.3),b=i<2?P(t,MT[i+1]-.05,MT[i+1]+.2):P(t,5.35,5.6);set(m,{x:0,y:-392+(1-back(a))*-50,z:120,s:.7+.3*back(a),o:a*(1-b)})});
 const c1=key(t,[[0,7*60+20],[MT[0]-.3,7*60+31],[MT[0]+.1,8*60],[MT[1]-.1,8*60+42],[MT[1]+.35,21*60],[MT[2],21*60+24],[MT[2]+.3,17*60+5],[9,17*60+22]]);clk.textContent=String(Math.floor(c1/60)).padStart(2,'0')+':'+String(Math.floor(c1%60)).padStart(2,'0');
 night.style.opacity=P(t,MT[1],MT[1]+.4)*(1-P(t,MT[2],MT[2]+.3));
 set(tg,{x:M*-575,y:250,z:60,o:P(t,5.9,6.1),s:back(P(t,5.9,6.35)),ry:M*6});
},0,.1);
const H=phone(d,`${sbar('','#fff')}<div style="position:absolute;inset:0;background:linear-gradient(170deg,#2b8f85,#0f5d58 55%,#0b3f46)"></div><div id="night" style="position:absolute;inset:0;background:linear-gradient(170deg,#1c2a55,#0d1530 60%,#090d1c)"></div><div id="clk" dir="ltr" style="position:absolute;top:128px;left:0;right:0;text-align:center;font-size:92px;font-weight:600;color:#fff;line-height:1;font-variant-numeric:tabular-nums"></div>
 <div id="ap2" style="position:absolute;inset:0;background:#F6F9F2;z-index:10"><div style="height:222px;background:#3D5A2A;color:#fff;padding:70px 24px 0"><div style="display:flex;gap:16px;align-items:center"><div style="width:86px;height:86px;border-radius:24px;background:#DDEBC9;color:#3D5A2A;display:flex;align-items:center;justify-content:center">${ic('backpack',52,2)}</div><div><div style="font-size:27px;font-weight:700;line-height:1.25">${S.school}</div><div style="font-size:18px;opacity:.9">${S.kid2}</div></div></div></div>
 <div style="padding:22px 20px"><div class="s" style="font-size:22px;font-weight:700">${S.hw}</div>${[['pencil',S.hw1,S.hw1s],['book-open',S.hw2,S.hw2s]].map(x=>`<div class="s" style="display:flex;gap:15px;align-items:center;background:#fff;border:1.5px solid #dfe7d5;border-radius:20px;padding:17px;margin-top:13px"><div style="width:56px;height:56px;border-radius:17px;background:#E9F1DD;color:#3D5A2A;display:flex;align-items:center;justify-content:center">${ic(x[0],31)}</div><div><div style="font-size:22px;font-weight:600;line-height:1.3">${x[1]}</div><div style="font-size:18px;color:#5b6b50">${x[2]}</div></div></div>`).join('')}
 <div class="s" style="background:#FFF0D2;border-radius:20px;padding:18px;margin-top:22px"><div style="font-size:18px;color:#5E3300;font-weight:600">${S.msg}</div><div style="font-size:22px;margin-top:4px;color:#3a2100;font-weight:600">${S.msgs}</div></div><div class="s" style="background:#fff;border:1.5px solid #dfe7d5;border-radius:20px;padding:18px;margin-top:13px;display:flex;gap:15px;align-items:center;color:#3D5A2A">${ic('calendar',34)}<div style="color:#153B36"><div style="font-size:21px;font-weight:600;line-height:1.3">${S.tt}</div><div style="font-size:18px;color:#5b6b50">${S.tts}</div></div></div></div><div style="position:absolute;left:0;right:0;bottom:0;height:84px;background:#fff;border-top:1.5px solid #dfe7d5;display:flex;justify-content:space-around;align-items:center;padding:0 18px 8px;color:#9aa78f"><span style="color:#3D5A2A">${ic('house',32,2.3)}</span>${ic('calendar',32)}${ic('message-circle',32)}${ic('users',32)}</div></div>`);
const ap2=q(H,'#ap2'),clk=q(H,'#clk'),night=q(H,'#night');H.querySelector('.sb span').textContent='';
let n=0,sx,sy,sch,sg,ck;for(let r=0;r<4;r++)for(let c=0;c<3;c++){const x=(c-1)*132*M,y=-90+r*142;if(r==1&&c==1){sx=x;sy=y;continue}const k=n++;
 const e=el(H,`<div class="bb" style="width:92px;height:92px;border-radius:26px;background:${C[k]};color:#fff;display:flex;align-items:center;justify-content:center;box-shadow:0 14px 26px rgba(0,0,0,.35)">${ic(I[k],50,2)}</div><div style="color:#fff;font-size:17px;font-weight:600;text-align:center;margin:7px -20px 0;opacity:.9">${S.apps[k]}</div><div class="kk" style="position:absolute;left:24px;top:24px;width:44px;height:44px;border-radius:50%;background:#fff;color:#153B36;display:flex;align-items:center;justify-content:center">${ic('lock',25,2.6)}</div>`,{w:92,h:92,c:'flat',s:'left:50%;top:50%'});ap.push({d:e,x,y,b:e.querySelector('.bb'),k:e.querySelector('.kk')})}
sch=el(H,`<div class="gg" style="position:absolute;left:-14px;top:-14px;width:120px;height:120px;border-radius:38px;border:5px solid #FFB454;box-shadow:0 0 50px rgba(255,180,84,.9)"></div><div style="width:92px;height:92px;border-radius:26px;background:#DDEBC9;color:#3D5A2A;display:flex;align-items:center;justify-content:center;box-shadow:0 14px 26px rgba(0,0,0,.35)">${ic('backpack',54,2)}</div><div class="snm" style="color:#fff;font-size:17px;font-weight:700;text-align:center;margin:7px -30px 0;text-shadow:0 2px 8px rgba(0,0,0,.6)">${S.schoolS}</div><div class="ck" style="position:absolute;right:-20px;top:-22px;width:40px;height:40px;border-radius:50%;background:#096A62;color:#fff;display:flex;align-items:center;justify-content:center;border:3px solid #fff">${ic('check',22,3.4)}</div>`,{w:92,h:92,c:'flat',s:'left:50%;top:50%'});sg=sch.querySelector('.gg');ck=sch.querySelector('.ck');const snm=sch.querySelector('.snm');
const rip=el(H,`<div style="width:120px;height:120px;border-radius:50%;border:5px solid #FFB454;background:rgba(255,180,84,.25)"></div>`,{w:120,h:120,c:'flat',s:'left:50%;top:50%'});
const md=S.modes.map((m,i)=>el(H,`<div class="chip" style="background:${MC[i]};color:#153B36;font-size:29px;font-weight:700;padding:15px 30px;border-radius:44px;box-shadow:0 20px 44px rgba(0,0,0,.4)">${ic(MI[i],34,2.3)}${m}</div>`,{c:'flat',s:'left:50%;top:50%;translate:-50% -50%'}));
const tg=el(d,`<div style="display:flex;align-items:center;gap:22px;background:#fff;color:#153B36;border-radius:34px;padding:22px 32px;font-size:33px;font-weight:700;white-space:nowrap;box-shadow:0 26px 60px rgba(0,0,0,.35)"><span style="color:#3D5A2A">${ic('backpack',46,2.1)}</span>${S.always}<span class="sw" dir="ltr" style="background:#096A62;scale:1.25;margin-inline-start:12px"><i style="left:${AR?4:30}px"></i></span></div>`,{c:'flat',s:'translate:-50% -50%'});
cap(7,S.h7a,150,330,860,.5,5.35,{fs:108});cap(7,S.h7b,150,330,860,5.65,8.15,{fs:108});note(7,S.nEx,1,8.2,0,1);
const b=T[7];cue(b+.05,'whoosh',.7,.5*M);MT.forEach((m,i)=>{cue(b+m,'mode',.8);for(let k=0;k<(i?4:11);k++)cue(b+m+.12+k*.045,'lock',i?.35:.45,M*(.3+.05*(k%3)))});cue(b+MT[0]+.4,'chime',.8,.3*M);cue(b+5.35,'tap',.9,.3*M);cue(b+5.45,'open',.9,.3*M);cue(b+6.0,'switch',1,-.4*M);cue(b+8.15,'wipe',.9)}

/* ============ 8. end ============ */
{const sw=[];const d=scene(8,(t)=>{
 const g=eio(P(t,.2,1.25));sw.forEach((s,i)=>{const p=ei(P(t,.05+s.k*.35,.95+s.k*.35));const a=s.a+p*3.4+t*.35,r=L(s.r,0,p);set(s.d,{x:Math.cos(a)*r*1.45,y:Math.sin(a)*r*.85-60,z:L(s.z,0,p),rz:s.a*20+p*160,s:1-p*.85,o:p<1?P(t,0,.2):0})});
 const mvp=eio(P(t,1.95,2.6));const y0=L(-60,-330,mvp);
 const hit=.95;rg.style.visibility=t>hit-.18?'visible':'hidden';rg.style.strokeDasharray='100';rg.style.strokeDashoffset=100*(1-eio(P(t,hit-.2,hit+.55)));const dp=back(P(t,hit+.35,hit+.75));dot.style.transformOrigin='68.4px 31.6px';dot.style.transform=`translate(${(1-eo(P(t,hit+.35,hit+.65)))*40}px,${-(1-eo(P(t,hit+.35,hit+.65)))*60}px) scale(${dp})`;
 set(lg,{x:0,y:y0,s:L(1,.62,mvp),z:0});
 wm.style.opacity=P(t,1.35,1.7);wm.style.maxWidth=eio(P(t,1.3,1.85))*900+'px';
 rr.forEach((r,i)=>{const p=P(t,hit+.6+i*.14,hit+1.9+i*.14);set(r,{y:-60,s:(.3+eo(p)*7)/7,o:p>0&&p<1?(1-p)*.55:0})});
 set(sl,{y:-196,o:P(t,2.5,2.9),z:0});sl.style.letterSpacing=AR?'0':L(.06,0,eo(P(t,2.5,3.4)))+'em';
 const da=P(t,2.9,3.1);set(ln,{y:-84,o:P(t,2.8,3.1)});
 set(dg,{y:74,o:da,s:1+.02*Math.sin(P(t,3.9,4.2)*Math.PI),z:t>3.9?Math.sin(P(t,3.9,4.25)*Math.PI)*90:0});
 rl.forEach((r,i)=>{const p=eo5(P(t,2.95+i*.12,3.95+i*.18));r.style.transform=`translateY(${-L(0,r._n,p)*HH}px)`});
 set(mo,{y:236,o:P(t,3.7,4.0),x:0});mo.style.clipPath=`inset(-20px ${50*(1-eio(P(t,3.7,4.3)))}% -20px ${50*(1-eio(P(t,3.7,4.3)))}%)`;
 set(pl,{y:L(350,330,eo(P(t,4.5,5.0))),o:P(t,4.5,4.9)});set(ur,{y:L(425,408,eo(P(t,4.75,5.25))),o:P(t,4.75,5.15)});
});
const HH=250;sd=99;const pool=['message-circle','camera','music','clapperboard','gamepad-2','headphones','lock','siren','backpack','map-pin','shield-check','search','bell','moon','book-open','users-round'];
for(let i=0;i<34;i++)sw.push({d:el(d,`<div class="flat" style="width:120px;height:120px;border-radius:34px;background:${['#fff','#0d857a','#FFB454','#143f3b'][i%4]};color:${['#096A62','#fff','#3a2100','#7FD6CB'][i%4]};display:flex;align-items:center;justify-content:center">${ic(pool[i%16],64,2)}</div>`,{w:120,h:120,c:'flat'}),a:i/34*6.283*3,r:RR(480,900),z:RR(-900,300),k:R()});
const rr=[0,1,2].map(()=>el(d,`<div style="width:1820px;height:1820px;border-radius:50%;border:22px solid #7FD6CB"></div>`,{w:1820,h:1820,c:'flat'}));
const lg=el(d,`<div dir="ltr" style="display:flex;align-items:center;justify-content:center;gap:18px">${mark(300,'#fff','#FFB454','bm')}<div class="wm" style="overflow:hidden;white-space:nowrap;font-weight:700;font-size:170px;line-height:1.45;color:#fff">OSRA <span style="font-weight:600;color:#A7D9D2;font-size:150px">أسرة</span></div></div>`,{w:1700,h:300,c:'flat'});const rg=lg.querySelector('.rg'),dot=lg.querySelector('.dt'),wm=lg.querySelector('.wm');
const ctr=(h,s)=>el(d,`<div style="${s}">${h}</div>`,{c:'flat',s:'translate:-50% -50%;white-space:nowrap'});
const sl=ctr(S.slogan,'font-size:50px;font-weight:600;color:#dff6f2'),ln=ctr(S.launch,'font-size:36px;font-weight:600;color:#FFB454');
const dg=el(d,`<div dir="ltr" style="display:flex;justify-content:center;font-weight:700;font-size:${HH}px;line-height:${HH}px;color:#fff;height:${HH}px;overflow:hidden"><div class="rl"></div><div class="rl"></div></div>`,{w:700,h:HH,c:'flat'});const rl=[...dg.querySelectorAll('.rl')];[[2,12],[7,27]].forEach(([g,n],i)=>{rl[i]._n=n;let h='';for(let k=0;k<=n;k++)h+=`<div style="height:${HH}px">${((g-(n-k))%10+10)%10}</div>`;rl[i].innerHTML=h});
const mo=ctr(S.month,'font-size:76px;font-weight:700;color:#fff'),pl=ctr(S.plat,'font-size:36px;font-weight:600;color:#cdeee9'),ur=ctr('osratech.com','font-size:36px;font-weight:700;color:#FFB454');
const b=T[8];cue(b+.05,'suck_long',.9);cue(b+1.0,'boom',1);cue(b+1.3,'ping',.5);cue(b+2.0,'whoosh',.5);for(let i=0;i<20;i++)cue(b+2.95+1.0*(1-Math.pow(1-i/20,.45)),'tick',.45);cue(b+3.9,'boom',.9);cue(b+3.95,'chime',.5);cue(b+4.6,'text',.4)}

/* ============ bg ============ */
const cv=document.getElementById('bg'),g=cv.getContext('2d');sd=5;const dots=[...Array(80)].map(()=>[R(),R(),RR(.3,1),R()*6]);
const nc=document.createElement('canvas');nc.width=nc.height=256;{const c=nc.getContext('2d'),im=c.createImageData(256,256);for(let i=0;i<im.data.length;i+=4){const v=R()*255;im.data[i]=im.data[i+1]=im.data[i+2]=v;im.data[i+3]=9}c.putImageData(im,0,0)}
// time, centre rgb, edge rgb, ray alpha, particle rgb+alpha
const BG=[[0,[13,62,60],[6,15,18],.10,[127,214,203,.5]],[4.0,[13,62,60],[6,15,18],.10,[127,214,203,.5]],[4.5,[74,18,24],[13,8,11],.07,[255,139,124,.5]],[6.3,[74,18,24],[13,8,11],.07,[255,139,124,.5]],
[6.7,[24,52,62],[8,15,19],.05,[127,214,203,.35]],[T[1]+3.3,[24,52,62],[8,15,19],.05,[127,214,203,.35]],[T[1]+3.6,[86,24,30],[14,9,12],.06,[255,139,124,.5]],[T[1]+5.7,[86,24,30],[14,9,12],.06,[255,139,124,.5]],[T[1]+7.0,[11,92,85],[6,30,30],.10,[255,214,150,.5]],[T[2]-.3,[11,92,85],[6,30,30],.10,[255,214,150,.5]],
[T[2]+.1,[22,44,66],[7,13,20],.05,[150,190,255,.4]],[T[2]+3.4,[22,44,66],[7,13,20],.05,[150,190,255,.4]],[T[2]+3.7,[86,24,30],[14,9,12],.06,[255,139,124,.5]],[T[2]+4.8,[86,24,30],[14,9,12],.06,[255,139,124,.5]],[T[2]+6,[11,92,85],[6,30,30],.10,[255,214,150,.5]],[T[3]-.01,[11,92,85],[6,30,30],.10,[255,214,150,.5]],
[T[3],[247,251,249],[212,230,225],.0,[9,106,98,.22]],[T[4]-.01,[247,251,249],[212,230,225],.0,[9,106,98,.22]],[T[4],[14,136,125],[5,72,67],.09,[255,255,255,.4]],[T[5]-.01,[14,136,125],[5,72,67],.09,[255,255,255,.4]],[T[5],[250,252,251],[205,228,222],0,[9,106,98,.25]],[T[6]-.02,[250,252,251],[205,228,222],0,[9,106,98,.25]],
[T[6]+.02,[58,20,28],[10,8,11],.05,[255,139,124,.45]],[T[6]+3.5,[96,22,28],[14,8,10],.08,[255,139,124,.6]],[T[6]+5.2,[70,20,28],[10,9,13],.05,[255,139,124,.45]],[T[6]+7,[20,56,64],[7,15,19],.05,[127,214,203,.4]],[T[7]-.1,[20,56,64],[7,15,19],.05,[127,214,203,.4]],
[T[7]+.3,[48,84,60],[12,28,26],.07,[220,235,200,.45]],[T[7]+2.7,[48,84,60],[12,28,26],.07,[220,235,200,.45]],[T[7]+3.0,[36,48,104],[9,12,30],.04,[200,214,255,.6]],[T[7]+4.0,[36,48,104],[9,12,30],.04,[200,214,255,.6]],[T[7]+4.3,[84,62,24],[24,18,12],.07,[255,214,150,.45]],[T[7]+5.4,[84,62,24],[24,18,12],.07,[255,214,150,.45]],[T[7]+6,[48,84,60],[12,28,26],.09,[220,235,200,.45]],[T[8]-.01,[48,84,60],[12,28,26],.09,[220,235,200,.45]],[T[8],[14,128,118],[4,40,39],.14,[255,214,150,.55]]];
function bg(t){let i=1;while(i<BG.length-1&&t>=BG[i][0])i++;const a=BG[i-1],b=BG[i],p=P(t,a[0],b[0]),mx=(u,v)=>u.map((x,k)=>L(x,v[k],p));const c0=mx(a[1],b[1]),c1=mx(a[2],b[2]),ra=L(a[3],b[3],p),pc=mx(a[4],b[4]);
 const cx=960+Math.sin(t*.4)*180,cy=480+Math.cos(t*.33)*90;let G=g.createRadialGradient(cx,cy,60,cx,cy,1250);const f=c=>`rgb(${c.map(x=>x|0).slice(0,3)})`;G.addColorStop(0,f(c0));G.addColorStop(.45,f(c0.map((x,k)=>L(x,c1[k],.55))));G.addColorStop(1,f(c1));g.fillStyle=G;g.fillRect(0,0,1920,1080);
 if(ra>.005){const h=rg2;h.setTransform(1,0,0,1,0,0);h.clearRect(0,0,480,270);h.filter='blur(7px)';h.setTransform(.25,0,0,.25,cx/4,cy/4);for(let k=0;k<16;k++){const an=k/16*6.283+t*.07+Math.sin(k*9)*.2,w=.05+.045*Math.sin(k*5+t*.5);const gr=h.createRadialGradient(0,0,60,0,0,1400);gr.addColorStop(0,`rgba(200,255,245,${ra*1.1})`);gr.addColorStop(1,'rgba(200,255,245,0)');h.fillStyle=gr;h.beginPath();h.moveTo(0,0);h.arc(0,0,1400,an-w,an+w);h.fill()}g.drawImage(rc,0,0,1920,1080)}
 dots.forEach(([x,y,s,o])=>{const X=((x*1920+t*22*s*M)%1980+1980)%1980-30,Y=((y*1080-t*30*s)%1140+1140)%1140-30;g.fillStyle=`rgba(${pc[0]|0},${pc[1]|0},${pc[2]|0},${pc[3]*s*(.5+.5*Math.sin(t*1.4+o))})`;g.beginPath();g.arc(X,Y,1.4+s*2.6,0,7);g.fill()});
 g.fillStyle=g.createPattern(nc,'repeat');g.fillRect(0,0,1920,1080)}
const rc=document.createElement('canvas');rc.width=480;rc.height=270;const rg2=rc.getContext('2d');
const wA=document.getElementById('wipeA'),wB=document.getElementById('wipeB'),fl=document.getElementById('flash');
const WP=[[T[5],'#FFB454','#eaf4f1'],[T[3],'#FFB454','#eaf4f1'],[T[4],'#FFB454','#0a6c64'],[T[8],'#FFB454','#0a5d57']];
function wipes(t){let a=0,b=0,ob=1,w;for(const x of WP)if(t>x[0]-.5&&t<x[0]+.35)w=x;if(w){a=ei(P(t,w[0]-.42,w[0]-.08));b=ei(P(t,w[0]-.26,w[0]));ob=1-P(t,w[0]+.02,w[0]+.3);wA.style.background=w[1];wB.style.background=w[2]}
 wA.style.transform=`scale(${a*11.5})`;wA.style.visibility=w&&a>0&&t<w[0]+.01?'visible':'hidden';wB.style.transform=`scale(${b*11.5})`;wB.style.opacity=ob;wB.style.visibility=w&&b>0?'visible':'hidden';
 let c='',o=0;const F=[[T[1]-.12,T[1]+.35,'#ff8b7c',.9],[T[6]-.12,T[6]+.4,'#fff',.85],[T[6]+3.53,T[6]+3.95,'#ff8b7c',.5]];for(const f of F)if(t>f[0]&&t<f[1]){c=f[2];const m=f[0]+.12;o=f[3]*(t<m?P(t,f[0],m):1-P(t,m,f[1]))}
 fl.style.background=c;fl.style.opacity=o;fl.style.visibility=o>0?'visible':'hidden'}
window.seek=t=>{bg(t);for(const s of scenes){const on=t>=s.a&&t<s.b;s.d.style.display=on?'':'none';if(on)s.upd(t-s.t0)}
 for(const c of caps){const on=t>=c.a&&t<c.b+.35;c.d.style.display=on?'':'none';if(!on)continue;const x=eio(P(t,c.b,c.b+.3));if(c.note){c.d.style.opacity=.62*P(t,c.a,c.a+.4)*(1-x);continue}
  if(c.chip){const q=eo5(P(t,c.a,c.a+.5));c.d.style.opacity=q*(1-x);c.d.style.transform=`translateX(${(1-q)*-50*M}px)`;continue}
  c.ws.forEach((w,i)=>{const p=eo5(P(t,c.a+i*.06,c.a+.55+i*.06));w.style.transform=`translateY(${(1-p)*115}%) rotate(${(1-p)*6*M}deg)`});c.d.style.opacity=1-x;c.d.style.transform=`translateY(${-x*50}px)`}
 wipes(t)};
caps.forEach(c=>{if(!c.note&&!c.chip)CUES.push([+c.a.toFixed(3),'text',.35,0])});
window.CUES=CUES;window.END=END;window.TT=T;seek(0);
