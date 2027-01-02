import sys,os; HERE=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,HERE); from kit import *
reset(); world('#CFEDE7',.75); sun((48,0,-38),2.6,8); ball(0,0,0,1,'amber'); cam((0,-12,3),(0,0,0),70); bpy.data.cameras[0].type='ORTHO'; bpy.data.cameras[0].ortho_scale=2.03; render(HERE+'/out/marble.png',200,200,1,48)
