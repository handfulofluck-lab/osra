import bpy, math, sys
from mathutils import Vector
def lin(h):
    h=h.lstrip('#');o=[]
    for i in (0,2,4):
        c=int(h[i:i+2],16)/255; o.append(c/12.92 if c<=.04045 else ((c+.055)/1.055)**2.4)
    return (*o,1)
C=dict(white='#F7FAF8',mint='#A9DAD1',sea='#3FA094',teal='#0F7D73',deep='#0A4B45',lav='#B9C5E0',sage='#CBD8B2',amber='#FFA62E',red='#C2414A',ink='#123A35',sand='#F6E3BF')
M={}
def reset():
    bpy.ops.wm.read_factory_settings(use_empty=True); M.clear()
def mat(n,rough=.42,emit=0,coat=.25):
    k=(n,emit)
    if k in M: return M[k]
    m=bpy.data.materials.new(str(k)); m.use_nodes=True; b=m.node_tree.nodes['Principled BSDF']
    b.inputs['Base Color'].default_value=lin(C.get(n,n)); b.inputs['Roughness'].default_value=rough
    b.inputs['Coat Weight'].default_value=coat; b.inputs['Coat Roughness'].default_value=.3
    if emit: b.inputs['Emission Color'].default_value=lin(C.get(n,n)); b.inputs['Emission Strength'].default_value=emit
    M[k]=m; return m
def fin(o,m,bev=0,seg=5,smooth=True):
    if m is not None: o.data.materials.append(m if not isinstance(m,str) else mat(m))
    if bev:
        d=o.modifiers.new('b','BEVEL'); d.width=bev; d.segments=seg; d.limit_method='ANGLE'; d.angle_limit=.6
    if smooth and o.type=='MESH':
        for p in o.data.polygons: p.use_smooth=True
        if bev or True:
            w=o.modifiers.new('w','WEIGHTED_NORMAL'); w.keep_sharp=False
    return o
def box(x,y,z,sx,sy,sz,m,bev=.06,rot=0):
    """z = bottom"""
    bpy.ops.mesh.primitive_cube_add(size=1,location=(x,y,z+sz/2)); o=bpy.context.object; o.scale=(sx,sy,sz); o.rotation_euler[2]=rot
    bpy.ops.object.transform_apply(location=False,rotation=False,scale=True); return fin(o,m,bev)
def cyl(x,y,z,r,h,m,bev=.05,v=96,r2=None,rx=0,ry=0,rz=0):
    if r2 is None: bpy.ops.mesh.primitive_cylinder_add(vertices=v,radius=r,depth=h,location=(x,y,z+h/2))
    else: bpy.ops.mesh.primitive_cone_add(vertices=v,radius1=r,radius2=r2,depth=h,location=(x,y,z+h/2))
    o=bpy.context.object;o.rotation_euler=(rx,ry,rz); return fin(o,m,bev)
def ball(x,y,z,r,m,scale=(1,1,1)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=96,ring_count=48,radius=r,location=(x,y,z)); o=bpy.context.object;o.scale=scale; return fin(o,m)
def prism(pts,depth,loc,m,bev=.05,rz=0,axis='Y'):
    """2D outline (x,z) pushed along y, centred"""
    me=bpy.data.meshes.new('p'); n=len(pts); v=[(a,-depth/2,b) for a,b in pts]+[(a,depth/2,b) for a,b in pts]
    f=[list(range(n)),list(range(2*n-1,n-1,-1))]+[[i,i+n,(i+1)%n+n,(i+1)%n] for i in range(n)]
    me.from_pydata(v,[],f); me.update(); o=bpy.data.objects.new('p',me); bpy.context.collection.objects.link(o)
    import bmesh; bm=bmesh.new();bm.from_mesh(me);bmesh.ops.recalc_face_normals(bm,faces=bm.faces);bm.to_mesh(me);bm.free()
    o.location=loc;o.rotation_euler[2]=rz; return fin(o,m,bev)
