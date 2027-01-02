import sys,math,os; HERE=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,HERE); from kit import *
from kid import kid
name,shape,lang,scale,samples=sys.argv[1],sys.argv[2],sys.argv[3],float(sys.argv[4]),int(sys.argv[5])
AR=lang=='ar'; D=shape=='d'
W,H=(2400,1200) if D else (1000,1000)
def day(p=3.0,w=.6,col='#FFF1DC',sky='#CFEDE7'): world(sky,w); sun((48,0,-38),p,8,col); floor()
def shoot(x,y,z,ax,az,lens,sx=0,w=None,h=None):
    k=1
    if AR: mirror(); k=-1
    cam((k*x,y,z),(k*ax,0,az),lens,sx*k); w=w or W;h=h or H;out=f'{HERE}/out/{name}-{shape}-{lang}'
    if not ROLL: return render(out+'.png',w,h,scale,samples)
    import json; from bpy_extras.object_utils import world_to_camera_view as wc
    b=bpy.data.objects['marble']; b.hide_render=True; s=bpy.context.scene; s.render.resolution_x=w; s.render.resolution_y=h; bpy.context.view_layer.update()
    render(out+'.png',w,h,scale,samples)
    from mathutils import Vector
    Q=[]
    for p in ROLL['pts']:
        v=Vector((k*p[0],p[1],p[2])); a=wc(s,s.camera,v); Q.append((a.x*100,(1-a.y)*100*h/w,1/a.z))
    b.hide_render=False
    for o in bpy.data.objects:
        if o.name!='marble' and o.type in('MESH','CURVE'): o.is_shadow_catcher=True
    a=Q[-1]; R=ROLL['r']*s.camera.data.lens/36*a[2]*100; B=(a[0]-R*3.4,a[1]-R*1.25,a[0]+R*3.4,a[1]+R*3.2)
    s.render.use_border=True; s.render.use_crop_to_border=True
    s.render.border_min_x=max(0,B[0]/100); s.render.border_max_x=min(1,B[2]/100); hh=100*h/w; s.render.border_max_y=min(1,1-B[1]/hh); s.render.border_min_y=max(0,1-B[3]/hh)
    B=(s.render.border_min_x*100,(1-s.render.border_max_y)*hh,s.render.border_max_x*100,(1-s.render.border_min_y)*hh)
    render(out+'-ball.png',w,h,scale,samples)
    json.dump(dict(w=w,h=h,box=B,ball=(a[0],a[1]),path=[(round(q[0]-a[0],2),round(q[1]-a[1],2),round(q[2]/a[2],3)) for q in Q]),open(out+'.json','w'))
ROLL={}
def marble(P,f,r=.36,f0=None):
    b=ball(*on(P,f,r),r,'amber'); b.name='marble'; f0=f-.2 if f0 is None else f0
    ROLL.update(r=r,pts=[on(P,f0+(f-f0)*i/16,r) for i in range(17)])
def town(lit=0,roof='deep'):
    cyl(0,0,0,3.3,.34,'sea',bev=.14,v=160); cyl(.1,.1,.34,2.35,.3,'mint',bev=.12,v=160)
    ring(.1,.75,2.5,2.35,.36,mat('white',emit=.25) if lit else 'white'); keep_at(.1)
    house(.1,.05,.64,1.12,roof=roof,lit=lit)
    for a in((-1.55,-.35,.64,.72,'teal',0),(1.72,-.1,.64,.62,'sage',1),(-2.55,-1.0,.34,.8,'sage',1),(2.65,-.75,.34,.75,'teal',2),(2.85,.5,.34,1.0,'teal',0)): tree(*a)
OUT=(-.2,-1.35,1.05)
reset()
if name=='hero':
    day(); town()
    if D:
        P=track([OUT,(-.3,-2.2,1.05),(-1.6,-3.1,1.0),(-3.6,-2.6,.95),(-5.4,-3.0,.9),(-7.4,-4.4,.82),(-10.5,-4.9,.75),(-16,-4.6,.7)],step=1.6)
        marble(P,.42,f0=.02); tree(-3.9,-.7,0,.85,'sea',1); tree(-4.75,-.9,0,.6,'sea',2)
        cloud(-2.9,3,4.9,.62,'mint'); cloud(3.6,3,5.3,.5,'mint')
        shoot(-4.0,-19,6.6,-4.0,2.25,46)
    else:
        P=track([OUT,(-.2,-2.3,1.05),(-1.3,-3.3,1.0),(-2.5,-4.4,.95),(-1.6,-5.8,.9),(.6,-6.2,.85),(2.2,-7.2,.8),(2.0,-9,.75),(0,-10.5,.7)],step=1.6)
        marble(P,.47,.4,f0=.03); cloud(-2.3,3,5.4,.55,'mint')
        shoot(0,-24,10.5,0,1.25,80,w=1000,h=1150)
