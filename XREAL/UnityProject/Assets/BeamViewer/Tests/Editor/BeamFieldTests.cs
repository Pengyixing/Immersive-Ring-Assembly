using System.IO;
using BeamViewer;
using NUnit.Framework;
using UnityEditor;
using UnityEngine;

public sealed class BeamFieldTests
{
    [Test] public void WidthModesAndLeftRightFrusta()
    {
        Assert.AreEqual(1f,BeamField.Span(ViewWidth.Native));
        Assert.AreEqual(1.2f,BeamField.Span(ViewWidth.Wide));
        Assert.AreEqual(1.4f,BeamField.Span(ViewWidth.Overview));
        Assert.AreEqual(ViewWidth.Wide,BeamField.FromPreference(-12));
        Assert.AreEqual(ViewWidth.Wide,BeamField.FromPreference(5));
        var left=Matrix4x4.Frustum(-.045f,.035f,-.025f,.025f,.1f,100);
        var right=Matrix4x4.Frustum(-.035f,.045f,-.025f,.025f,.1f,100);
        foreach(float span in new[]{1f,1.2f,1.4f}) {
            float expected=Mathf.Rad2Deg*(Mathf.Atan(span*.45f)+Mathf.Atan(span*.35f));
            Assert.AreEqual(expected,BeamField.HorizontalAngle(left,span),.0001f);
            Assert.AreEqual(expected,BeamField.HorizontalAngle(right,span),.0001f);
        }
    }

    [Test] public void RigHasFullViewportAndNewControlsHaveGlyphs()
    {
        var rig=AssetDatabase.LoadAssetAtPath<GameObject>("Packages/com.xreal.xr/Runtime/Prefabs/XR Interaction Hands Setup.prefab");
        var camera=rig.GetComponentInChildren<Camera>(true);
        Assert.AreEqual(new Rect(0,0,1,1),camera.rect);
        Assert.AreEqual(StereoTargetEyeMask.Both,camera.stereoTargetEye);
        var font=Resources.Load<Font>("BeamViewer/NotoSansSC");
        foreach(char c in "原生广角全览测边界青色黄色内侧参照收起水平取景约°")
            Assert.IsTrue(font.HasCharacter(c),"Missing glyph: "+c);
    }

    sealed class View:System.IDisposable
    {
        public readonly Camera camera;
        readonly GameObject eye=new GameObject("Beam field test");
        readonly RenderTexture target;
        readonly Texture2D samples;
        readonly RenderTexture old=RenderTexture.active;
        readonly Material sky=RenderSettings.skybox;
        readonly float oldSpan=Shader.GetGlobalFloat(BeamField.Uniform);
        readonly Matrix4x4 basis=Shader.GetGlobalMatrix("_SiteBasis");
        public View(int w=960,int h=540)
        {
            target=new RenderTexture(w,h,24);
            target.Create();
            samples=new Texture2D(w,h,TextureFormat.RGB24,false);
            camera=eye.AddComponent<Camera>();
            camera.enabled=false;
            camera.stereoTargetEye=StereoTargetEyeMask.None;
            camera.fieldOfView=25f;
            camera.nearClipPlane=.05f;
            camera.farClipPlane=80;
            camera.cullingMask=1<<30;
            camera.backgroundColor=Color.black;
            camera.clearFlags=CameraClearFlags.SolidColor;
            camera.targetTexture=target;
            camera.aspect=(float)w/h;
        }
        public Texture2D Render(float span,string file=null)
        {
            Shader.SetGlobalFloat(BeamField.Uniform,span);
            camera.Render();
            RenderTexture.active=target;
            samples.ReadPixels(new Rect(0,0,target.width,target.height),0,0);
            samples.Apply();
            string dir=System.Environment.GetEnvironmentVariable("BEAM_TEST_CAPTURES");
            if(file!=null && !string.IsNullOrEmpty(dir)){
                Directory.CreateDirectory(dir);
                File.WriteAllBytes(Path.Combine(dir,file+".png"),samples.EncodeToPNG());
            }
            return samples;
        }
        public void Dispose(){
            RenderSettings.skybox=sky;
            Shader.SetGlobalFloat(BeamField.Uniform,oldSpan);
            Shader.SetGlobalMatrix("_SiteBasis",basis);
            RenderTexture.active=old;
            Object.DestroyImmediate(eye);
            target.Release();
            Object.DestroyImmediate(target);
            Object.DestroyImmediate(samples);
        }
    }