def rrect(w,h,r,n=12,x=0,z=0):
    P=[]
    for cx,cz,a in ((w/2-r,h/2-r,0),(-w/2+r,h/2-r,90),(-w/2+r,-h/2+r,180),(w/2-r,-h/2+r,270)):
        for i in range(n+1):
            t=math.radians(a+90*i/n); P.append((x+cx+r*math.cos(t),z+cz+r*math.sin(t)))
    return P
def path(pts,m,r=.1,cyclic=False,prof=None,poly=False):
    cu=bpy.data.curves.new('c','CURVE'); cu.dimensions='3D'; cu.resolution_u=32; cu.twist_mode='Z_UP'
    s=cu.splines.new('POLY' if poly else 'BEZIER')
    if poly:
        s.points.add(len(pts)-1)
        for p,q in zip(s.points,pts): p.co=(*q,1)
    else:
        s.bezier_points.add(len(pts)-1)
        for p,q in zip(s.bezier_points,pts): p.co=q; p.handle_left_type=p.handle_right_type='AUTO'
    s.use_cyclic_u=cyclic; cu.use_fill_caps=True
    if prof: cu.bevel_mode='OBJECT'; cu.bevel_object=prof
    else: cu.bevel_depth=r; cu.bevel_resolution=12
    o=bpy.data.objects.new('c',cu); bpy.context.collection.objects.link(o); cu.materials.append(mat(m) if isinstance(m,str) else m)
    for s in cu.splines: s.use_smooth=True
    return o
def gutter(w=.42,t=.085,n=20):
    """U profile of the marble track, as a curve object"""
    k=f'g{w}'
    if k in bpy.data.objects: return bpy.data.objects[k]
    P=[]; R=w; r=w-t
    a0,a1=math.radians(198),math.radians(342)
    for i in range(n+1): a=a0+(a1-a0)*i/n; P.append((R*math.cos(a),R*math.sin(a)))
    for i in range(1,6): # rounded lip
        a=a1+math.pi*i/6; cx,cy=(R-t/2)*math.cos(a1),(R-t/2)*math.sin(a1); P.append((cx+t/2*math.cos(a),cy+t/2*math.sin(a)))
    for i in range(n+1): a=a1+(a0-a1)*i/n; P.append((r*math.cos(a),r*math.sin(a)))
    for i in range(1,6):
        a=a0+math.pi+math.pi*i/6; cx,cy=(R-t/2)*math.cos(a0),(R-t/2)*math.sin(a0); P.append((cx+t/2*math.cos(a),cy+t/2*math.sin(a)))
    cu=bpy.data.curves.new(k,'CURVE'); cu.dimensions='2D'; s=cu.splines.new('POLY'); s.points.add(len(P)-1)
    for p,q in zip(s.points,P): p.co=(q[0],q[1],0,1)
    s.use_cyclic_u=True; o=bpy.data.objects.new(k,cu); bpy.context.collection.objects.link(o); o.hide_render=True; return o
def sample(o,n=400):
    dg=bpy.context.evaluated_depsgraph_get()
    cu=o.data; s=cu.splines[0]; from mathutils.geometry import interpolate_bezier
    bpy.context.view_layer.update(); P=[]; b=s.bezier_points
    for i in range(len(b)-1): P+=interpolate_bezier(b[i].co,b[i].handle_right,b[i+1].handle_left,b[i+1].co,40)[:-1]
    P.append(b[-1].co.copy()); return P
def track(pts,m='white',w=.42,posts=True,step=1.5,post='mint',floor=0,skip=()):
    o=path(pts,m,prof=gutter(w)); P=sample(o)
    if posts:
        d=step*.5; k=0
        for a,b in zip(P,P[1:]):
            d+=(b-a).length
            if d>=step:
                d=0;k+=1
                if k in skip or b.z-w-floor<.12: continue
                cyl(b.x,b.y,floor,.075,b.z-w-floor+.03,post,bev=0,v=32); cyl(b.x,b.y,floor,.2,.07,post,bev=.03,v=48)
    return P