if name=='school':
    day(); cyl(1.2,.2,0,4.6,.3,'sea',bev=.13,v=180); cyl(1.2,.2,.3,3.7,.26,'mint',bev=.11,v=180); school(1.2,.7,.56,mir=AR)
    for a in((-2.2,.1,.3,1.0,'teal',0),(4.9,.3,.3,1.1,'teal',0),(-2.9,-.9,.3,.75,'sage',1),(4.6,-1.3,.3,.7,'sage',1)): tree(*a)
    pin(-1.3,-2.95,1.72,1.0,'teal')
    P=track([(-17,-3.4,1.5),(-11,-3.5,1.35),(-6,-3.1,1.2),(-2,-2.9,1.1),(1.2,-3.0,1.0),(5,-3.6,.95),(9,-3.3,.9),(16,-3.0,.85)],step=1.7)
    marble(P,.478,f0=.2)
    if D: shoot(-2.7,-19,6.4,-2.7,1.95,42)
    else: shoot(.9,-20,7.4,.9,1.75,62)
if name=='gate':
    day()
    P=track([(-17,-2.2,1.2),(-10,-2.3,1.2),(-6,-2.2,1.2),(-3.2,-1.9,1.2),(-.5,-3.0,1.15),(2.6,-3.7,1.1),(6,-3.4,1.05),(11,-3.3,1),(17,-3.2,1)],step=1.7)
    Q=track([(-4.2,-2.0,1.18),(-2.6,-1.4,1.2),(-.8,-.2,1.25),(1.2,.9,1.3),(3.2,1.5,1.35)],step=1.5,skip=(1,))
    marble(P,.6,f0=.3)
    # closed way: a dark mouth behind a barrier
    R=1.35; prism([(-1.9,0),(1.9,0),(1.9,1.6)]+[(1.9*math.cos(math.radians(a)),1.6+1.5*math.sin(math.radians(a))) for a in range(6,180,6)]+[(-1.9,1.6)],1.3,(4.2,2.2,0),'deep',.12,rz=-.35)
    prism([(-1.15,0),(1.15,0),(1.15,1.5)]+[(1.15*math.cos(math.radians(a)),1.5+1.0*math.sin(math.radians(a))) for a in range(6,180,6)]+[(-1.15,1.5)],.2,(3.97,1.55,.15),mat('#031614',rough=.9,coat=0),.04,rz=-.35)
    cyl(.35,1.55,0,.13,2.45,'white',bev=.03); cyl(1.75,-.75,0,.13,2.45,'white',bev=.03)
    n=7
    for i in range(n):
        t=(i+.5)/n; o=box(0,0,0,2.9/n,.2,.36,'red' if i%2==0 else 'white',.03); o.location=(.3+1.5*t,1.6-2.4*t,1.98); o.rotation_euler[2]=math.atan2(-2.4,1.5)
    tree(7.3,1.6,0,1.2,'teal',0); tree(-1.9,1.2,0,1.0,'teal',1); tree(-3.0,1.7,0,1.2,'sea',0); tree(8.4,.8,0,.9,'sea',1)
    if D: shoot(-1.5,-19,7.2,-1.5,1.55,44)
    else: shoot(1.6,-20,8.2,1.6,1.2,62)
if name=='chat':
    day()
    P=track([(-17,-2.6,1.0),(-10,-2.7,1.0),(-5,-2.5,1.0),(0,-2.7,1.0),(4,-3.0,1.0),(9,-2.7,1),(17,-2.6,1)],step=1.7)
    marble(P,.545)
    bubble(-.6,.6,2.5,3.0,1.15,'white',(2.2,1.5),'mint',-1,.05); bubble(3.9,1.0,3.9,2.7,1.1,'mint',(1.9,1.2),'sea',1,-.06); bubble(.6,1.4,4.75,2.4,.85,'sea',(1.6,),'mint',-1)
    bubble(3.7,-.3,2.15,3.3,1.3,'red',(2.5,1.9,),'#F3C3C0',-1,-.1)
    if not D: bubble(-3.2,1.6,4.2,1.9,.85,'white',(1.2,),'mint',1,.08)
    if D: shoot(-1.9,-19,5.0,-1.9,2.5,42)
    else: shoot(1.0,-20,5.4,1.0,2.45,62)
