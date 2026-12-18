"""Inspect the Beam mesh cache and actual Swift poses in Blender without Unity or hardware.
Run with Blender --background --factory-startup --python tests/inspect_scene.py.
These geometry checks deliberately use Blender lighting, not XREAL screenshots.
"""
from pathlib import Path
import bpy, numpy as np, json, struct, math
from mathutils import Vector, Matrix
base=Path(__file__).resolve().parents[1]
folder=base/"UnityProject/Assets/Resources/BeamShared"
poses=base/"UnityProject/Assets/BeamViewer/Tests/Editor/Fixtures"
out=base/"验证"
out.mkdir(exist_ok=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
scene=bpy.context.scene
scene.render.engine="CYCLES"
scene.cycles.samples=4
scene.cycles.max_bounces=2
scene.cycles.use_denoising=True
scene.render.resolution_x=1380
scene.render.resolution_y=776
scene.render.resolution_percentage=100
scene.render.image_settings.file_format="PNG"
scene.world=bpy.data.worlds.new("Workshop")
scene.world.color=(.39,.39,.41)
groups={}
materials={}
def surface(name,tex,color):
    if name in materials: return materials[name]
    material=bpy.data.materials.new(name)
    material.use_nodes=True
    nodes=material.node_tree.nodes
    bsdf=nodes.get("Principled BSDF")
    bsdf.inputs['Base Color'].default_value=(*[float(c)**2.2 for c in color],1)
    bsdf.inputs['Roughness'].default_value=.68
    if tex:
        texture=nodes.new("ShaderNodeTexImage")
        texture.image=bpy.data.images.load(str(folder/(tex+".jpg")),check_existing=True)
        material.node_tree.links.new(texture.outputs[0],bsdf.inputs[0])
    if name=="Alignment":
        bsdf.inputs['Emission Color'].default_value=(.01,.94,.83,1)
        bsdf.inputs['Emission Strength'].default_value=1.9
        bsdf.inputs['Alpha'].default_value=.17
    materials[name]=material
    return material
with (folder/"SiteMesh.bytes").open("rb") as data:
    def unpack(sig):
        return struct.unpack("<"+sig,data.read(struct.calcsize("<"+sig)))
    def text():
        return data.read(unpack("H")[0]).decode()
    assert text()=="TSJY1"
    sha=text()
    n=unpack("i")[0]
    vertices=triangles=0
    for _ in range(n):
        key,name,tex=text(),text(),text()
        r,g,b,v,t=unpack('fffii')
        points=np.frombuffer(data.read(v*32),'<f4').reshape((-1,8))
        ids=np.frombuffer(data.read(t*4),'<i4').reshape((-1,3))[:,[0,2,1]]
        assert np.all(np.isfinite(points)) and ids.min()>=0 and ids.max()<v
        vertices+=v
        triangles+=len(ids)
        mesh=bpy.data.meshes.new(key+"."+name)
        mesh.from_pydata(points[:,[0,2,1]].tolist(),[],ids.tolist())
        uv=mesh.uv_layers.new()
        uv.data.foreach_set("uv",np.ascontiguousarray(points[ids.ravel(),6:]).ravel())
        mesh.materials.append(surface(name,tex,(r,g,b)))
        mesh.update()
        groups.setdefault(key,[]).append(mesh)
    assert not data.read(1)
print("CACHE",sha,len(groups),n,vertices,triangles,flush=True)
assert (len(groups),n,vertices,triangles)==(54,247,464161,356752)
def link(obj):
    scene.collection.objects.link(obj)
    return obj
cam=link(bpy.data.objects.new("Observer",bpy.data.cameras.new("Eyes")))
cam.data.angle=math.radians(89)
scene.camera=cam
for pos,power in [((1.7,-3.9,.7),950),((-1,3.65,1.3),890),((8.4,.55,2.9),1520),((11,-1.8,1.1),335),((17,1.0,1.1),785)]:
    light=bpy.data.lights.new("Workshop lamp","POINT")
    light.energy=power
    light.shadow_soft_size=1.85
    lamp=link(bpy.data.objects.new("Lamp",light))
    lamp.location=pos
ghost=surface("Alignment","",(.12,.91,.83))
C=Matrix(((1,0,0,0),(0,0,1,0),(0,1,0,0),(0,0,0,1)))
def place(name,matrix,highlight=False):
    for mesh in groups[name]:
        obj=link(bpy.data.objects.new(name,mesh))
        obj.matrix_world=matrix
        if highlight:
            obj.material_slots[0].link='OBJECT'
            obj.material_slots[0].material=ghost
def inspect(source,dest):
    for obj in list(scene.objects):
        if obj.type=="MESH":bpy.data.objects.remove(obj,do_unlink=True)
    frame=json.loads((poses/source).read_text())
    assert frame["asset"]==sha
    for part in frame["parts"]:
        m=part["m"]
        T=C@Matrix([m[i:i+3]+[float(i==9)] for i in range(0,12,3)]).transposed()@C
        assert T.to_3x3().determinant()>1.e-5
        place(part["source"],T,part["id"]=="Target")
        if part["id"].startswith("Slot"):place("Bolts",T)
    for name in ["Liner","Support","Crown","Near","Gallery","Balcony","Overhead"]:
        place(name,Matrix.Translation((11.4,0,0)))
    cam.location=C.to_3x3()@Vector(frame['position'])
    gaze=C.to_3x3()@Vector(frame['forward'])
    cam.rotation_euler=gaze.to_track_quat('-Z','Y').to_euler()
    print("POSE",source,cam.location,gaze,flush=True)
    scene.render.filepath=str(out/dest)
    bpy.ops.render.render(write_still=True)
inspect("beam-target.json","左侧走台-取片-离线几何核对.png")
inspect("beam-right.json","右侧走台-手动-离线几何核对.png")
inspect("beam-ring.json","左侧走台-合环-离线几何核对.png")