def on(P,f,r,w=.42,t=.085):
    """centre of a marble of radius r lying in the track at part f of its length"""
    L=[0]
    for a,b in zip(P,P[1:]): L.append(L[-1]+(b-a).length)
    T=f*L[-1]
    for i,l in enumerate(L):
        if l>=T: q=P[i]; break
    ri=w-t
    z=-ri+r if r<=ri else math.sqrt(max(r*r-(ri*math.cos(math.radians(18)))**2,0))-ri*math.sin(math.radians(18))
    return (q.x,q.y,q.z+z)
def ring(x,y,z,R,t,m='white',rz=0,ry=0):
    """the Embrace mark standing up: open at the upper right (never mirrored)"""
    pts=[(R*math.cos(math.radians(-a)),0,R*math.sin(math.radians(-a))) for a in range(0,271,5)]
    o=path(pts,m,r=t,poly=True); o.data.twist_mode='MINIMUM'; o.location=(x,y,z);o.rotation_euler=(0,0,rz); o['keep']=1
    for a in (0,-270):
        q=Vector((R*math.cos(math.radians(a)),0,R*math.sin(math.radians(a))));
        from mathutils import Matrix
        q=Matrix.Rotation(rz,3,'Z')@q; b=ball(x+q.x,y+q.y,z+q.z,t,m); b['keep']=1
    return o
def house(x,y,z=0,s=1,wall='white',roof='sea',rz=0,lit=0,door='teal'):
    E=bpy.data.objects.new('h',None); bpy.context.collection.objects.link(E); before=set(bpy.data.objects)
    w,d,h=1.7,1.35,1.15
    prism([(-w/2,0),(w/2,0),(w/2,h),(0,h+.8),(-w/2,h)],d,(0,0,0),wall,.04)
    a=math.atan2(.8,w/2); L=math.hypot(.8,w/2)+.22
    for sg in (-1,1):
        o=box(0,0,0,L,d+.34,.13,roof,.05); o.rotation_euler=(0,sg*a,0); cx=sg*(w/4+.07); o.location=(cx,0,h+.8-abs(cx)*math.tan(a)+.07)
    box(.48,.2,h+.35,.24,.24,.62,wall,.03)
    prism(rrect(.42,.72,.2)[:],.08,(-.3,-d/2,.36),door,.02)
    ball(-.17,-d/2-.06,.36,.03,'amber')
    win=mat('amber',emit=lit) if lit else mat('mint')
    prism(rrect(.4,.4,.06),.06,(.38,-d/2,.62),win,.015); box(.38,-d/2-.04,.38,.5,.1,.05,wall,.02)
    cyl(0,-d/2-.02,h+.08,.17,.06,win,bev=.01,rx=math.pi/2)
    for k in (-.3,.3): box(w/2+.01,k,.45,.05,.32,.36,win,.015)
    for o in set(bpy.data.objects)-before: o.parent=E
    E.location=(x,y,z);E.rotation_euler[2]=rz;E.scale=(s,)*3; return E
def tree(x,y,z=0,s=1,m='sea',kind=0):
    cyl(x,y,z,.07*s,.6*s,'sand',bev=0,v=32)
    if kind==0: ball(x,y,z+1.05*s,.52*s,m,(1,1,1.12))
    elif kind==1: cyl(x,y,z+.35*s,.5*s,1.45*s,m,bev=.06*s,r2=.03)
    else:
        for i,(r,h) in enumerate(((.55,.0),(.42,.38),(.27,.72))): cyl(x,y,z+(.4+h)*s,r*s,.3*s,m,bev=.12*s)
def cloud(x,y,z,s=1,m='white'):
    before=set(bpy.data.objects)
    for a,b,r in ((-.75,0,.38),(-.25,.16,.56),(.38,.08,.48),(.85,-.04,.32)): ball(x+a*s,y,z+b*s,r*s,m,(1,.62,1))
    for o in set(bpy.data.objects)-before: o.visible_shadow=False # its shadow would fall far off, without anything to belong to
