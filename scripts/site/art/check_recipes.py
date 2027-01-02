"""Check the day/plate recipes without Blender. Run this file directly.

Mutants: omit a scene, restore a track, drop a child from a plan, reflect
the mark or phone text, change the opener lens, or accept a retired scene.
Actual materials, lighting and framing still need a visual render review.
"""
import ast
import inspect
import math
from pathlib import Path
import runpy
import sys
import types
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
DAY = 'wake school link chat ai sos ask sleep close'.split()
OPENERS = ['setup', 'two']
PLATES = 'duo rules plan1 plan2 first switches pair'.split()


def stub(parts, calls):
    # Bind the real parameter signatures, including keyword arguments,
    # without executing bpy imports or the bodies of drawing functions.
    module = types.ModuleType('parts')
    for file in parts:
        for node in ast.parse((HERE / file).read_text()).body:
            if isinstance(node, ast.FunctionDef):
                node.body = [ast.Pass()]
                code = ast.fix_missing_locations(ast.Module([node], []))
                namespace = {}
                exec(compile(code, file, 'exec'), namespace)
                signature = inspect.signature(namespace[node.name])

                def record(*args, _name=node.name, _sig=signature, **kwargs):
                    bound = _sig.bind(*args, **kwargs)
                    bound.apply_defaults()
                    calls.setdefault(_name, []).append(bound.arguments)
                    return types.SimpleNamespace(rotation_euler=[0, 0, 0],
                                                 data=types.SimpleNamespace(materials=[]))
                setattr(module, node.name, record)
    # scenes.toggle creates one Blender group for the switch and its knob.
    class Objects(list):
        def new(self, *args):
            return types.SimpleNamespace()

    obj = types.SimpleNamespace
    module.bpy = obj(data=obj(objects=Objects()),
                     context=obj(collection=obj(objects=obj(link=lambda group: None))))
    return module


def check(scene, layout, lang, draft):
    calls = {}
    parts = stub(('kit.py', 'kid.py'), calls)
    plate = scene in PLATES
    script = HERE / ('scenes.py' if plate or scene in OPENERS else 'day.py')
    scale, samples = (.5, 16) if draft else (.8 if layout == 'd' else 1, 48)
    args = [str(script), scene, layout, lang, str(scale), str(samples)]
    with patch.dict(sys.modules, kit=parts, kid=parts), \
         patch.object(sys, 'argv', args), patch.object(sys, 'path', list(sys.path)):
        runpy.run_path(str(script))

    assert all(len(calls.get(key, [])) == 1 for key in ('reset', 'render', 'cam')), scene
    assert 'track' not in calls and 'on' not in calls
    assert len(calls.get('mirror', [])) == int(lang == 'ar')
    render = calls['render'][0]
    assert Path(render['out']).name == f'{scene}-{layout}-{lang}.png'
    assert (render['scale'], render['samples']) == (scale, samples)
    if plate:
        dims = (1200, 800 if scene.startswith('plan') else 1100)
    elif layout == 'd':
        dims = (2400, 1200)
    else:
        dims = (1000, 1000 if scene in OPENERS else 1100 if scene == 'wake' else 1000)
    assert (render['w'], render['h']) == dims
    if scene in ('wake', 'ai', 'sleep', 'close'):
        assert len(calls['ring']) == len(calls['keep_at']) == 1
        assert calls['ring'][0]['x'] == calls['keep_at'][0]['x']
    if scene == 'school':
        assert calls['school'][0]['mir'] == (lang == 'ar')
    if scene == 'ask':
        # Both hands must point down at 19:20, minute hand to viewer's right.
        for hand, minutes in zip(calls['path'][:2], (20, 35 + 20/12), strict=True):
            start, end = hand['pts']
            dx = (end[0] - start[0]) * (-1 if lang == 'ar' else 1)
            assert math.isclose(math.atan2(dx, end[2] - start[2]) % math.tau,
                                math.pi*minutes/30)
    if scene == 'ai':
        bubbles = calls['bubble']
        red, = [b for b in bubbles if b['m'] == 'red']
        assert len(bubbles) > 10 and red['z'] > max(b['z'] for b in bubbles if b != red)
    else:
        people = calls['kid']
        assert len(people) == {'plan1': 3, 'plan2': 10, 'ask': 2, 'close': 2, 'setup': 2, 'two': 2}.get(scene, 1)
        assert any(child['hair'] == 'buns' and child['top'] == ('lav' if scene in
                   ('wake', 'sleep') else 'amber') for child in people)
    if scene in OPENERS:
        # A shorter lens silently crops the composition differently even
        # when the dimensions and the number of characters stay the same.
        assert calls['cam'][0]['lens'] == (41 if layout == 'd' else
                                           108 if scene == 'setup' else 100)
        child, parent = people
        assert not child['adult'] and parent['adult']
        assert child['loc'][0] < parent['loc'][0]
        assert all(p['phone'] and p['arms'] for p in people)
        if scene == 'setup':
            code, = calls['phone']
            assert code['img'].endswith(f'parent-code-{lang}.png')
            assert code['mir'] == (lang == 'ar')
            assert all(p['hips'][2] < .5 and p['feet'] for p in people)
            assert len(calls['prism']) == 2  # two switch bodies
        else:
            assert child['bag'] and len(calls['house']) == 1
            bridge, = calls['path']
            points = bridge['pts']
            assert points[0][0] < 0 < points[-1][0]
            assert max(pt[2] for pt in points) > 4
            for person, pt in zip(people, (points[0], points[-1])):
                x, y, z = person['phone'][0]
                yaw, size = person['rz'], person['s']
                centre = (x*math.cos(yaw) - y*math.sin(yaw),
                          x*math.sin(yaw) + y*math.cos(yaw), z)
                actual = [c + size*v for c, v in zip(person['loc'], centre)]
                assert math.dist(actual, pt) < .30
    if plate:
        phones = calls.get('phone', [])
        assert len(phones) == (0 if scene.startswith('plan') else 1 if scene in
                               ('switches', 'first') else 2)
        for screen in phones:
            assert screen['mir'] == (lang == 'ar')
            assert screen['img'].endswith(f'-{lang}.png')


def check_retired_scene():
    # A retired scene must fail before it can reset the scene or write a file.
    calls = {}
    parts = stub(('kit.py', 'kid.py'), calls)

    def unexpected_reset():
        raise AssertionError('retired scene reached reset')

    parts.reset = unexpected_reset
    script = HERE / 'scenes.py'
    with patch.dict(sys.modules, kit=parts, kid=parts), \
         patch.object(sys, 'argv', [str(script), 'route', 'm', 'en', '1', '48']), \
         patch.object(sys, 'path', list(sys.path)):
        try:
            runpy.run_path(str(script))
        except SystemExit as error:
            assert 'Unknown scene' in str(error)
        else:
            raise AssertionError('retired scene accepted')
    assert not calls, 'retired scene changed the stage'


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Assertions must be enabled')
    check_retired_scene()
    total = 0
    for scene in DAY + PLATES + OPENERS:
        for layout in ('m',) if scene in PLATES else ('d', 'm'):
            for lang in ('en', 'ar'):
                for draft in (True, False):
                    check(scene, layout, lang, draft)
                    total += 1
    print(f'{total} scene recipe checks passed (without Blender)')
