import os; ROOT=os.path.dirname(os.path.abspath(__file__)); os.chdir(ROOT); os.makedirs("out",exist_ok=True)
import json
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b=p.chromium.launch()
    for l in('en','ar'):
        pg=b.new_page();pg.goto(f'file://{ROOT}/film.html?l={l}');json.dump({'c':pg.evaluate('CUES'),'end':pg.evaluate('END')},open(f'out/cues_{l}.json','w'))