def area(loc,at,size,power,col='#FFFFFF'):
    l=bpy.data.lights.new('a','AREA'); l.energy=power; l.size=size; l.color=lin(col)[:3]; o=bpy.data.objects.new('a',l); bpy.context.collection.objects.link(o)
    o.location=loc;o.rotation_euler=(Vector(at)-Vector(loc)).to_track_quat('-Z','Y').to_euler(); return o
def sun(rot,power,angle=6,col='#FFF1DC'):
    l=bpy.data.lights.new('s','SUN'); l.energy=power; l.angle=math.radians(angle); l.color=lin(col)[:3]; o=bpy.data.objects.new('s',l); bpy.context.collection.objects.link(o); o.rotation_euler=[math.radians(a) for a in rot]
def floor(col='teal',size=200):
    bpy.ops.mesh.primitive_plane_add(size=size); o=bpy.context.object; o.is_shadow_catcher=True; return o
def world(col,strength):
    w=bpy.data.worlds.new('w'); bpy.context.scene.world=w; w.use_nodes=True; b=w.node_tree.nodes['Background']; b.inputs[0].default_value=lin(col); b.inputs[1].default_value=strength
def cam(loc,at,lens,sx=0,sy=0):
    c=bpy.data.cameras.new('c'); c.lens=lens; c.sensor_width=36; c.sensor_fit='HORIZONTAL'; c.shift_x=sx; c.shift_y=sy; o=bpy.data.objects.new('c',c); bpy.context.collection.objects.link(o)
    o.location=loc;o.rotation_euler=(Vector(at)-Vector(loc)).to_track_quat('-Z','Y').to_euler(); bpy.context.scene.camera=o
def mirror():
    '''Arabic: the same place seen from the other side. The mark itself is never mirrored.'''
    E=bpy.data.objects.new('mir',None); bpy.context.collection.objects.link(E)
    for o in list(bpy.data.objects):
        if o is E or o.type in('LIGHT','CAMERA') or o.parent or o.is_shadow_catcher or o.hide_render: continue
        if o.get('keep'): o.location.x-=2*o.get('cx',0); continue
        o.parent=E
    E.scale=(-1,1,1)
def render(out,w,h,scale=1,samples=64):
    s=bpy.context.scene; s.render.engine='CYCLES'; s.cycles.device='CPU'; s.cycles.samples=samples; s.cycles.use_denoising=True; s.cycles.max_bounces=4; s.cycles.use_adaptive_sampling=True; s.cycles.adaptive_threshold=.03; s.render.use_persistent_data=True
    s.render.film_transparent=True; s.view_settings.view_transform='Standard'; s.view_settings.look='None'
    s.render.resolution_x=int(w*scale); s.render.resolution_y=int(h*scale); s.render.image_settings.file_format='PNG'; s.render.image_settings.color_mode='RGBA'
    s.render.filepath=out; bpy.ops.render.render(write_still=True)

def keep_at(x):
    for o in bpy.data.objects:
        if o.get('keep') and 'cx' not in o: o['cx']=x
def pin(x,y,z,s=1,m='teal',c='white'):
    """a place marker"""
    pts=[]; R=.62
    for i in range(41):
        a=math.radians(-38+256*i/40); pts.append((R*math.cos(a)*s,(1.45+R*math.sin(a))*s))
    pts.append((0,0)); prism(pts,.36*s,(x,y,z),m,.09*s); cyl(x,y-.2*s,z+1.33*s,.27*s,.24*s,c,bev=.05*s,rx=math.pi/2)
