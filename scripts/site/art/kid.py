from kit import *
from mathutils import Vector, Matrix, Euler
SK=dict(a='#D9A07A',b='#8A5A3C',c='#F0C3A0',d='#B87B55'); HR=dict(a='#3A2A24',b='#1F1815',c='#8A5A34',d='#2B2322')
def skin(k): return mat(SK[k],rough=.55,coat=.08)
def hairm(k): return mat(HR[k],rough=.6,coat=.12)
def cloth(c): return mat(c,rough=.72,coat=.0) if c.startswith('#') else mat(c,rough=.7,coat=.02)
def limb(P,r0,r1,m,n=28):
    """a soft tube through the points, thinner towards the end, closed round"""
    P=[Vector(p) for p in P]; from mathutils.geometry import interpolate_bezier
    if len(P)==3: a=(P[1]-P[0])*.72;b=(P[1]-P[2])*.72;Q=interpolate_bezier(P[0],P[0]+a,P[2]+b,P[2],n)
    else: Q=[P[0].lerp(P[1],i/(n-1)) for i in range(n)]
    cu=bpy.data.curves.new('l','CURVE'); cu.dimensions='3D'; cu.bevel_depth=1; cu.bevel_resolution=10; cu.use_fill_caps=False
    s=cu.splines.new('POLY'); s.points.add(n-1)
    for i,(p,q) in enumerate(zip(s.points,Q)): p.co=(*q,1); p.radius=r0+(r1-r0)*i/(n-1)
    s.use_smooth=True; o=bpy.data.objects.new('l',cu); bpy.context.collection.objects.link(o); cu.materials.append(m)
    for q,r in((Q[0],r0),(Q[-1],r1)):
        b=ball(q.x,q.y,q.z,r,None); b.data.materials.append(m)
    return o
def surf(x,z,r=(1,1,1),c=(0,0,0),out=0):
    """point of the front of the head at x,z (share of the radius)"""
    y=-math.sqrt(max(0,1-x*x-z*z)); return Vector((c[0]+x*r[0]*(1+out),c[1]+y*r[1]*(1+out),c[2]+z*r[2]*(1+out)))
