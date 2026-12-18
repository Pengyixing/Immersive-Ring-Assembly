#!/usr/bin/env python3
"""Convert the same USDZ used on Vision Pro to an indexed, metre-scale Unity mesh cache."""
import sys, pathlib, hashlib, json, struct, zipfile
from pxr import Usd, UsdGeom, UsdShade
import numpy as np

def convert(source, output):
    profile = json.loads(source.with_name("RingProfile.json").read_text())
    assert hashlib.sha256(source.read_bytes()).hexdigest() == profile["sha"]
    output.mkdir(exist_ok=True, parents=True)
    stage = Usd.Stage.Open(str(source))
    assert UsdGeom.GetStageUpAxis(stage) == "Y"
    cache = UsdGeom.XformCache()
    meshes = [UsdGeom.Mesh(p) for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)]
    groups, materials = set(), set()
    total = count = 0
    # Keep the original texture and UV pairing. Unity converts JPEG to GPU textures at import.
    with (output / "SiteMesh.bytes").open("wb") as f, zipfile.ZipFile(source) as files:
        def text(v):
            data = v.encode("utf8")
            f.write(struct.pack("<H",len(data)) + data)
        text("TSJY1")
        text(profile["sha"])
        f.write(struct.pack("<i",len(meshes)))
        for mesh in meshes:
            prim = mesh.GetPrim()
            name = prim.GetParent().GetName()
            groups.add(name)
            assert np.allclose(cache.GetLocalToWorldTransform(prim),np.eye(4))
            assert mesh.GetOrientationAttr().Get() == "rightHanded"
            assert np.all(np.asarray(mesh.GetFaceVertexCountsAttr().Get()) == 3)
            ids = np.asarray(mesh.GetFaceVertexIndicesAttr().Get())
            pts = np.asarray(mesh.GetPointsAttr().Get())[ids]*[40.,40.,-40.]
            assert mesh.GetNormalsInterpolation() == "faceVarying"
            normals = np.asarray(mesh.GetNormalsAttr().Get())*[1,1,-1]
            st = UsdGeom.PrimvarsAPI(prim).GetPrimvar("st")
            uv = np.asarray(st.ComputeFlattened()) if st else np.zeros((len(ids),2))
            raw = np.column_stack((pts,normals,uv)).astype("<f4")
            assert np.isfinite(raw).all()
            vertices, indices = np.unique(raw,axis=0,return_inverse=True)
            indices = indices.reshape((-1,3))[:,[0,2,1]].astype("<i4")
            mat = UsdShade.MaterialBindingAPI(prim).ComputeBoundMaterial()[0].GetPrim()
            shader = UsdShade.Shader(mat.GetChild("Surface"))
            color = np.asarray(shader.GetInput("diffuseColor").Get(),dtype=float)
            color = np.clip(np.where(color<0.0031308,color*12.92,1.055*np.power(color,1/2.4)-.055),0,1)
            coat = mat.GetChild("Coat")
            tex = ""
            if coat:
                filename = UsdShade.Shader(coat).GetInput("file").Get().path
                assert pathlib.Path(filename).name == filename and filename.endswith(".jpg")
                tex = pathlib.Path(filename).stem
                if tex not in materials: (output / filename).write_bytes(files.read(filename))
                materials.add(tex)
                color = [1,1,1]
            text(name)
            text(mat.GetName())
            text(tex)
            f.write(struct.pack("<fffii",*color,len(vertices),len(ids)))
            f.write(vertices.tobytes())
            f.write(indices.tobytes())
            count+=len(vertices)
            total+=len(ids)//3
    assert groups == set(profile["groups"])
    print(f"{len(groups)} groups / {len(meshes)} meshes / {count} vertices / {total} triangles / {len(materials)} base textures")
    print("source = "+profile["sha"])

if __name__=="__main__":
    convert(pathlib.Path(sys.argv[1]).resolve(),pathlib.Path(__file__).resolve().parents[1]/'UnityProject/Assets/Resources/BeamShared')
