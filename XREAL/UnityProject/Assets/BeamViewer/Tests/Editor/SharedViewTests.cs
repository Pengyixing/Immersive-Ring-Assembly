using System.IO;
using BeamViewer;
using NUnit.Framework;
using UnityEngine;

public sealed class SharedViewTests
{
    static SharedPose Pose(string name)
    {
        string src=File.ReadAllText("Assets/BeamViewer/Tests/Editor/Fixtures/beam-"+name+".json");
        return JsonUtility.FromJson<SharedPose>(src);
    }

    static byte[] Packet(byte kind,string text)
    {
        byte[] bytes=System.Text.Encoding.UTF8.GetBytes(" "+text);
        bytes[0]=kind;
        return bytes;
    }

    [Test]
    public void PanoramaToTrainingKeepsReceiverAliveAndRecoversAfterBadSnapshot()
    {
        var go=new GameObject("Viewer switch test");
        var viewer=go.AddComponent<PanoramaViewer>();
        var config=new VideoConfiguration { codec="h264",width=2048,height=1024,
            nalUnitHeaderLength=4,parameterSets=new[]{"ZwE=","aAI="} };
        var live=new SharedPose { mode="live", position=new[]{0f,0,0},forward=new[]{1f,0,0} };
        try {
            foreach(string kind in new[]{"movie","photo","live"}) {
                live.panoramaKind=kind;
                Assert.IsTrue(viewer.TryAccept(Packet(2,JsonUtility.ToJson(config))));
                Assert.IsTrue(viewer.TryAccept(Packet(1,JsonUtility.ToJson(live))));
                // May also consume a raw automatic-training packet from the simulator.
                string sample=System.Environment.GetEnvironmentVariable("BEAM_TEST_MODEL_PACKET");
                if(!string.IsNullOrEmpty(sample)) {
                    Assert.IsTrue(viewer.TryAccept(Packet(1,File.ReadAllText(sample))));
                    StringAssert.Contains("拼装模型",viewer.SceneTitle);
                }
                Assert.IsTrue(viewer.TryAccept(Packet(1,JsonUtility.ToJson(Pose("target")))));
                Assert.IsTrue(viewer.HasScene);
                Assert.IsFalse(viewer.IsLibrary);
                var broken=Pose("right");
                broken.parts[broken.parts.Length-1].m=new float[12];
                Assert.IsFalse(viewer.TryAccept(Packet(1,JsonUtility.ToJson(broken))));
                Assert.AreNotEqual("已停止",viewer.Status);
                Assert.IsTrue(viewer.TryAccept(Packet(1,JsonUtility.ToJson(Pose("ring")))));
                StringAssert.Contains("10 / 10",viewer.SceneTitle);
                Assert.IsTrue(viewer.TryAccept(new byte[]{0}));
                Assert.IsFalse(viewer.HasScene);
            }
        } finally {Object.DestroyImmediate(go);}
    }

    [Test]
    public void RejectedFrameLeavesPreviouslyVisiblePartsIntact()
    {
        using(var scene=new SharedSite()){
            scene.Load();
            var before=Pose("target");
            scene.Apply(before);
            var clamp=scene.Root.transform.Find("Clamp");
            var original=clamp.localPosition;
            var next=Pose("target");
            System.Array.Find(next.parts,p=>p.id=="Clamp").m[9]+=1f;
            next.parts[next.parts.Length-1].m=new float[12];
            Assert.Throws<InvalidDataException>(()=>scene.Apply(next));
            Assert.AreEqual(original,clamp.localPosition);
            scene.Apply(Pose("ring"));
        }
    }

