import os; ROOT=os.path.dirname(os.path.abspath(__file__)); os.chdir(ROOT); os.makedirs("out",exist_ok=True)
import sys
from playwright.sync_api import sync_playwright
from PIL import Image
import io,time
lang=sys.argv[1];out=sys.argv[2];ts=[float(x) for x in sys.argv[3:]]
with sync_playwright() as p:
    b=p.chromium.launch(args=['--allow-file-access-from-files']);pg=b.new_page(viewport={'width':1920,'height':1080})
    pg.on('console',lambda m:print('C',m.text));pg.on('pageerror',lambda e:print('ERR',e))
    pg.goto(f'file://{ROOT}/film.html?l={lang}');pg.evaluate('document.fonts.ready.then(()=>Promise.all([400,600,700].flatMap(w=>[document.fonts.load(w+" 20px P"),document.fonts.load(w+" 20px PA","أ")])))')
    ims=[];t0=time.time()
    for t in ts:
        pg.evaluate(f'seek({t})');ims.append(Image.open(io.BytesIO(pg.screenshot(type='jpeg',quality=92))).convert('RGB'))
    print('s/frame',(time.time()-t0)/len(ts))
    c=int(3);w=int(853);h=480;r=-(-len(ims)//c);S=Image.new('RGB',(c*w,r*h))
    for i,im in enumerate(ims):S.paste(im.resize((w-4,h-4),Image.LANCZOS),(i%c*w,i//c*h))
    S.save(out);b.close()
