import os; ROOT=os.path.dirname(os.path.abspath(__file__)); os.chdir(ROOT); os.makedirs("out",exist_ok=True)
import sys,subprocess,base64,os,time
from playwright.sync_api import sync_playwright
l,a,b,out=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]),sys.argv[4]
with sync_playwright() as p:
    br=p.chromium.launch(args=['--allow-file-access-from-files']);pg=br.new_page(viewport={'width':1920,'height':1080})
    pg.goto(f'file://{ROOT}/film.html?l={l}')
    pg.evaluate('Promise.all([400,600,700].flatMap(w=>[document.fonts.load(w+" 20px P"),document.fonts.load(w+" 20px PA","أ")])).then(()=>document.fonts.ready).then(()=>1)')
    pg.evaluate('seek(6)');pg.screenshot()
    c=pg.context.new_cdp_session(pg);tmp=out+'.tmp.mp4'
    f=subprocess.Popen(['ffmpeg','-v','error','-y','-f','image2pipe','-framerate','30','-c:v','mjpeg','-i','-','-vf','scale=in_range=full:out_range=tv,format=yuv420p','-c:v','libx264','-preset','medium','-crf','18','-x264-params','aq-mode=3:keyint=60','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709',tmp],stdin=subprocess.PIPE)
    t0=time.time()
    for i in range(a,b):
        pg.evaluate(f'seek({i/30})')
        f.stdin.write(base64.b64decode(c.send('Page.captureScreenshot',{'format':'jpeg','quality':93})['data']))
        if i%150==0:print(i,round(time.time()-t0),flush=True)
    f.stdin.close();assert f.wait()==0;os.rename(tmp,out);br.close()