    [Test]
    public void LibraryAndLiveRemainDistinctAcrossReentry()
    {
        var go=new GameObject("Viewer test");
        var viewer=go.AddComponent<PanoramaViewer>();
        try {
            foreach(string kind in new[]{"photo","movie","live",null,"<b>unexpected</b>","photo"}){
                var pose=new SharedPose { mode="live", position=new[]{0f,0,0},
                    forward=new[]{1f,0,0}, panoramaKind=kind };
                byte[] packet=System.Text.Encoding.UTF8.GetBytes(" "+JsonUtility.ToJson(pose));
                packet[0]=1;
                viewer.Accept(packet);
                Assert.IsTrue(viewer.HasScene);
                Assert.AreEqual(kind=="photo" || kind=="movie",viewer.IsLibrary);
                Assert.AreEqual(kind=="photo" ? "资源库 · 全景照片" :
                    kind=="movie" ? "资源库 · 全景视频" : "现场全景",viewer.SceneTitle);
                viewer.Accept(new byte[]{0});
                Assert.IsFalse(viewer.IsLibrary);
                Assert.IsFalse(viewer.HasScene);
            }
        } finally {Object.DestroyImmediate(go);}
    }

    [Test]
    public void RecenterSharesFirstDirectionThenLetsBothTurn()
    {
        var frame=new SharedBearing();
        var initial=Quaternion.Euler(10,47,0)*Vector3.forward;
        var remote=Pose("ring").Forward;
        frame.Align(initial,remote);
        Assert.Less(Vector3.Distance(frame.RoomToSite*initial,remote),.0001f);
        var now=Quaternion.AngleAxis(62,Vector3.up)*initial;
        var saved=frame.RoomToSite;
        Assert.Greater(Vector3.Angle(frame.RoomToSite*now,remote),56f);
        Vector3 camera=new Vector3(.1f,1.6f,-.2f);
        foreach(Vector3 station in new[]{Pose("target").Eye, Vector3.zero, new Vector3(-1.2f,.5f,3.1f)}){
            Vector3 origin=frame.Origin(camera,station);
            Assert.Less(Vector3.Distance(frame.RoomToSite*(camera-origin),station),1e-4f);
            Assert.AreEqual(saved,frame.RoomToSite);
        }
        frame.Align(now,Vector3.right);
        Assert.Less(Vector3.Distance(frame.RoomToSite*now,Vector3.right),.0001f);
    }

    [Test]
    public void SwiftFixturesDriveTheActualMeshes()
    {
        using(var scene=new SharedSite()){
            scene.Load();
            var picking=Pose("target");
            Assert.AreEqual(picking.asset,scene.Hash);
            Assert.AreEqual(51,picking.parts.Length);
            scene.Apply(picking);
            Transform root=scene.Root.transform;
            Assert.IsTrue(root.Find("TargetClamp").gameObject.activeSelf);
            Assert.IsTrue(root.Find("SegmentA").gameObject.activeSelf);
            Assert.IsTrue(root.Find("Clamp").gameObject.activeSelf);
            var finished=Pose("ring");
            scene.Apply(finished);
            Assert.IsFalse(root.Find("TargetClamp").gameObject.activeSelf);
            Assert.IsFalse(root.Find("SegmentA").gameObject.activeSelf);
            Assert.IsTrue(root.Find("Slot5SegmentK").gameObject.activeSelf);
            Assert.IsNotNull(root.Find("Slot5SegmentK/Bolts(Clone)"));
            var right=Pose("right");
            Assert.Greater(right.Eye.z,3.5f);
            Assert.Less(picking.Eye.z,-3.5f);
            scene.Apply(right);
            Assert.IsTrue(root.Find("TargetClamp").gameObject.activeSelf);
            scene.Apply(picking);
            Assert.IsFalse(root.Find("Slot5SegmentK").gameObject.activeSelf);
            finished.asset="wrong";
            Assert.Throws<InvalidDataException>(()=>scene.Apply(finished));
        }
    }

