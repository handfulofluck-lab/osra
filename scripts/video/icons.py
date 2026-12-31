import re,json
names="message-circle camera music image at-sign headphones gamepad-2 message-square clapperboard messages-square users-round message-circle-more newspaper feather message-square-warning venetian-mask heart-handshake cigarette flame eye-off megaphone dices pill crosshair megaphone-off heart image-off shuffle waypoints skull bot search lock lock-open check shield-check map-pin phone siren moon school wifi-off book-open calendar bell house users settings chevron-left arrow-left battery-full wifi signal link graduation-cap calculator palette shopping-bag globe eye chart-no-axes-column hourglass triangle-alert x send mic plus star sun trophy pencil video backpack smile smartphone tablet laptop".split()
o={}
for n in names:
    try: s=open(f'node_modules/lucide-static/icons/{n}.svg').read()
    except FileNotFoundError: print('missing',n); continue
    o[n]=re.sub(r'\s+',' ',re.search(r'<svg[^>]*>(.*)</svg>',s,re.S).group(1)).strip()
open('icons.js','w').write('window.ICONS='+json.dumps(o))