if name=='extra':
    day(2.8,.62,'#FFE3C0')
    A=track([(-17,-2.4,1.5),(-10,-2.5,1.4),(-5,-2.4,1.3),(-1.6,-2.4,1.2)],step=1.7); marble(A,.93,f0=.55)
    B=track([(1.5,-2.4,1.1),(5,-2.5,1.05),(10,-2.3,1),(17,-2.4,1)],step=1.7)
    o=path([(-1.25,-2.4,2.75),(-.4,-2.4,2.78),(.5,-2.4,2.74),(1.35,-2.4,2.7)],'amber',prof=gutter()); 
    for x in(-.9,1.0): cyl(x,-2.4,2.62,.02,3.2,'white',bev=0,v=16)
    cloud(.05,-2.4,5.7,1.0,'white'); cyl(4.6,.6,0,2.2,.3,'sea',bev=.12,v=140); house(4.3,.8,.3,1.25,wall='white',roof='deep'); tree(6.1,.3,.3,.9,'teal',0); tree(2.8,.1,.3,.7,'sage',1); tree(-2.6,1.6,0,1.1,'sea',0);
    if D: shoot(-1.5,-19,6.2,-1.5,2.5,42)
    else: shoot(.9,-20,7.0,.9,2.4,62)
if name=='night':
    world('#5C78B8',.28); sun((40,0,-30),.75,10,'#A9BEF0'); floor(); town(lit=2.2,roof='lav')
    l=area((.3,-2.2,2.3),(0,-3,0),1.0,60,'#FFB35C')
    if D:
        P=track([OUT,(-.3,-2.2,1.05),(-1.6,-3.1,1.0),(-3.6,-2.6,.95),(-5.4,-3.0,.9),(-7.4,-4.4,.82),(-10.5,-4.9,.75),(-16,-4.6,.7)],step=1.6); marble(P,.07,f0=.5)
        tree(-7.2,-1.6,0,1.0,'sea',1); tree(-8.2,-1.2,0,1.3,'sea',0)
        ball(-3.3,4,5.5,.55,mat('#F7EBC8',emit=.8))
        for x,z,r in((-9.5,6.9,.06),(-7.6,5.6,.045),(-5.2,6.1,.05),(-1.6,6.6,.06),(4.4,6.8,.06),(3.6,5.3,.04),(-11,5.2,.05)): ball(x,4,z,r,mat('#F7EBC8',emit=2.0))
        shoot(-4.0,-19,6.6,-4.0,2.45,46)
    else:
        P=track([OUT,(-.2,-2.3,1.05),(-1.3,-3.3,1.0),(-2.5,-4.4,.95),(-1.6,-5.8,.9),(.6,-6.2,.85),(2.2,-7.2,.8),(2.0,-9,.75),(0,-10.5,.7)],step=1.6); marble(P,.055,.4,f0=.5)
        ball(-2.6,4,6.3,.5,mat('#F7EBC8',emit=.8))
        for x,z,r in((-3.6,4.6,.05),(.5,7.2,.05),(3.4,6.2,.06),(-1,6.9,.04)): ball(x,4,z,r,mat('#F7EBC8',emit=2.0))
        shoot(0,-24,10.5,0,1.4,80,w=1000,h=1150)

if name=='sos':
    day()
    P=track([(-17,-2.9,1.2),(-10,-3.0,1.15),(-5,-2.8,1.1),(0,-3.0,1.05),(4,-3.3,1.0),(9,-3.0,1),(17,-3,1)],step=1.7); marble(P,.53,f0=.3)
    cyl(1.4,.3,0,2.9,.3,'sea',bev=.13,v=180); lifebuoy(1.4,.2,2.35,1.62,.48,rz=-.18); tree(4.9,.9,0,1.2,'teal',0); tree(-2.3,.9,0,.95,'sage',1); tree(5.9,.2,0,.8,'sea',1)
    if D: shoot(-2.6,-19,6.0,-2.6,2.0,46)
    else: shoot(1.2,-20,6.4,1.2,1.9,66)
