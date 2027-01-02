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

# The page overlays copy on the outer 45%. Keep the island on the other
# half, then reframe the same geometry under the copy for small screens.
def frame(aim=2.5, height=6.6):
    if D:
        shoot(-4.05, -20, height, -4.05, aim, 43)
    else:
        shoot(0, -22, height + .55, 0, aim, 82)

if name == 'school':
    light()
    island(r=3.95)
    school(-.22, 1.28, .62, mir=AR)
    pin(-.22, 1.15, 3.43, .96, 'red')
    tree(-3.08, .55, .34, 1.26, 'teal', 1)
    tree(2.93, -.36, .62, 1.05, 'sea')
    # Broad paving stones lead the eye from the foreground to the door.
    for i in range(4):
        box(-.26 - .22*i, -.09 - .59*i, .62, 1.04, .49, .065, 'sand', .03, -.32)
    maya((-1.33, -1.52, .63), s=.95, rz=1.22, bag='red',
         feet=(((-.28, -.18, .55), (-.29, -.39, .16)),
               ((.29, .04, .46), (.3, .39, .24))),
         arms=(((-.53, .2, 1.18), (-.57, .43, .93)),
               ((.5, -.26, 1.17), (.39, -.61, 1.3))),
         head=(-.14, 0, .16), look=(.65, .4))
    cloud(2.42, 2.7, 4.74, .53, 'white')
    frame()

if name == 'link':
    light()
    island()
    # The raised rim makes the screen read as a recessed threshold.
    x = .85
    prism(rrect(2.86, 5.15, .45), .56, (x, .58, 3.195), 'teal', .12)
    prism(rrect(2.61, 4.91, .36), .09, (x, .26, 3.195), '#0C1C29', .04)
    prism(rrect(.74, .14, .07), .05, (x, .19, 5.4), 'sea', .02)
    for i in range(3):
        box(x, -.12 - .42*i, .62, 2.39, .45, .17*(3-i), 'white', .05)
    for side in (-1, 1):
        px = x + side*1.47
        cyl(px, -.69, .62, .24, .18, 'deep')
        cyl(px, -.69, .76, .12, 1.74, 'teal')
        ball(px, -.69, 2.52, .145, 'amber')
    box(x, -.86, 1.84, 3.38, .18, .53, 'white', .06)
    for i in range(-2, 3):
        prism([(-.26, -.24), (.04, -.24), (.26, .24), (-.04, .24)],
              .035, (x + .62*i, -.963, 2.105), 'red', .012)
    maya((-1.81, -1.15, .62), rz=.57, head=(-.13, 0, .36),
         face='calm', look=(.8, .35))
    tree(-2.53, .89, .62, 1.19, 'sage', 1)
    tree(2.89, .28, .34, .76, 'sea')
    frame(2.62, 5.68)

if name == 'ai':
    light(1.45, .36, '#CFECFF', '#99C5CD')
    cyl(0, .14, 0, 3.96, .32, 'ink', bev=.15, v=180)
    # Low, staggered rows leave a pocket of clear space below the lifted line.
    for row, count in enumerate((5, 6, 5, 4)):
        for i in range(count):
            x = (i - (count-1)/2) * 1.26
            y = 1.91 - row*1.18
            z = 1.68 - .29*row + .09*((row+i) % 3)
            bubble(x, y, z, 1.16, .59, ('mint', 'white', 'lav')[(2*row+i) % 3],
                   (.5,), 'sea', 1 if i % 2 else -1, -.065*x, d=.19)
    ring(0, 1.1, 3.65, 1.98, .26, mat('mint', emit=1.42))
    keep_at(0)
    area((0, .56, 5.12), (0, -.48, 3.3), 2.4, 175, '#B9FFF1')
    area((0, -4, 4.2), (0, -.48, 3.6), 3, 105, '#FFF0DC')
    bubble(0, -.48, 3.8, 2.86, 1.41, 'red', (2.12, 1.74, 1.06),
           '#FFDBD5', 1, -.08)
    frame(2.58, 7.1)
