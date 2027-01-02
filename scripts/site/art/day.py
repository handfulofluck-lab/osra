# The child's day. python day.py <scene> <d|m> <en|ar> <scale> <samples>  ->  out/<scene>-<shape>-<lang>.png
import sys,math,os; HERE=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,HERE); from kid import *
name,shape,lang,scale,samples=sys.argv[1],sys.argv[2],sys.argv[3],float(sys.argv[4]),int(sys.argv[5])
AR=lang=='ar'; D=shape=='d'; W,H=(2400,1200) if D else (1000,1000)
def light(p=3.0,w=.6,col='#FFF1DC',sky='#CFEDE7'): world(sky,w); sun((48,0,-38),p,8,col); floor()
def shoot(x,y,z,ax,az,lens,w=None,h=None):
    """camera; az = height it looks at. Arabic is the same place mirrored, the ring, clocks and app screens are not (kit.mirror)"""
    k=1
    if AR: mirror(); k=-1
    cam((k*x,y,z),(k*ax,0,az),lens); render(f'{HERE}/out/{name}-{shape}-{lang}.png',w or W,h or H,scale,samples)
# Maya looks the same in every scene: two buns, amber jumper (night: lavender), green trousers, white shoes
def maya(*a,**k): k={**dict(sk='a',hr='a',hair='buns',top='amber',legs='deep',shoes='white'),**k}; return kid(*a,**k)
def dad(*a,**k): k={**dict(sk='a',hr='a',hair='short',top='sea',legs='ink',shoes='white',adult=1),**k}; return kid(*a,**k)
def island(x=0,y=0,r=3.6): cyl(x,y,0,r,.34,'sea',bev=.14,v=180); cyl(x+.05,y+.05,.34,r*.8,.28,'mint',bev=.12,v=180)
reset()
if name=='wake':
    light(); island(r=3.9); ring(.25,1.7,2.95,2.6,.38); keep_at(.25)
    ball(-3.9,3.6,4.0,1.0,mat('#FFB84A',emit=.55))
    bed(.15,.1,.62,s=1.12,rz=-.16)
    o=quilt(-.55,1.72,1.9,.86,'lav',bump=((.35,0,.3,.55),)); o.scale=(1.12,)*3; o.location=(.15,.1,.62); o.rotation_euler[2]=-.16
    maya((-.72,-.05,1.5),rz=.12,hips=(0,0,.12),feet=(((.1,-.1,.05),(.6,0,.05)),((.3,-.1,.05),(.7,0,.05))),arms=(((-.78,-.05,1.2),(-.72,-.02,1.95)),((.78,-.05,1.2),(.74,-.02,1.95))),top='lav',legs='lav',face='happy',head=(-.1,0,-.06))
    cyl(-2.45,-.55,.62,.42,.62,'white',bev=.06); lamp(-2.55,-.45,1.24); o=prism(rrect(.3,.54,.05),.05,(0,0,0),'ink',.015); o.location=(-2.22,-.72,1.28); o.rotation_euler=(math.pi/2,0,.3)
    tree(3.05,.6,.34,1.05,'teal',0); tree(3.35,-.9,.34,.75,'sage',1); tree(-3.3,.7,.34,.85,'teal',2)
    for sx in(0,.3): o=ball(.9+sx,-2.3,.72,.16,None,(.75,1.5,.6)); o.data.materials.append(cloth('red'))
    cloud(4.6,3,5.3,.5,'mint')
    if D: shoot(-3.7,-19,6.8,-3.7,2.45,44)
    else: shoot(0,-24,9.5,0,2.2,82,h=1100)
if name=='chat':
    light()
    cyl(0,.2,0,3.0,.26,'sand',bev=.1,v=160); o=ball(0,.35,.72,1.15,None,(1.15,1,.55)); o.data.materials.append(cloth('teal'))
    maya((0,-.25,.95),hips=(0,0,.22),feet=(((-.42,-.75,.3),(-.45,-1.0,-.45)),((.42,-.75,.3),(.45,-1.0,-.45))),arms=(((-.62,-.3,.5),(-.17,-.66,.62)),((.62,-.3,.5),(.17,-.66,.62))),phone=((0,-.82,.78),(-.55,0,0)),face='worried',head=(.22,0,0),look=(0,-.9))
    bubble(-2.9,1.1,4.1,2.3,1.0,'white',(1.6,1.1),'mint',1,.1); bubble(2.9,1.2,4.5,2.1,.9,'mint',(1.4,.9),'sea',-1,-.1); bubble(-3.2,.6,2.3,1.7,.8,'sea',(1.0,),'mint',1,.1)
    bubble(2.95,-.1,2.7,2.7,1.25,'red',(2.0,1.5),'#F3C3C0',-1,-.16)
    if D: shoot(-3.3,-19,5.0,-3.3,2.6,44)
    else: shoot(0,-20,5.4,0,2.5,70)