    [Test]
    public void SwiftSnapshotsRenderFromIndependentHeadings()
    {
        // Use the same pose, origin, material basis and geometry as the player.
        // A synthetic head turns while the received position remains fixed.
        const int w=1280,h=720;
        var output=System.Environment.GetEnvironmentVariable("BEAM_TEST_CAPTURES");
        var active=RenderTexture.active;
        var oldBasis=Shader.GetGlobalMatrix("_SiteBasis");
        var eye=new GameObject("Test eye");
        var target=new RenderTexture(w,h,24);
        var pixels=new Texture2D(w,h,TextureFormat.RGB24,false);
        try {
            var camera=eye.AddComponent<Camera>();
            camera.enabled=false;
            camera.stereoTargetEye=StereoTargetEyeMask.None;
            camera.clearFlags=CameraClearFlags.SolidColor;
            camera.backgroundColor=Color.black;
            camera.fieldOfView=59;
            camera.nearClipPlane=.05f;
            camera.farClipPlane=60;
            camera.cullingMask=1<<30;
            camera.targetTexture=target;
            target.Create();
            using(var scene=new SharedSite()){
                scene.Load();
                scene.Root.SetActive(true);
                var basis=new SharedBearing();
                Color32[] Sample(string sampleName,SharedPose pose,float headYaw,bool realign) {
                    scene.Apply(pose);
                    foreach(var r in scene.Root.GetComponentsInChildren<MeshRenderer>(true))
                        r.gameObject.layer=30;
                    eye.transform.rotation=Quaternion.Euler(0,headYaw,0);
                    if(realign)basis.Align(eye.transform.forward,pose.Forward);
                    Shader.SetGlobalMatrix("_SiteBasis",Matrix4x4.Rotate(basis.RoomToSite));
                    scene.Root.transform.SetPositionAndRotation(basis.Origin(eye.transform.position,pose.Eye),
                        Quaternion.Inverse(basis.RoomToSite));
                    camera.Render();
                    RenderTexture.active=target;
                    pixels.ReadPixels(new Rect(0,0,w,h),0,0);
                    pixels.Apply();
                    if(!string.IsNullOrEmpty(output)){
                        Directory.CreateDirectory(output);
                        File.WriteAllBytes(Path.Combine(output,sampleName+".png"),pixels.EncodeToPNG());
                    }
                    var samples=pixels.GetPixels32();
                    int lit=0,pink=0,cyan=0;
                    foreach(var px in samples){
                        if(px.r+px.g+px.b>60)lit++;
                        if(px.r>225 && px.g<35 && px.b>225)pink++;
                        if(px.g>px.r+45 && px.b>px.r+35 && px.g>115)cyan++;
                    }
                    Assert.Greater(lit,w*h/4,"Empty view: "+sampleName);
                    Assert.Less(pink,w*h/500,"Missing material: "+sampleName);
                    if(sampleName=="left")Assert.Greater(cyan,500,"Missing target overlay");
                    return samples;
                }
                var initial=Pose("target");
                var first=Sample("left",initial,0,true);
                var turned=Sample("turn",initial,36,false);
                var aligned=Sample("align",initial,36,true);
                int changed=0,restored=0;
                for(int n=0;n<first.Length;n++){
                    if(Mathf.Abs(first[n].r-turned[n].r)>25)changed++;
                    if(Mathf.Abs(first[n].r-aligned[n].r)<8)restored++;
                }
                Assert.Greater(changed,w*h/8);
                Assert.Greater(restored,w*h*9/10);
                Sample("right",Pose("right"),0,true);
                Sample("ring",Pose("ring"),0,true);
            }
        } finally {
            Shader.SetGlobalMatrix("_SiteBasis",oldBasis);
            RenderTexture.active=active;
            Object.DestroyImmediate(eye);
            target.Release();
            Object.DestroyImmediate(target);
            Object.DestroyImmediate(pixels);
        }
    }

    [Test]
    public void InvalidVectorsAreRejected()
    {
        var p=Pose("ring");
        p.position[2]=float.NaN;
        Assert.Throws<InvalidDataException>(()=>{var v=p.Eye;});
        var item=new GameObject();
        try {
            p.parts[0].m=new float[12];
            Assert.Throws<InvalidDataException>(()=>p.parts[0].Apply(item.transform));
        } finally { Object.DestroyImmediate(item); }
    }
}