T=HERE+'/tex/%s-'+lang+'.png'

def guide_child(x, y, size, facing):
    kid((x, y, .30), s=size, rz=facing, look=(facing, .45),
        head=(-.15, 0, facing/2), top='amber', legs='deep', hair='buns')

if name in ('duo', 'rules', 'pair'):
    day(2.6, .7)
    cyl(0, 0, 0, 3.5, .3, 'sea' if name == 'duo' else 'teal', bev=.13, v=180)
    # The gap is deliberate. Leave both screenshots, including the code,
    # visible all the way down to the bottom navigation bar.
    left, right = {
        'duo': ('parent-home', 'kids-home'),
        'rules': ('parent-rules', 'parent-web'),
        'pair': ('parent-code', 'kids-home'),
    }[name]
    phone(-1.79, .19, .3, T % left, 4.7, rz=.22,
          ratio=2.1667 if left == 'parent-code' else 2, mir=AR)
    child_screen = right == 'kids-home'
    phone(1.79, .19, .3, T % right, 4.7, rz=-.22, mir=AR,
          ratio=2.1667 if child_screen else 2, case='teal' if child_screen else 'ink')
    guide_child(0, -1.58, .59, -.34 if name == 'pair' else .37)
    shoot(0, -21, 5.2, 0, 2.5, 94, w=1200, h=1100)

if name in ('plan1', 'plan2'):
    day(2.8, .62)
    big = name == 'plan2'
    cyl(0, 0, 0, 3.62, .32, 'sea', bev=.13, v=180)
    house(0, 1.08, .32, 1.46, roof='deep')
    for side in (-1, 1):
        tree(2.31*side, 1.18, .32, 1.08, 'sage', int(side > 0))
    # Two staggered rows for ten. The back row stands on a raised step
    # so the front row cannot hide a child's face at card size.
    if big:
        box(0, -.39, .32, 5.9, .91, .53, 'mint', .14)
        rows = ((5, -.39, .85, .51, 1.16, -.25), (5, -1.75, .32, .46, 1.16, .25))
    else:
        rows = ((3, -1.25, .32, .68, 1.46, 0),)
    shirts = ('lav', 'red', 'sea', 'sand', 'teal', 'red', 'mint', 'amber', 'lav', 'sand')
    i = 0
    for count, y, base, size, spacing, offset in rows:
        for k in range(count):
            x = (k - (count-1)/2)*spacing + offset
            maya_here = k == count//2 and base == .32
            kid((x, y, base), s=size, rz=-.09*x,
                sk='a' if maya_here else 'bcda'[i % 4],
                hr='a' if maya_here else 'bcad'[i % 4],
                hair='buns' if maya_here else ('pony', 'short', 'short')[i % 3],
                top='amber' if maya_here else shirts[i], legs='deep')
            i += 1
    shoot(0, -21, 6.4, 0, 1.55, 84, w=1200, h=800)
if name=='day2':
    day(); town()
if name=='close':
    day(); town()
    if D:
        P=track([OUT,(-.3,-2.2,1.05),(-1.8,-3.0,1.0),(-4,-2.7,.95),(-6.5,-3.1,.9),(-9,-3.6,.85),(-16,-3.3,.8)],step=1.6); marble(P,.12,f0=.55)
        Q=track([(1.9,-2.75,1.05),(3.4,-3.0,1.0),(5.5,-2.7,.95),(8,-3.2,.9),(11,-3.4,.85),(18,-3.2,.8)],step=1.6)
        for f,c in((.03,'lav'),(.15,'sea')): ball(*on(Q,f,.36),.36,c)
        for a in((-6.2,-.8,0,1.1,'sea',0),(-7.3,-.4,0,.9,'sea',1),(6.0,-.6,0,1.2,'sea',0),(7.1,-.3,0,.8,'sea',2),(5.0,-.2,0,.7,'sea',1)): tree(*a)
        cloud(-4.3,3,5.6,.6,'mint'); cloud(4.8,3,5.3,.5,'mint'); shoot(0,-19,6.6,0,2.5,46)
    else:
        P=track([OUT,(-.2,-2.3,1.05),(-1.3,-3.3,1.0),(-3,-4.0,.95),(-5,-4.1,.9),(-9,-4,.85)],step=1.5); marble(P,.1,.4,f0=.5)
        cloud(-2.3,3,5.6,.55,'mint'); shoot(0,-24,9.5,0,1.9,84,w=1000,h=1050)
