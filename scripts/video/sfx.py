import os; ROOT=os.path.dirname(os.path.abspath(__file__)); os.chdir(ROOT); os.makedirs("out",exist_ok=True)
import json,sys,numpy as np
from scipy.signal import butter,sosfilt,fftconvolve
from scipy.io import wavfile
SR=48000;rng=np.random.default_rng(3)
cues=json.load(open(f'out/cues_{sys.argv[1]}.json'));END=cues['end'];N=int(SR*(END+.6))
bus=np.zeros((N,2));wet=np.zeros((N,2))
T=lambda d:np.arange(int(SR*d))/SR
nz=lambda n:rng.standard_normal(n)
def bp(x,lo,hi,o=2):return sosfilt(butter(o,[lo,hi],'band',fs=SR,output='sos'),x)
def lp(x,f,o=2):return sosfilt(butter(o,f,'low',fs=SR,output='sos'),x)
def hp(x,f,o=2):return sosfilt(butter(o,f,'high',fs=SR,output='sos'),x)
def sweepn(d,f0,f1,q=.55):  # noise with moving band, via crossfaded blocks
    n=int(SR*d);src=nz(n+4096);out=np.zeros(n+4096);B=1024;w=np.hanning(2*B)
    for i in range(0,n,B):
        f=f0*(f1/f0)**(i/n);seg=src[i:i+2*B]
        if len(seg)<2*B:break
        out[i:i+2*B]+=bp(np.concatenate([np.zeros(0),seg]),max(40,f*(1-q)),min(20000,f*(1+q)),1)*w
    return out[:n]
def env(t,a,r):return np.minimum(t/a,1)*np.exp(-np.maximum(t-a,0)/r)
def bell(d,pk):t=T(d)/d;return np.where(t<pk,(t/pk)**2.2,((1-t)/(1-pk))**2.2)
def chirp(d,f0,f1):t=T(d);k=np.log(f1/f0)/d;return np.sin(2*np.pi*f0*(np.exp(k*t)-1)/k)
norm=lambda x:x/(np.abs(x).max()+1e-9)
def click(f=2600,d=.03,r=.004):t=T(d);return norm(bp(nz(len(t)),f*.6,f*1.6)*np.exp(-t/r))
S={}
def reg(n,x,g,rv=.15):S[n]=(norm(x)*g,rv)
reg('whoosh',sweepn(.62,300,2600)*bell(.62,.45),.42,.25)
reg('whoosh_long',sweepn(1.5,160,2000)*bell(1.5,.6)+.5*lp(nz(int(SR*1.5)),120)*bell(1.5,.5),.42,.3)
reg('fly',sweepn(.42,900,3200)*bell(.42,.4),.3,.25)
reg('text',sweepn(.28,1500,5200)*bell(.28,.3),.13,.2)
t=T(.9);reg('stop',chirp(.9,240,34)*np.exp(-t/.35)+.35*lp(nz(len(t)),700)*np.exp(-t/.08),.75,.35)
t=T(1.5);reg('alarmlow',(np.sin(2*np.pi*46*t)+.5*np.sin(2*np.pi*92.6*t)*(.6+.4*np.sin(2*np.pi*7*t)))*env(t,.06,.55),.6,.2)
reg('dive',sweepn(.95,200,5200)*bell(.95,.86)+.9*chirp(.95,38,110)*bell(.95,.86),.6,.3)
t=T(.2);reg('msg',np.sin(2*np.pi*(520+900*np.exp(-t/.02))*t)*np.exp(-t/.045)+.25*np.sin(2*np.pi*1180*t)*np.exp(-t/.03),.3,.15)
reg('sent',chirp(.16,480,1100)*bell(.16,.35),.22,.15)
reg('tick',click(3200,.03,.003),.2,.08)
reg('key',click(2300,.045,.006)+.0,.26,.06)
t=T(.9);reg('sub',chirp(.9,88,40)*np.exp(-t/.3),.75,.12)
t=T(.75);reg('scan',(chirp(.75,700,2400)*.35+.2*chirp(.75,1407,4830)+.6*norm(sweepn(.75,2500,7000)))*bell(.75,.6)*(0.7+.3*np.sign(np.sin(2*np.pi*34*t))),.2,.3)
reg('lift',sweepn(.4,500,2400)*bell(.4,.6)+.6*chirp(.4,90,240)*bell(.4,.7),.3,.25)
t=T(.35);reg('stamp',chirp(.35,190,58)*np.exp(-t/.07)+.5*bp(nz(len(t)),900,4200)*np.exp(-t/.012),.62,.2)
reg('suck',sweepn(.45,400,3800)*bell(.45,.93),.36,.15)
reg('suck_long',sweepn(1.0,180,4200)*bell(1.0,.95)+.7*chirp(1.0,36,120)*bell(1.0,.95),.55,.2)
# phone buzz + short alert ping
t=T(1.15);bz=np.sign(np.sin(2*np.pi*158*t))*.5+np.sin(2*np.pi*158*t);gate=((t<.2)|((t>.3)&(t<.52))).astype(float);gate=lp(gate,60,1)
pg=np.zeros(len(t));
for a,f in((0,1318),(.13,1760)):
    k=int(a*SR);u=t[:len(t)-k];pg[k:]+=(np.sin(2*np.pi*f*u)+.35*np.sin(2*np.pi*f*2.76*u)*np.exp(-u/.05))*np.exp(-u/.22)*np.minimum(u/.002,1)
