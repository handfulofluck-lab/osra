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
    ball(-1.75 if AR else 2.25,1.7,4.95,.62,mat('#FFB84A',emit=.55))  # the sun is the dot of the OSRA mark
    bed(.15,.1,.62,s=1.12,rz=-.16)
    o=quilt(-.55,1.72,1.9,.86,'lav',bump=((.35,0,.3,.55),)); o.scale=(1.12,)*3; o.location=(.15,.1,.62); o.rotation_euler[2]=-.16
    maya((-.72,-.05,1.5),rz=.12,hips=(0,0,.12),feet=(((.1,-.1,.05),(.6,0,.05)),((.3,-.1,.05),(.7,0,.05))),arms=(((-.78,-.05,1.2),(-.72,-.02,1.95)),((.78,-.05,1.2),(.74,-.02,1.95))),top='lav',legs='lav',face='happy',head=(-.1,0,-.06))
    cyl(-2.45,-.55,.62,.42,.62,'white',bev=.06); lamp(-2.55,-.45,1.24); o=prism(rrect(.3,.54,.05),.05,(0,0,0),'ink',.015); o.location=(-2.22,-.72,1.28); o.rotation_euler=(math.pi/2,0,.3)
    tree(3.05,.6,.34,1.05,'teal',0); tree(3.35,-.9,.34,.75,'sage',1); tree(-3.3,.7,.34,.85,'teal',2)
    for sx in(0,.3): o=ball(.9+sx,-2.3,.72,.16,None,(.75,1.5,.6)); o.data.materials.append(cloth('red'))
    if D: shoot(-3.7,-19,6.8,-3.7,2.45,44)
    else: shoot(0,-24,9.5,0,2.25,92,h=1100)
if name=='chat':
    light()
    cyl(0,.2,0,3.0,.26,'sand',bev=.1,v=160); o=ball(0,.35,.72,1.15,None,(1.15,1,.55)); o.data.materials.append(cloth('teal'))
    maya((0,-.25,.95),hips=(0,0,.22),feet=(((-.42,-.75,.3),(-.45,-1.0,-.45)),((.42,-.75,.3),(.45,-1.0,-.45))),arms=(((-.62,-.3,.5),(-.17,-.66,.62)),((.62,-.3,.5),(.17,-.66,.62))),phone=((0,-.82,.78),(-.55,0,0)),face='worried',head=(.22,0,0),look=(0,-.9))
    bubble(-2.35 if D else -2.9,1.1,4.1,2.1 if D else 2.3,1.0,'white',(1.6,1.1),'mint',1,.1); bubble(2.9,1.2,4.5,2.1,.9,'mint',(1.4,.9),'sea',-1,-.1); bubble(-2.75 if D else -3.2,.6,2.3,1.7,.8,'sea',(1.0,),'mint',1,.1)
    bubble(2.95,-.1,2.7,2.7,1.25,'red',(2.0,1.5),'#F3C3C0',-1,-.16)
    if D: shoot(-3.3,-19,5.0,-3.3,2.6,44)
    else: shoot(0,-20,5.4,0,2.5,78)

# The page overlays copy on the outer 45%. Keep the island on the other
# half, then reframe the same geometry under the copy for small screens.
def frame(aim=2.5, height=6.6):
    if D:
        shoot(-4.05, -20, height, -4.05, aim, 43)
    else:
        shoot(0, -22, height + .55, 0, aim, 94)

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
    # A way that leads down into the dark.
    for i, shade in enumerate(('#1E4A52', '#16363E', '#0E242B', '#071519', '#020708')):
        prism(rrect(2.61 - .42*i, 4.91 - .6*i, .36 - .04*i), .05, (x, .26 - .008*i, 3.195 - .3*i), mat(shade, rough=.9, coat=0), 0)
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
    bubble(.1, -.48, 3.75, 2.45, 1.3, 'red', (1.75, 1.4, .9),
           '#FFDBD5', 1, -.08)
    frame(2.58, 7.1)

if name == 'sos':
    light(2.65, .55, '#FFDCA8')
    island(r=3.76)
    for x, y, size, shade, kind in ((-2.18, .9, 1.72, 'teal', 0),
                                    (-2.65, -.4, .95, 'sage', 1),
                                    (2.25, 1.2, 1.43, 'sea', 1),
                                    (2.64, -.2, .82, 'sage', 0)):
        tree(x, y, .62, size, shade, kind)
    # An empty park bench, well behind her silhouette.
    for x in (-1.68, -.22):
        for y in (.96, 1.36):
            cyl(x, y, .62, .06, .52, 'deep', bev=.02)
        cyl(x, 1.36, 1.06, .055, .67, 'deep', bev=.02)
    box(-.95, 1.16, 1.08, 1.92, .63, .14, 'sand')
    box(-.95, 1.3, 1.42, 1.92, .13, .31, 'sand')
    maya((-.21, -.88, .62), face='worried', look=(.57, .42),
         arms=(((-.65, 0, 1.12), (-.58, -.23, .77)),
               ((.83, -.04, 1.83), (1.07, -.24, 2.45))),
         phone=((1.12, -.47, 2.75), (-.1, 0, -.08)))
    for radius, shade in ((.27, 'red'), (.57, 'red'), (.87, 'red')):
        points = [(.91 + radius*math.sin(t/20), -1.35, 3.78 + radius*math.cos(t/20))
                  for t in range(-20, 21)]
        path(points, shade, r=.066, poly=True)
        for p in (points[0], points[-1]):
            ball(*p, .066, shade)
    cloud(-1.56, 2.6, 4.18, .58)
    frame(2.24, 5.8)