def toggle(x,y,z,w=1.9,h=.95,m='teal',knob='amber',rz=0,tilt=-.25,on_=1):
    E=bpy.data.objects.new('tg',None);bpy.context.collection.objects.link(E);before=set(bpy.data.objects)
    prism(rrect(w,h,h/2-.001,n=24),.34,(0,0,0),m,.07); ball((1 if on_ else -1)*(w/2-h/2),-.2,0,h*.37,knob,(1,.62,1))
    for o in set(bpy.data.objects)-before:o.parent=E
    E.location=(x,y,z);E.rotation_euler=(tilt,0,rz)
if name == 'switches':
    day(2.7, .66)
    cyl(0, 0, 0, 3.3, .3, 'sea', bev=.13, v=180)
    phone(-1.56, .3, .3, T % 'kids-home', 4.4, rz=.22, ratio=2.1667, case='teal', mir=AR)
    for i, shade in enumerate(('teal', 'deep', 'teal')):
        toggle(1.69, -.1, 1.0 + 1.25*i, m=shade)
    cyl(1.69, .35, .3, .12, 3.6, 'white', bev=.04)
    guide_child(.12, -1.53, .63, .42)
    shoot(0, -21, 5.2, 0, 2.3, 94, w=1200, h=1100)

if name == 'first':
    day(2.7, .66)
    cyl(0, 0, 0, 3.4, .3, 'sea', bev=.13, v=180)
    phone(-1.38, -.1, .3, T % 'parent-home', 4.7, rz=.26, mir=AR)
    house(1.48, .35, .3, 1.15, roof='deep', rz=-.12)
    tree(2.75, -.3, .3, .8, 'sage', 1)
    guide_child(.89, -1.54, .68, -.51)
    shoot(0, -21, 5.2, 0, 2.35, 94, w=1200, h=1100)
if name=='route':
    day()
    def stations(a,b,c_,s=1):
        cyl(a[0],a[1],0,1.55*s,.3,'sea',bev=.12,v=140); phone(a[0],a[1],.3,T%'parent-code',2.9*s,rz=.12,ratio=2.1667,mir=AR)
        cyl(b[0],b[1],0,1.55*s,.3,'mint',bev=.12,v=140)
        for i,m in enumerate(('teal','deep','teal')): toggle(b[0],b[1],.72*s+.86*s*i,w=1.35*s,h=.68*s,m=m)
        cyl(b[0],b[1]+.3,.3,.09,2.4*s,'white',bev=.03)
        cyl(c_[0],c_[1],0,1.9*s,.3,'sea',bev=.12,v=140); house(c_[0],c_[1],.3,1.15*s,roof='red'); tree(c_[0]+1.35*s,c_[1]-.2,.3,.7*s,'sage',1)
    if D:
        stations((-.9,.9),(2.3,.3),(5.6,.9)); tree(-3.1,.4,0,.9,'sea',1); tree(7.9,.2,0,1.1,'sea',0)
        P=track([(-18,-2.6,1.5),(-11,-2.7,1.35),(-6,-2.5,1.2),(-1,-2.0,1.05),(2.3,-2.3,.95),(5.6,-2.0,.9),(9,-2.4,.85),(18,-2.4,.8)],step=1.7); marble(P,.535,f0=.25)
        shoot(-.1,-19,6.8,-.1,2.35,44)
    else:
        stations((-2.2,2.2),(2.0,-.8),(-1.9,-4.6)); tree(3.2,3.2,0,1.0,'sea',0); tree(-4.0,-1.0,0,.9,'sea',1); tree(1.2,-5.0,0,.8,'sea',2)
        P=track([(7,1.3,1.9),(3,1.4,1.75),(-.6,.6,1.6),(-3.1,-.3,1.45),(-2.6,-1.9,1.3),(.4,-2.5,1.15),(3.4,-3.3,1.0),(3.2,-5.6,.85),(.6,-7.3,.75),(-3,-7.8,.7),(-8,-7.9,.65)],step=1.7); marble(P,.5,.4,f0=.3)
        shoot(0,-24,13,0,.4,74,w=1000,h=1150)