def kid(loc=(0,0,0),rz=0,s=1,pose='stand',sk='a',hr='a',hair='buns',top='amber',legs='deep',shoes='white',face='happy',head=(0,0,0),arms=None,feet=None,bag=None,adult=0,phone=None,hips=None,lean=(0,0),look=(0,0),tie='mint'):
    """a toy figure, facing the camera (-y); arms=((elbow,hand),(elbow,hand)) left and right as seen"""
    E=bpy.data.objects.new('kid',None); bpy.context.collection.objects.link(E); before=set(bpy.data.objects)
    S,H,T,L,Z=skin(sk),hairm(hr),cloth(top),cloth(legs),cloth(shoes)
    k=1.0; hz=.86; R=.66; tz=.78
    if adult: hz=1.55; tz=1.15; R=.62
    hip=Vector(hips or (0,0,hz)); neck=hip+Vector((lean[0],lean[1],tz)); w=.27 if not adult else .33
    # body: a jumper with a straight hem over the trousers
    ax=(neck-hip); q=ax.to_track_quat('Z','Y'); rb,rt=(.45,.31) if not adult else (.47,.37)
    o=ball(*hip,.37 if not adult else .4,None); o.data.materials.append(L)
    prof=[(rb-.1,-.04),(rb-.02,-.03),(rb,.03),(rb,.12),(rb*.98,.3*ax.length),(rb*.9,.55*ax.length),(rt*1.05,.8*ax.length),(rt*.75,.95*ax.length),(.12,1.02*ax.length)]
    nn=72; me=bpy.data.meshes.new('t'); V=[(r*math.cos(2*math.pi*i/nn),r*.86*math.sin(2*math.pi*i/nn),z) for r,z in prof for i in range(nn)]
    me.from_pydata(V,[],[(j*nn+i,j*nn+(i+1)%nn,(j+1)*nn+(i+1)%nn,(j+1)*nn+i) for j in range(len(prof)-1) for i in range(nn)]+[list(range(nn))[::-1],[(len(prof)-1)*nn+i for i in range(nn)]])
    o=bpy.data.objects.new('t',me); bpy.context.collection.objects.link(o); o.location=hip; o.rotation_mode='QUATERNION'; o.rotation_quaternion=q; fin(o,T); o.modifiers.clear(); d=o.modifiers.new('s','SUBSURF'); d.levels=d.render_levels=2
    limb([neck-Vector((0,0,.12)),neck+Vector((0,0,.16))],.17,.16,S)
    # collar
    bpy.ops.mesh.primitive_torus_add(location=neck+Vector((0,0,.0)),major_radius=.24,minor_radius=.085,major_segments=64,minor_segments=20); fin(bpy.context.object,T)
    F=feet or (((-w,0,hz*.5),(-w,0,.16)),((w,0,hz*.5),(w,0,.16)))
    for sg,(kn,ft) in zip((-1,1),F):
        limb([hip+Vector((sg*.2,0,-.05)),kn,ft],.23 if not adult else .25,.165,L)
        ft=Vector(ft); d=(ft-Vector(kn)); fw=Vector((0,-1,0))
        b=ball(ft.x,ft.y-.1,ft.z-.02,.2,None,(1,1.55,.78)); b.data.materials.append(Z)
    A=arms or (((-.62,0,neck.z-.5),(-.6,-.12,neck.z-.92)),((.62,0,neck.z-.5),(.6,-.12,neck.z-.92)))
    for sg,(el,ha) in zip((-1,1),A):
        sh=neck+Vector((sg*.3,0,-.14)); el,ha=Vector(el),Vector(ha); limb([sh,el,ha],.165,.14,T)
        d=(ha-el).normalized(); q=ha+d*.1; b=ball(q.x,q.y,q.z,.155,None); b.data.materials.append(S)
    for o in set(bpy.data.objects)-before: o.parent=E
    # head, built at the origin, then turned
    G=bpy.data.objects.new('head',None); bpy.context.collection.objects.link(G); b2=set(bpy.data.objects); r=(R,R*.95,R*.98)
    o=ball(0,0,0,1,None,r); o.data.materials.append(S)
    for sg in(-1,1): o=ball(sg*R*.98,.03,-.06,.13,None,(.6,1,1.15)); o.data.materials.append(S)
    ink=mat('#1C2A28',rough=.3,coat=.6)
    for sg in(-1,1):
        ex,ez=sg*.36+look[0]*.08,-.06+look[1]*.07
        if face=='sleep' :
            pts=[surf(ex+.13*math.cos(a),ez-.07*math.sin(a),r,out=.012) for a in [math.pi*i/10 for i in range(11)]]; path(pts,ink,r=.018,poly=True)
        else:
            p=surf(ex,ez,r,out=-.005); o=ball(*p,.082,None,(.82,.45,1.1)); o.data.materials.append(ink)
            p2=surf(ex+.035,ez+.05,r,out=.055); o=ball(*p2,.021,None); o.data.materials.append(mat('#FFFFFF',emit=.6))
        up={'happy':.0,'worried':.07,'sleep':-.02,'calm':0}.get(face,0)
        pts=[surf(sg*(.24+.05*i)+look[0]*.05,.2+(-up*(i-2)*.5)+.02*math.sin(math.pi*i/4),r,out=.012) for i in range(5)]; path(pts,H,r=.024,poly=True)
        p=surf(sg*.55,-.3,r,out=-.03); o=ball(*p,.12,None,(1,.35,.75)); o.data.materials.append(mat('#E58E73',rough=.7,coat=0)); o.rotation_euler[2]=sg*.6
    o=ball(*surf(look[0]*.06,-.2,r,out=.01),.055,None,(1,.8,.85)); o.data.materials.append(S)
    lip=mat('#8E3B34',rough=.5)
    if face in('happy','calm'): pts=[surf(.2*math.cos(a)*(1 if face=='happy' else .7)+look[0]*.05,-.36-.1*math.sin(a),r,out=.01) for a in [math.pi*i/12 for i in range(13)]]
    elif face=='worried': pts=[surf(.13*math.cos(a),-.5+.07*math.sin(a),r,out=.01) for a in [math.pi*i/12 for i in range(13)]]
    else: pts=[surf(.09*math.cos(a),-.42-.045*math.sin(a),r,out=.01) for a in [math.pi*i/12 for i in range(13)]]
    path(pts,lip,r=.022,poly=True)
    # hair: a cap that leaves the face free
    bpy.ops.mesh.primitive_uv_sphere_add(segments=128,ring_count=64,radius=1); cap=bpy.context.object; cap.scale=(R*1.09,R*1.08,R*1.07); cap.location=(0,.035,.03); bpy.ops.object.transform_apply(location=True)
    bpy.ops.mesh.primitive_uv_sphere_add(segments=128,ring_count=64,radius=1); cut=bpy.context.object; cut.scale=(R*.93,R*1.0,R*.98); cut.location=(0,-R*.72,-R*.33); bpy.ops.object.transform_apply(location=True)
    m=cap.modifiers.new('c','BOOLEAN'); m.object=cut; m.operation='DIFFERENCE'; m.solver='EXACT'; cut.hide_render=True; cut.hide_set(True)
    if hair!='long':
        bb=box(0,-.1,-2-R*.42,3,3,2,None,0); m=cap.modifiers.new('d','BOOLEAN'); m.object=bb; m.operation='DIFFERENCE'; m.solver='EXACT'; bb.hide_render=True; bb.hide_set(True)
    d=cap.modifiers.new('b','BEVEL'); d.width=.03; d.segments=4; d.limit_method='ANGLE'; d.angle_limit=.7
    cap.data.materials.append(H)
    for p in cap.data.polygons: p.use_smooth=True
    cap.modifiers.new('w','WEIGHTED_NORMAL')
    if hair=='buns':
        for sg in(-1,1):
            o=ball(sg*R*.74,.1,R*.86,.27,None); o.data.materials.append(H)
            bpy.ops.mesh.primitive_torus_add(location=(sg*R*.64,.08,R*.74),major_radius=.15,minor_radius=.05,major_segments=48,minor_segments=16,rotation=(0,sg*.72,0)); fin(bpy.context.object,mat(tie))
    if hair=='pony':
        limb([(0,R*.95,R*.35),(0,R*1.55,R*.3),(.05,R*1.5,-R*.7)],.2,.09,H)
    if hair=='curly':
        import random; rn=random.Random(3)
        for i in range(70):
            a,b=rn.uniform(0,2*math.pi),rn.uniform(.05,1.25); v=Vector((math.sin(b)*math.cos(a),math.sin(b)*math.sin(a),math.cos(b)))
            if v.y<-.55 and v.z<.62: continue
            o=ball(v.x*R*1.03,v.y*R*1.02+.04,v.z*R*1.02,rn.uniform(.13,.19),None); o.data.materials.append(H)
    if hair=='scarf': pass
    for o in set(bpy.data.objects)-b2:
        if o.parent is None: o.parent=G
    G.rotation_euler=Euler(head); G.location=neck+Vector((0,-.02,.1+R*.86)); G.parent=E
    b3=set(bpy.data.objects)
    if bag:
        b=box(neck.x,neck.y+.42,hip.z-.1,.72,.36,.95,bag,.15); b.data.materials[0]=cloth(bag)
        b=box(neck.x,neck.y+.62,hip.z-.05,.5,.14,.42,'mint',.06)
        for sg in(-1,1): path([(neck.x+sg*.24,neck.y+.3,neck.z-.02),(neck.x+sg*.27,neck.y-.06,neck.z+.0),(neck.x+sg*.27,neck.y-.36,neck.z-.3),(neck.x+sg*.34,neck.y-.3,hip.z+.15),(neck.x+sg*.38,neck.y+.25,hip.z+.05)],cloth(bag),r=.055)
    if phone:
        (x,y,z),rot=phone; o=prism(rrect(.34,.62,.06),.06,(0,0,0),'ink',.015); o.location=(x,y,z); o.rotation_euler=rot
        o2=prism(rrect(.29,.56,.045),.012,(0,0,0),mat('#DDF4EF',emit=1.3),0); o2.parent=o; o2.location=(0,-.032,0)
    for o in set(bpy.data.objects)-b3:
        if o.parent is None: o.parent=E
    E.location=loc; E.rotation_euler[2]=rz; E.scale=(s,)*3; return E

