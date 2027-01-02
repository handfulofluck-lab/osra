# PNG layers -> webp for the site, Arabic mirror where no mark or clock is in the picture, one scenes.json
import json,glob,os,sys
import numpy as np
from PIL import Image,ImageOps
O='../../../site/art/run/'; os.makedirs(O,exist_ok=True); J={}
def put(im,n,q=82): im.save(O+n+'.webp',quality=q,method=6,alpha_quality=90)
def clear(im):
    '''the faint shade of the floor stops before the picture does, so no edge shows where it meets the page'''
    a=np.asarray(im.convert('RGBA')).astype(float); a[...,3]=np.clip((a[...,3]-8)*255/247,0,255); return Image.fromarray(a.astype('uint8'),'RGBA')
MIR={'gate','chat','sos','extra'}; PL=('duo','rules','switches','pair','first')
for f in sorted(glob.glob('out/*.json')):
    n=os.path.basename(f)[:-5]; a,s,l=n.split('-')
    if l!='en' and a in MIR: continue
    j=json.load(open(f)); r=lambda j:dict(w=j['w'],h=j['h'],box=[round(x,2) for x in j['box']],ball=[round(x,2) for x in j['ball']],path=j['path'])
    im,b=clear(Image.open(f'out/{n}.png')),Image.open(f'out/{n}-ball.png'); 
    if a=='night' and s=='d': # no star behind the words: they stand on the side the day starts from
        q=np.asarray(im).copy(); H,W=q.shape[:2]; k=int(W*.45); z=q[:int(H*.5),:k] if l=='en' else q[:int(H*.5),W-k:]; z[...,3]=0; im=Image.fromarray(q,'RGBA')
    put(im,n); put(b,n+'-ball'); J[n]=r(j)
    if a in MIR:
        k=f'{a}-{s}-ar'; put(ImageOps.mirror(im),k); put(ImageOps.mirror(b),k+'-ball'); x=j['box']
        j.update(box=[100-x[2],x[1],100-x[0],x[3]],ball=[100-j['ball'][0],j['ball'][1]],path=[[round(-p[0],2),p[1],p[2]] for p in j['path']]); J[k]=r(j)
import numpy as np
def soft(im):
    '''a plate stands free on any ground: the faint shade of its floor fades out before the picture ends'''
    a=np.asarray(im.convert('RGBA')).astype(float); h,w=a.shape[:2]; f=lambda n:np.clip(np.minimum(np.arange(n),np.arange(n)[::-1])/(n*.09),0,1)
    a[...,3]=np.clip((a[...,3]-10)*255/245,0,255)*(f(w)[None,:]*np.minimum(1,np.arange(h)[::-1]/(h*.09))[:,None])
    return Image.fromarray(a.astype('uint8'),'RGBA')
for n in [f'{a}-m-{l}' for a in PL for l in('en','ar') if os.path.exists(f'out/{a}-m-{l}.png')]+['plan1-m-en','plan2-m-en']: put(soft(Image.open(f'out/{n}.png')),n,86)
open('../../../scripts/site/marketing/scenes.json','w').write('{\n'+',\n'.join(f'{json.dumps(k)}: {json.dumps(v,separators=(",",":"))}' for k,v in J.items())+'\n}\n')
print(sum(os.path.getsize(f) for f in glob.glob(O+'*'))//1024,'KB',len(J))