def opening(aim, lens):
    # The desktop copy occupies the first half of the frame. shoot()
    # reflects both the stage and the lens for right-to-left reading.
    if D:
        shoot(-4.47, -21, 6.6, -4.47, aim, 41)
    else:
        shoot(0, -22, 7.1, 0, aim, lens, w=1000, h=1000)


if name == 'setup':
    day(2.7, .66, '#FFE6C4')
    # A bound rug and a raised stand keep the pairing code in view
    # above the two heads, with no digits baked into the sculpture.
    cyl(0, 0, 0, 3.85, .27, 'sea', bev=.12, v=160)
    cyl(0, -.28, .27, 3.32, .11, 'sand', bev=.048, v=160)
    cyl(0, -.28, .38, 3.10, .055, 'mint', bev=.022, v=160)
    cyl(-.38, 1.31, .435, 1.40, .59, 'teal', bev=.09)
    phone(-.38, 1.31, 1.025, T % 'parent-code', 4.42, ratio=2.1667, mir=AR)
    cyl(1.84, 1.32, .435, .10, 3.62, 'white', bev=.03)
    for i, shade in enumerate(('deep', 'teal')):
        toggle(1.84, 1.01, 3.07 + 1.10*i, 1.69, .84, m=shade)
    for adult, x, size, height in ((0, -1.16, .97, .83), (1, 1.06, 1.07, 1.03)):
        side = -1 if adult else 1
        kid((x, -.97, .435), s=size, rz=side*.32, adult=adult,
            top='sea' if adult else 'amber', legs='ink' if adult else 'deep',
            hair='short' if adult else 'buns', hips=(0, 0, .40),
            head=(.15, 0, side*.14), look=(side*.46, -.69),
            feet=(((-.66, -.50, .51), (-.38, -1.09, .17)),
                  ((.66, -.50, .51), (.38, -1.09, .17))),
            arms=(((-.58, -.20, height), (-.24, -.69, height)),
                  ((.58, -.20, height), (.24, -.69, height))),
            phone=((0, -.83, height+.09), (-.33, 0, 0)))
    opening(2.35, 108)


if name == 'two':
    day(2.55, .59, '#FFE1B0', '#C6E8EC')
    for x, shade in ((-2.22, 'teal'), (2.22, 'sea')):
        cyl(x, 0, 0, 1.94, .33, shade, bev=.14, v=160)
        cyl(x, 0, .33, 1.70, .20, 'mint', bev=.085, v=160)
    tree(-3.14, .48, .53, 1.03, 'teal', 0)
    tree(-2.34, 1, .53, .79, 'sage', 1)
    house(2.68, .53, .53, 1.18, roof='deep', lit=.72)
    tree(3.43, -.38, .53, .71, 'sage', 1)
    # End the ribbon at the top of each handset, even when the body
    # turns. The two inside hands hold the screens clear of the faces.
    ends = []
    for adult, x, size, height in ((0, -2.13, 1.05, 1.35), (1, 1.88, .92, 2.22)):
        side = -1 if adult else 1
        yaw = side*.75
        grip = (.51*side, -.72, height)
        arms = (((-.57, .02, height-.21), (-.55, -.14, height-.56)),
                ((.64, -.24, height-.27), (.51, -.58, height-.14)))
        if adult:
            arms = tuple(tuple((-a, b, c) for a, b, c in arm) for arm in reversed(arms))
        kid((x, -.66, .53), s=size, rz=yaw, adult=adult, arms=arms,
            bag=None if adult else 'red', hair='short' if adult else 'buns',
            top='sea' if adult else 'amber', legs='ink' if adult else 'deep',
            head=(.08, 0, -side*.16), look=(side*.68, -.43),
            phone=(grip, (-.31, 0, 0)))
        a, b, c = grip
        b += .24*math.sin(.31)
        ends.append((x + size*(a*math.cos(yaw) - b*math.sin(yaw)),
                     -.66 + size*(a*math.sin(yaw) + b*math.cos(yaw)),
                     .53 + size*(c + .24*math.cos(.31))))
    path([ends[0], (-.97, -.72, 3.24), (-.68, -.55, 4.32),
          (0, -.45, 4.73), (.71, -.58, 4.32), ends[1]],
         mat('#FFB34C', emit=.91), r=.068)
    opening(2.3, 100)