    [Test] public void WiderPanoramaFollowsHeadAndKeepsEveryCornerFilled()
    {
        using(var view=new View()){
            var camera=view.camera;
            camera.clearFlags=CameraClearFlags.Skybox;
            var shader=Shader.Find("BeamViewer/MonoPanorama");
            var mat=new Material(shader);
            var tex=new Texture2D(1024,512,TextureFormat.RGB24,false);
            try {
                var pixels=new Color32[1024*512];
                for(int y=0;y<512;y++)for(int x=0;x<1024;x++)
                    pixels[y*1024+x]=new Color32((byte)(x/4),(byte)(y/2),146,255);
                tex.SetPixels32(pixels);
                tex.Apply();
                mat.mainTexture=tex;
                var align=Quaternion.Euler(0,-13,0);
                mat.SetMatrix("_BeamBasis",Matrix4x4.Rotate(align));
                RenderSettings.skybox=mat;
                foreach(var head in new[]{Quaternion.identity,Quaternion.Euler(-15,71,3),Quaternion.Euler(18,-60,-3)}) {
                    camera.transform.rotation=head;
                    foreach(var span in new[]{1f,1.20f,1.40f}){
                        Texture2D frame=view.Render(span);
                        foreach(int x in new[]{1,480,958})foreach(int y in new[]{1,270,538}){
                            var d=camera.ViewportPointToRay(new Vector3((x+.5f)/960,(y+.5f)/540,0)).direction;
                            var v=Quaternion.Inverse(head)*d;
                            var ray=align*(head*new Vector3(span*v.x,span*v.y,v.z).normalized);
                            Color c=frame.GetPixel(x,y);
                            Assert.AreEqual(.5f+Mathf.Atan2(ray.x,ray.z)/(2*Mathf.PI),c.r,.013f,"longitude");
                            Assert.AreEqual(.5f+Mathf.Asin(ray.y)/Mathf.PI,c.g,.013f,"latitude");
                            Assert.Greater(c.b,.45f,"empty border");
                        }
                    }
                }
            }finally{ Object.DestroyImmediate(mat); Object.DestroyImmediate(tex); }
        }
    }

    [Test] public void SameStationMoreTunnelVisibleAndReturnToNative()
    {
        using(var view=new View())
        using(var scene=new SharedSite()){
            scene.Load();
            var p=JsonUtility.FromJson<SharedPose>(File.ReadAllText("Assets/BeamViewer/Tests/Editor/Fixtures/beam-target.json"));
            scene.Apply(p);
            scene.Root.SetActive(true);
            foreach(var r in scene.Root.GetComponentsInChildren<MeshRenderer>(true))r.gameObject.layer=30;
            var bearing=new SharedBearing();
            bearing.Align(Vector3.forward,p.Forward);
            Shader.SetGlobalMatrix("_SiteBasis",Matrix4x4.Rotate(bearing.RoomToSite));
            scene.Root.transform.SetPositionAndRotation(bearing.Origin(Vector3.zero,p.Eye),Quaternion.Inverse(bearing.RoomToSite));
            Color32[] Render(float span,string file) {
                scene.SetView(p.Eye,span);
                var colors=view.Render(span,file).GetPixels32();
                int edge=0,filled=0,cyan=0;
                for(int y=0;y<540;y++)for(int x=0;x<960;x++) {
                    var c=colors[y*960+x];
                    if(c.g>c.r+45 && c.b>c.r+35 && c.g>110)cyan++;
                    if(x<=3 || x>=956 || y<=3 || y>=536) {
                        edge++;
                        if(c.r+c.g+c.b>8)filled++;
                    }
                }
                Assert.Greater(filled,edge*.98f,"empty scene edges");
                Assert.Greater(cyan,50,"target disappeared");
                return colors;
            }
            var normal=Render(1,"field-native");
            Render(1.20f,"field-wide");
            var overview=Render(1.40f,"field-overview");
            var restored=Render(1,null);
            int same=0,changed=0,nativeMismatches=0;
            for(int y=1;y<539;y+=2)for(int x=1;x<959;x+=2) {
                var a=normal[960*y+x];
                var b=overview[960*Mathf.RoundToInt(269.5f+(y-269.5f)/1.4f)+Mathf.RoundToInt(479.5f+(x-479.5f)/1.4f)];
                if(Mathf.Abs(a.r-b.r)<20)same++;
                if(Mathf.Abs(a.r-overview[960*y+x].r)>20)changed++;
                // Re-enabling native culling can change transparent draw order
                // and round a blended channel up/down by a single byte.
                var back=restored[960*y+x];
                if(Mathf.Abs(a.r-back.r)>2 || Mathf.Abs(a.g-back.g)>2 || Mathf.Abs(a.b-back.b)>2)
                    nativeMismatches++;
            }
            Debug.Log("Field check: native return differences >2="+nativeMismatches+", same after projection="+same+", changed="+changed);
            Assert.Less(nativeMismatches,100,"native framing did not return");
            Assert.Greater(same,960*540*.17f);
            Assert.Greater(changed,960*540*.04f);
        }
    }