def school(x,y,z=0,lit=0,mir=False):
    box(x,y,z,5.0,1.5,1.35,'white',.05); box(x,y,z+1.35,5.25,1.75,.16,'sea',.05)
    prism([(-.85,0),(.85,0),(.85,1.75),(0,2.45),(-.85,1.75)],1.8,(x,y-.05,z),'white',.05)
    a=math.atan2(.7,.85);L=math.hypot(.7,.85)+.2
    for sg in(-1,1):
        o=box(0,0,0,L,2.05,.13,'deep',.05);o.rotation_euler=(0,sg*a,0);cx=sg*.5;o.location=(x+cx,y-.05,z+2.45-.5*.7/.85+.07)
    prism(rrect(.7,1.0,.3),.1,(x,y-.98,z+.5),'teal',.02); cyl(x,y-.98,z+1.62,.3,.1,'mint',bev=.02,rx=math.pi/2)
    for w,h,r in((.035,.2,-1.047),(.035,.14,-2.18)):
        r=-r if mir else r
        o=box(0,0,0,w,.05,h,'ink',.01);o.location=(x+math.sin(r)*h/2,y-1.05,z+1.67+math.cos(r)*h/2);o.rotation_euler=(0,r,0)
    for k in(-2.05,-1.35,1.35,2.05): prism(rrect(.42,.7,.08),.06,(x+k,y-.76,z+.72),mat('amber',emit=lit) if lit else 'mint',.015)
    cyl(x+2.9,y-.4,z,.045,2.7,'sand',bev=0,v=24); prism([(0,0),(.95,.28),(0,.56)],.05,(x+2.93,y-.4,z+2.05),'amber',.01)
def bubble(x,y,z,w,h,m,lines,lm,tail=-1,rz=0,d=.34):
    P=rrect(w,h,min(.34,h/2-.01)); E=bpy.data.objects.new('b',None);bpy.context.collection.objects.link(E);before=set(bpy.data.objects)
    prism(P,d,(0,0,0),m,.09); t=tail*(w/2-.55); prism([(t-.22,-h/2+.1),(t+.22,-h/2+.1),(t+tail*.3,-h/2-.34)],d*.8,(0,0,0),m,.05)
    for i,l in enumerate(lines): prism(rrect(l,.13,.06,x=-w/2+.34+l/2,z=h/2-.34-i*.3),.05,(0,-d/2-.01,0),lm,.02)
    for o in set(bpy.data.objects)-before:o.parent=E
    E.location=(x,y,z);E.rotation_euler[2]=rz;return E
def phone(x,y,z,img,h=4.2,rz=0,rx=0,case='ink',ratio=2.0,mir=False):
    w=h/ratio; E=bpy.data.objects.new('ph',None);bpy.context.collection.objects.link(E);before=set(bpy.data.objects); b=.09
    prism(rrect(w+2*b,h+2*b,.34),.26,(0,0,h/2+b),case,.07)
    P=rrect(w,h,.26); me=bpy.data.meshes.new('s'); me.from_pydata([(a,-.14,c+h/2+b) for a,c in P],[],[list(range(len(P)))]); uv=me.uv_layers.new()
    for l in me.loops:
        v=me.vertices[l.vertex_index].co; u=v.x/w+.5; uv.data[l.index].uv=(1-u if mir else u,(v.z-b)/h)
    o=bpy.data.objects.new('s',me);bpy.context.collection.objects.link(o)
    m=bpy.data.materials.new('scr');m.use_nodes=True;n=m.node_tree.nodes;t=n.new('ShaderNodeTexImage');t.image=bpy.data.images.load(img);p=n['Principled BSDF'];p.inputs['Roughness'].default_value=.35
    p.inputs['Base Color'].default_value=(0,0,0,1);p.inputs['Specular IOR Level'].default_value=.15;m.node_tree.links.new(t.outputs[0],p.inputs['Emission Color']);p.inputs['Emission Strength'].default_value=.97;me.materials.append(m)
    for o in set(bpy.data.objects)-before:o.parent=E
    E.location=(x,y,z);E.rotation_euler=(rx,0,rz);return E

def lifebuoy(x,y,z,R,t,rz=0,rx=0):
    E=bpy.data.objects.new('lb',None);bpy.context.collection.objects.link(E);before=set(bpy.data.objects)
    for i in range(8):
        a0=i*45-22.5; n=14; pts=[(R*math.cos(math.radians(a0+45*k/n)),0,R*math.sin(math.radians(a0+45*k/n))) for k in range(n+1)]
        o=path(pts,'white' if i%2 else 'red',r=t,poly=True); o.data.twist_mode='MINIMUM'
    for o in set(bpy.data.objects)-before:o.parent=E
    E.location=(x,y,z);E.rotation_euler=(rx,0,rz);return E
