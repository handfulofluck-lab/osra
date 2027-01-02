# out/*.png -> site/art/run/<scene>-<d|m>-<en|ar>.webp. Scenes without a clock, a ring or a screen with words are mirrored for Arabic.
import os,sys,json,numpy as np
from PIL import Image,ImageOps
HERE=os.path.dirname(os.path.abspath(__file__)); O=sys.argv[1] if len(sys.argv)>1 else os.path.join(HERE,'../../../site/art/run')
def clear(im):
    '''the faint shade of the floor stops before the picture does, so no edge shows where it meets the page'''
    a=np.asarray(im.convert('RGBA')).astype(float); h,w=a.shape[:2]; f=np.clip(np.minimum(np.arange(w),np.arange(w)[::-1])/(w*.05),0,1); g=np.clip(np.arange(h)[::-1]/(h*.05),0,1)
    a[...,3]=np.clip((a[...,3]-8)*255/247,0,255)
    # only the shade fades at the rim, never an object
    shade=a[...,3]<200; a[...,3]=np.where(shade,a[...,3]*np.minimum(f[None,:],g[:,None]),a[...,3]); return Image.fromarray(a.astype('uint8'),'RGBA')
for s in 'wake school link chat ai sos ask sleep close setup two'.split():
    for k in 'dm':
        if not os.path.exists(f'{HERE}/out/{s}-{k}-en.png'): continue
        im=clear(Image.open(f'{HERE}/out/{s}-{k}-en.png')); im.save(f'{O}/{s}-{k}-en.webp',quality=84,method=6,alpha_quality=90)
        im=ImageOps.mirror(im) if s in('link','chat','sos') else clear(Image.open(f'{HERE}/out/{s}-{k}-ar.png')) if os.path.exists(f'{HERE}/out/{s}-{k}-ar.png') else im; im.save(f'{O}/{s}-{k}-ar.webp',quality=84,method=6,alpha_quality=90)
def soft(im):
    '''a plate stands free on any ground: the faint shade of its floor fades out before the picture ends'''
    a=np.asarray(im.convert('RGBA')).astype(float); h,w=a.shape[:2]; f=lambda n:np.clip(np.minimum(np.arange(n),np.arange(n)[::-1])/(n*.09),0,1)
    a[...,3]=np.clip((a[...,3]-10)*255/245,0,255)*(f(w)[None,:]*np.minimum(1,np.arange(h)[::-1]/(h*.09))[:,None]); return Image.fromarray(a.astype('uint8'),'RGBA')
for s in 'duo rules first switches pair plan1 plan2'.split():
    for l in ('en','ar'):
        if os.path.exists(f'{HERE}/out/{s}-m-{l}.png'): soft(Image.open(f'{HERE}/out/{s}-m-{l}.png')).save(f'{O}/{s}-m-{l}.webp',quality=86,method=6,alpha_quality=90)