def bed(x,y,z,s=1,rz=0,cover='lav',L=3.3,W=1.9):
    """head end to the left, seen from the long side; top of the mattress at .78"""
    E=bpy.data.objects.new('bed',None); bpy.context.collection.objects.link(E); before=set(bpy.data.objects)
    box(0,0,.2,L,W,.34,'white',.1); box(0,0,.5,L-.1,W-.1,.3,'sand',.12)
    o=prism(rrect(W+.16,1.75,.5),.2,(-L/2-.02,0,.98),'teal',.07); o.rotation_euler[2]=math.pi/2
    o=prism(rrect(W+.16,.95,.35),.18,(L/2+.02,0,.6),'teal',.07); o.rotation_euler[2]=math.pi/2
    for a in(-1,1):
        for b in(-1,1): cyl(a*(L/2-.15),b*(W/2-.15),0,.09,.25,'deep',bev=.02,v=32)
    o=ball(-L/2+.5,0,.98,.5,None,(.62,1.35,.5)); o.data.materials.append(cloth('white'))
    for o in set(bpy.data.objects)-before:o.parent=E
    E.location=(x,y,z);E.rotation_euler[2]=rz;E.scale=(s,)*3;return E
def quilt(x0,x1,W,z,m='lav',bump=()):
    """a soft cover from x0 to x1; bump=((x,y,height,width),…) where somebody lies under it"""
    n=70; k=50; V=[]
    for i in range(n+1):
        for j in range(k+1):
            x=x0+(x1-x0)*i/n; y=(j/k-.5)*(W+.24); h=z
            for bx,by,bh,bw in bump: h+=bh*math.exp(-((x-bx)**2+((y-by)*1.1)**2)/bw**2)
            e=min(1,(W/2+.12-abs(y))/.16); h-=.42*(1-math.sqrt(max(0,1-(1-e)**2))); h+=.012*math.sin(x*7)*math.cos(y*5); V.append((x,y,h))
    F=[(i*(k+1)+j,(i+1)*(k+1)+j,(i+1)*(k+1)+j+1,i*(k+1)+j+1) for i in range(n) for j in range(k)]
    me=bpy.data.meshes.new('q'); me.from_pydata(V,[],F); o=bpy.data.objects.new('q',me); bpy.context.collection.objects.link(o); d=o.modifiers.new('s','SOLIDIFY'); d.thickness=.12; d.offset=1
    b=o.modifiers.new('b','BEVEL'); b.width=.05; b.segments=4; b.limit_method='ANGLE'; fin(o,cloth(m)); return o
def lamp(x,y,z,lit=0,s=1):
    cyl(x,y,z,.2*s,.07*s,'deep',bev=.02); cyl(x,y,z+.05*s,.035*s,.5*s,'sand',bev=0,v=24); cyl(x,y,z+.45*s,.32*s,.36*s,mat('#FFD08A',emit=lit) if lit else 'sand',bev=.02,r2=.2*s)