reg('notify',.42*lp(bz,900)*gate+.75*pg,.62,.3)
t=T(.12);reg('tap',np.sin(2*np.pi*(180+500*np.exp(-t/.006))*t)*np.exp(-t/.022)+.3*np.pad(click(3000),(0,len(t)-int(SR*.03))),.4,.1)
reg('open',sweepn(.4,350,1700)*bell(.4,.35)+.4*chirp(.4,160,320)*bell(.4,.3),.26,.2)
t=T(.4);reg('thud',chirp(.4,130,48)*np.exp(-t/.09)+.12*lp(nz(len(t)),1500)*np.exp(-t/.02),.6,.15)
reg('wipe',sweepn(.7,240,3400)*bell(.7,.7)+.8*chirp(.7,50,150)*bell(.7,.8),.5,.25)
t=T(.13);reg('pop',np.sin(2*np.pi*(300*t+1500*t*t))*np.exp(-t/.035),.3,.15)
t=T(.8);reg('burst',chirp(.8,170,38)*np.exp(-t/.2)+.7*bp(nz(len(t)),300,5000)*np.exp(-t/.09),.68,.35)
t=T(.2);lk=.8*np.sin(2*np.pi*(150+260*np.exp(-t/.008))*t)*np.exp(-t/.03);c=click(2700,.05,.005);lk[:len(c)]+=.6*c;k=int(.045*SR);c2=click(4100,.04,.004);lk[k:k+len(c2)]+=.5*c2;reg('lock',lk,.42,.15)
sw=np.zeros(int(SR*.09));c=click(1900,.04,.004);sw[:len(c)]+=c;k=int(.03*SR);c=click(3400,.04,.003);sw[k:k+len(c)]+=.7*c;reg('switch',sw,.32,.12)
t=T(1.9);reg('boom',chirp(1.9,96,30)*np.exp(-t/.5)+.3*lp(nz(len(t)),420)*np.exp(-t/.16),.88,.4)
t=T(.35);reg('press',chirp(.35,260,60)*np.exp(-t/.06)+.35*np.pad(click(1500,.06,.008),(0,len(t)-int(SR*.06))),.65,.15)
t=T(.2);reg('beep',(np.sin(2*np.pi*980*t)+.3*np.sin(2*np.pi*1960*t))*np.minimum(t/.004,1)*np.where(t<.11,1,np.exp(-(t-.11)/.015))+.8*chirp(.2,90,60)*np.exp(-t/.06),.38,.2)
t=T(1.8);reg('shock',chirp(1.8,150,27)*np.exp(-t/.45)+.6*sweepn(1.8,3800,200)*np.exp(-t/.35)*8,.92,.45)
t=T(.3);reg('siren',np.tanh(2*np.sin(2*np.pi*(860*t+(120/(2*np.pi*3.3))*np.sin(2*np.pi*3.3*t))))*np.minimum(t/.01,1)*np.minimum((.3-t)/.03,1)+.7*lp(np.sign(np.sin(2*np.pi*158*t)),800),.33,.3)
t=T(.7);reg('pin',chirp(.7,210,46)*np.exp(-t/.13)+.4*bp(nz(len(t)),1200,5200)*np.exp(-t/.02),.75,.3)
t=T(.9);reg('ping',np.sin(2*np.pi*1240*t)*np.exp(-t/.2)*np.minimum(t/.003,1),.2,.5)
t=T(.5);reg('mode',chirp(.5,120,52)*np.exp(-t/.12)+.4*norm(sweepn(.5,2600,700))*np.exp(-t/.12),.5,.2)
t=T(.7);reg('chime',(np.sin(2*np.pi*1568*t)+.4*np.sin(2*np.pi*3136*t)*np.exp(-t/.05))*np.exp(-t/.16)*np.minimum(t/.003,1),.2,.4)
G=dict(msg=2,sent=2,tick=2.2,key=2.2,text=2,fly=1.7,tap=1.5,pop=1.8,lock=1.5,switch=1.9,open=1.6,scan=1.7,lift=1.5,suck=1.4,whoosh=1.4,whoosh_long=1.3,mode=1.3,chime=1.8,ping=1.8,beep=1.4,boom=.8,shock=.8,stop=.85,alarmlow=.75,sub=.8)
missing=set()
for tm,n,v,p in cues['c']:
    if n not in S:missing.add(n);continue
    x,rv=S[n];i=int(tm*SR);x=x*v*G.get(n,1)*(1 if n not in('key','tick','lock','fly') else rng.uniform(.8,1.1));x=x[:N-i];a=(max(-1,min(1,p))+1)*np.pi/4
    st=np.stack([x*np.cos(a),x*np.sin(a)],1)*1.2;bus[i:i+len(x)]+=st;wet[i:i+len(x)]+=st*rv
print('missing',missing)
t=T(1.6);ir=np.stack([hp(nz(len(t)),250)*np.exp(-t/.32) for _ in range(2)],1);ir/=np.sqrt((ir**2).sum(0))
for c in range(2):bus[:,c]+=fftconvolve(wet[:,c],ir[:,c])[:N]*.9
air=np.stack([lp(nz(N),500,1) for _ in range(2)],1);bus+=air/np.abs(air).max()*.006
g=np.ones(N);f=int(.5*SR);e=int(END*SR);g[e-f:e]=np.linspace(1,0,f);g[e:]=0
bus*=g[:,None];bus=np.tanh(bus*1.35)/np.tanh(1.35);bus*=.89/np.abs(bus).max()
wavfile.write(f'out/sfx_{sys.argv[1]}.wav',SR,(bus[:e]*32767).astype(np.int16))
