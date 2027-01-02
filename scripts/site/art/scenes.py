"""Guide, pricing and setup pictures. See day.py for the daily scenes."""
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from kit import *
from kid import kid

name, shape, lang = sys.argv[1:4]
if name not in ('duo', 'rules', 'pair', 'plan1', 'plan2', 'switches', 'first', 'setup', 'two'):
    raise SystemExit(f'Unknown scene: {name}')
scale, samples = float(sys.argv[4]), int(sys.argv[5])
AR = lang == 'ar'
D = shape == 'd'
T = HERE + '/tex/%s-' + lang + '.png'


def day(p=3.0, w=.6, col='#FFF1DC', sky='#CFEDE7'):
    world(sky, w)
    sun((48, 0, -38), p, 8, col)
    floor()


def shoot(x, y, z, ax, az, lens, w=2400, h=1200):
    if AR:
        mirror()
        x, ax = -x, -ax
    cam((x, y, z), (ax, 0, az), lens)
    render(f'{HERE}/out/{name}-{shape}-{lang}.png', w, h, scale, samples)


reset()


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