def wall_clock(x, y, z):
    # 19:20 on both pages. Compensate for the Arabic reflection once.
    cyl(x, y, z-.115, 1.21, .23, 'teal', rx=math.pi/2)
    cyl(x, y-.14, z-.04, 1.09, .08, 'white', .035, rx=math.pi/2)
    for i in range(12):
        a = math.pi*i/6
        ball(x + .91*math.sin(a), y-.19, z + .91*math.cos(a), .05, 'mint')
    for minutes, length, shade in ((20, .82, 'deep'), (35 + 20/12, .6, 'red')):
        a = math.pi*minutes/30 * (-1 if AR else 1)
        tip = (x + length*math.sin(a), y-.235, z + length*math.cos(a))
        path([(x, y-.235, z), tip], shade, r=.062, poly=True)
        ball(*tip, .062, shade)
    ball(x, y-.26, z, .112, 'amber')

if name == 'ask':
    light(2.5, .62, '#FFDEB4')
    cyl(0, 0, 0, 3.67, .28, 'sand', bev=.13, v=180)
    wall_clock(0, 1.4, 4.23)
    for x in (-2.18, 2.18):
        for y in (-.59, .62):
            cyl(x, y, .28, .14, .39, 'deep')
    box(0, .04, .53, 5.62, 1.94, .54, 'teal', .22)
    box(0, .83, .82, 5.5, .58, 1.72, 'sea', .27)
    for side in (-1, 1):
        box(2.57*side, .04, .77, .56, 2.04, 1.07, 'sea', .25)
        box(1.14*side, -.17, .97, 2.26, 1.6, .44, 'mint', .2)
    maya((-1.37, -.33, 1.4), rz=.24, hips=(0, 0, .31),
         feet=(((-.28, -.64, .24), (-.28, -.82, -.32)),
               ((.28, -.64, .24), (.29, -.81, -.32))),
         arms=(((-.54, -.28, .56), (-.23, -.66, .63)),
               ((.54, -.26, .56), (.23, -.66, .63))),
         phone=((0, -.82, .76), (-.43, 0, 0)),
         head=(-.1, 0, .25), look=(.74, .4))
    dad((1.43, -.26, 1.4), rz=-.19, hips=(0, 0, .35),
        feet=(((-.39, -.98, .23), (-.38, -1.06, -.89)),
              ((.4, -.98, .23), (.4, -1.08, -.89))),
        arms=(((-.61, -.28, .9), (-.24, -.72, .94)),
              ((.61, -.28, .9), (.24, -.72, .94))),
        phone=((0, -.89, 1.02), (-.42, 0, 0)),
        head=(.08, 0, -.23), look=(-.73, -.44))
    frame(2.56, 5.81)

if name == 'sleep':
    light(1.12, .41, '#BED4FF', '#919CE5')
    area((-1, -3, 4.5), (-.75, 0, 2), 4, 91, '#DCD9FF')
    island(r=3.9)
    ring(.25, 1.7, 2.95, 2.6, .38, mat('lav', emit=.33))
    keep_at(.25)
    # A crescent cut from two arcs, with no opaque background disc.
    moon = [(math.cos(a), math.sin(a)) for a in
            (math.radians(60 + i*5) for i in range(49))]
    moon += [(.5 - .7*math.sin(i*math.pi/36), -math.sqrt(.75)*math.cos(i*math.pi/36))
             for i in range(1, 36)]
    prism(moon, .2, (-3.75 if D else -2.9, 2.67, 5.0 if D else 5.05), mat('sand', emit=1.1), .055)
    # Keep the pillow, child and quilt in bed-local coordinates.
    mattress = bed(.15, .1, .62, s=1.12, rz=-.16)
    sleeper = maya((1.02, -.12, 1.16), s=.78, face='sleep', top='lav', legs='lav',
                   arms=(((-.4, .05, .85), (-.36, .1, .5)),
                         ((.4, .05, .85), (.36, .1, .5))))
    sleeper.rotation_euler[1] = -1.38
    sleeper.parent = mattress
    cover = quilt(-.28, 1.61, 1.9, .91, 'lav',
                  bump=((.0, -.08, .5, .62), (.95, -.06, .5, .62)))
    cover.parent = mattress
    cyl(-2.45, -.55, .62, .42, .62, 'white')
    lamp(-2.55, -.45, 1.24, lit=0)
    dark = prism(rrect(.3, .54, .05), .05, (-2.22, -.72, 1.28), 'ink', .015)
    dark.rotation_euler = (math.pi/2, 0, .3)
    tree(3.05, .6, .34, 1.05, 'teal', 0)
    tree(3.35, -.9, .34, .75, 'sage', 1)
    tree(-3.3, .7, .34, .85, 'teal', 2)
    frame(2.46, 7.57)

if name == 'close':
    light(2.9, .56, '#FFE4BC')
    island(r=3.93)
    ring(0, 1.84, 3.01, 2.71, .38)
    keep_at(0)
    house(.04, .65, .62, 1.92, lit=.65)
    tree(-2.59, .63, .62, 1.22, 'sage', 1)
    tree(2.62, .64, .62, 1.05, 'teal', 0)
    # The two wrists meet at the same depth. kid() projects each palm
    # another .1 along its forearm.
    maya((-.88, -1.58, .62), head=(-.16, 0, .36), look=(.65, .58),
         arms=(((-.59, -.05, 1.1), (-.55, -.19, .77)),
               ((.62, -.06, 1.18), (.82, -.15, 1.3))))
    dad((.89, -1.58, .62), head=(.18, 0, -.31), look=(-.65, -.57),
        arms=(((-.58, -.03, 1.95), (-.83, -.15, 1.42)),
              ((.6, 0, 2.02), (.63, -.12, 1.46))))
    frame(2.63, 6.23)