    [Test] public void ObjectOutsideNativeFrustumIsVisibleOnlyInWiderMode()
    {
        using(var view=new View()){
            var marker=GameObject.CreatePrimitive(PrimitiveType.Cube);
            var mat=new Material(Resources.Load<Shader>("BeamShared/Site")){color=Color.white};
            try {
                marker.layer=30;
                marker.transform.position=new Vector3(4.75f,0,10);
                marker.transform.localScale=Vector3.one*.25f;
                var renderer=marker.GetComponent<MeshRenderer>();
                renderer.sharedMaterial=mat;
                var bounds=new BeamDrawBounds();
                bounds.Include(marker);
                bounds.Update(Vector3.zero,1);
                var start=renderer.localBounds;
                Assert.Less(view.Render(1).GetPixel(893,270).r,.05f);
                bounds.Update(Vector3.zero,1.4f);
                Assert.Greater(view.Render(1.4f).GetPixel(893,270).r,.3f);
                bounds.Update(Vector3.zero,1);
                Assert.AreEqual(start,renderer.localBounds);
            }finally {Object.DestroyImmediate(marker);Object.DestroyImmediate(mat);}
        }
    }

    [Test] public void BoundaryReferenceIsIndependentOfWidth()
    {
        using(var view=new View()){
            var shader=Resources.Load<Shader>("BeamShared/Boundary");
            Assert.IsNotNull(shader);
            Assert.IsFalse(ShaderUtil.ShaderHasError(shader));
            var mat=new Material(shader);
            var go=new GameObject("edge",typeof(MeshRenderer),typeof(MeshFilter));
            var mesh=new Mesh();
            try {
                mesh.vertices=new[]{new Vector3(-1,-1),new Vector3(1,-1),new Vector3(1,1),new Vector3(-1,1)};
                mesh.triangles=new[]{0,1,2,2,3,0};
                go.transform.position=Vector3.forward;
                go.GetComponent<MeshFilter>().sharedMesh=mesh;
                go.GetComponent<MeshRenderer>().sharedMaterial=mat;
                go.layer=30;
                foreach(float span in new[]{1,1.4f}){
                    var frame=view.Render(span);
                    foreach(var pt in new[]{new Vector2Int(0,270),new Vector2Int(959,270),new Vector2Int(480,0),new Vector2Int(480,539)}) {
                        var color=frame.GetPixel(pt.x,pt.y);
                        Assert.Greater(color.b,.8f); Assert.Greater(color.g,.8f);
                    }
                    Assert.Greater(frame.GetPixel(48,27).r,.8f);
                    Assert.Less(frame.GetPixel(480,270).maxColorComponent,.05f);
                }
            }finally{Object.DestroyImmediate(go);Object.DestroyImmediate(mat);Object.DestroyImmediate(mesh);}
        }
    }
}
