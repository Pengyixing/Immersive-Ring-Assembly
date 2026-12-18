using System;
using System.IO;
using System.Text;
using UnityEngine;
using UnityEngine.XR;

namespace BeamViewer
{
    // This player never opens a gateway, cloud relay, camera or operator connection.
    // The phone is for pairing. XREAL's tracking rig remains completely unmodified.
    public sealed class PanoramaViewer : MonoBehaviour
    {
        public Material panoramaMaterial;
        public Texture calibrationTexture;
        public string Address { get; private set; } = "";
        public string Pin { get; private set; } = "";
        public string DeviceId { get; private set; } = "";
        public bool Discoverable { get; private set; }
        public string Pending { get; private set; } = "";
        public string Status { get; private set; } = "准备接收";
        public string SceneTitle { get; private set; } = "等待沉浸空间";
        public bool HasScene => pose!=null && Time.unscaledTime-lastPose<1.2f;
        SharedSite site;
        readonly SharedBearing basis=new SharedBearing();
        AndroidPanoramaDecoder decoder;
        VideoConfiguration configuration;
        AndroidJavaObject receiver;
        SharedPose pose;
        Material sky, original;
        bool needsCenter, wasPressed, needsKey=true, started, paused;
        ulong? sequence;
        long rendered;
        int generation;
        float nextWarning, retrySiteAt;
        string recovery;
        float lastPose, lastVideo=float.NegativeInfinity, nextStatus, restartAfter, decoderStarted;
        public bool IsLibrary => pose!=null && pose.mode=="live" &&
            (pose.panoramaKind=="photo" || pose.panoramaKind=="movie");
        Camera xr;
        CameraClearFlags oldClear;
        Color oldColor;
        Transform notice;
        GameObject boundary;
        Mesh borderMesh;
        Material borderMaterial;
        float hideBoundaryAt;
        public bool CheckingBoundary => boundary && boundary.activeSelf;
        public ViewWidth Width {get; private set;} = ViewWidth.Wide;
        public string ViewInfo {get; private set;} = "";

        public void SetViewWidth(ViewWidth width)
        {
            Width=BeamField.FromPreference((int)width);
            PlayerPrefs.SetInt(BeamField.Preference,(int)Width);
            PlayerPrefs.Save();
            ApplyWidth();
        }

        void ApplyWidth()
        {
            float span=BeamField.Span(Width);
            Shader.SetGlobalFloat(BeamField.Uniform,span);
            if(pose!=null && pose.mode=="model")site?.SetView(pose.Eye,span);
            if(CheckingBoundary)DescribeView();
        }

        void DescribeView()
        {
            ViewInfo="青色为画面边缘，黄色为内侧参照";
            if(!xr || !xr.stereoEnabled)return;
            var p=xr.GetStereoProjectionMatrix(Camera.StereoscopicEye.Left);
            var angle=BeamField.HorizontalAngle(p,BeamField.Span(Width));
            if(angle>0 && angle<180)ViewInfo="左眼水平取景约 "+Mathf.RoundToInt(angle)+"°    ·    青框为画面边缘";
        }

        // An optional clip-space reference for each eye. It never scales with
        // the model, changes the stream or enters the phone controller canvas.
        public void ToggleBoundary()
        {
            if(CheckingBoundary){boundary.SetActive(false);return;}
            if(!xr)return;
            if(!boundary){
                var shader=Resources.Load<Shader>("BeamShared/Boundary");
                if(!shader || !shader.isSupported)return;
                borderMaterial=new Material(shader);
                borderMesh=new Mesh {name="Beam view edges"};
                borderMesh.vertices=new[]{new Vector3(-1,-1,0),new Vector3(-1,1,0),
                    new Vector3(1,1,0),new Vector3(1,-1,0)};
                borderMesh.triangles=new[]{0,1,2,0,2,3};
                boundary=new GameObject("眼镜边界",typeof(MeshFilter),typeof(MeshRenderer));
                boundary.transform.SetParent(xr.transform,false);
                boundary.transform.localPosition=Vector3.forward;
                boundary.GetComponent<MeshFilter>().sharedMesh=borderMesh;
                var renderer=boundary.GetComponent<MeshRenderer>();
                renderer.sharedMaterial=borderMaterial;
                renderer.shadowCastingMode=UnityEngine.Rendering.ShadowCastingMode.Off;
                renderer.receiveShadows=false;
            }
            DescribeView();
            hideBoundaryAt=Time.unscaledTime+8;
            boundary.SetActive(true);
        }

        void Start()
        {
            Application.targetFrameRate=60;
            Screen.sleepTimeout=SleepTimeout.NeverSleep;
            Width=BeamField.FromPreference(PlayerPrefs.GetInt(BeamField.Preference,(int)ViewWidth.Wide));
            ApplyWidth();
            sky=new Material(panoramaMaterial);
            sky.SetMatrix("_BeamBasis",Matrix4x4.identity);
            sky.SetFloat("_Rotation",0);
            original=RenderSettings.skybox;
            RenderSettings.skybox=sky;
            gameObject.AddComponent<BeamPhoneControls>().Initialize(this);
            started=true;
            Restart();
        }

        public void Restart()
        {
            Stop();
            Address="";Pin="";Pending="";
            Status="准备接收";
#if UNITY_ANDROID && !UNITY_EDITOR
            try {
                using(var unity=new AndroidJavaClass("com.unity3d.player.UnityPlayer"))
                using(var activity=unity.GetStatic<AndroidJavaObject>("currentActivity"))
                using(var factory=new AndroidJavaClass("com.tsjy.beamviewer.BeamIdentity"))
                    receiver=factory.CallStatic<AndroidJavaObject>("start",activity);
                generation=0;
            } catch(Exception) { Status="接收服务无法启动，请重试"; }
#else
            Status="编辑器预览";
#endif
        }
        public void Allow() { if(Pending!="") receiver?.Call("allow",Pending); }
        public void Reject() { receiver?.Call("reject"); ResetScene(); }
        public void Recenter(){needsCenter=true;}

        void ResetDecoder()
        {
            if(sky)sky.SetTexture("_MainTex",calibrationTexture);
            var retiring=decoder;
            decoder=null; configuration=null;
            sequence=null; needsKey=true; rendered=0; lastVideo=float.NegativeInfinity;
            try { retiring?.Dispose(); }
            catch(Exception error) { Warn("decoder release",error); }
        }

        void ResetScene()
        {
            if(site!=null)site.Root.SetActive(false);
            if(decoder!=null || configuration!=null)ResetDecoder();
            recovery=null;
            pose=null;
            needsCenter=true;
            SceneTitle="等待沉浸空间";
        }

        void StartDecoder(VideoConfiguration config)
        {
            ResetDecoder();
            configuration=config;
            decoder=new AndroidPanoramaDecoder(config);
            decoderStarted=Time.unscaledTime;
        }

        void Warn(string stage,Exception error)
        {
            if(Time.unscaledTime<nextWarning)return;
            nextWarning=Time.unscaledTime+2f;
            Debug.LogWarning("[Beam] "+stage+" / "+error.GetType().Name);
        }

        // A pose is a complete snapshot. Bad scene data must not close the
        // approved socket or stop discovery. The next valid snapshot can heal it.
        public bool TryAccept(byte[] packet)
        {
            try { Accept(packet); return true; }
            catch(Exception error) {
                bool isPose=packet!=null && packet.Length>0 && packet[0]==1;
                if(isPose) {
                    recovery="画面同步中，等待有效姿态";
                    if(!HasScene)SceneTitle=recovery;
                } else { needsKey=true; }
                Warn(isPose ? "pose" : "video",error);
                return false;
            }
        }

        public void Accept(byte[] packet)
        {
            int kind=packet[0];
            if(kind==0){ResetScene();return;}
            if(kind==1){
                var next=JsonUtility.FromJson<SharedPose>(Encoding.UTF8.GetString(packet,1,packet.Length-1));
                if(next==null || next.Forward.sqrMagnitude<.5f || (next.mode!="live" && next.mode!="model"))
                    throw new InvalidDataException("Invalid pose");
                _=next.Eye;
                if(next.count<0 || next.count>10 || (next.piece?.Length??0)>16)throw new InvalidDataException();
                if(pose==null || pose.mode!=next.mode)needsCenter=true;
                if(next.mode=="model"){
                    if(decoder!=null || configuration!=null)ResetDecoder();
                    if(site==null) {
                        if(Time.unscaledTime<retrySiteAt)return;
                        var candidate=new SharedSite();
                        try {candidate.Load();site=candidate;}
                        catch { retrySiteAt=Time.unscaledTime+2; candidate.Dispose(); throw; }
                    }
                    site.Apply(next);
                    site.SetView(next.Eye,BeamField.Span(Width));
                    SceneTitle="拼装模型    "+next.piece+"    "+next.count+" / 10";
                }else {
                    if(site!=null)site.Root.SetActive(false);
                    // Keep legacy live senders compatible. Never display arbitrary
                    // titles, paths or markup supplied by the sender.
                    SceneTitle=next.panoramaKind=="photo" ? "资源库 · 全景照片" :
                        next.panoramaKind=="movie" ? "资源库 · 全景视频" : "现场全景";
                }
                recovery=null;
                pose=next;
                lastPose=Time.unscaledTime;
                return;
            }
            if(kind==2){
                ResetScene();
                StartDecoder(TsjyVideoProtocol.ParseConfiguration(Encoding.UTF8.GetString(packet,1,packet.Length-1)));
                return;
            }
            if(kind!=3 || decoder==null || configuration==null)return;
            var bytes=new byte[packet.Length-1];
            Buffer.BlockCopy(packet,1,bytes,0,bytes.Length);
            var video=TsjyVideoProtocol.ParsePacket(bytes,8388608);
            if(video.Header.width!=configuration.width || video.Header.height!=configuration.height)
                throw new InvalidDataException("Frame size mismatch");
            // The Android surface may have stopped presenting while the app
            // still receives video. Restart locally at an IDR, keeping the
            // approved connection and the user's independent heading.
            if(video.Header.isKeyframe && sequence.HasValue &&
                Time.unscaledTime-Mathf.Max(decoderStarted,lastVideo)>2.5f)
                StartDecoder(configuration);
            if(sequence.HasValue && sequence.Value+1!=video.Header.sequence)needsKey=true;
            sequence=video.Header.sequence;
            if(needsKey && !video.Header.isKeyframe)return;
            decoder.Feed(video,TsjyVideoProtocol.AvccToAnnexB(video.Avcc,configuration.nalUnitHeaderLength),needsKey);
            needsKey=false;
        }

        void Update()
        {
            if(CheckingBoundary && Time.unscaledTime>=hideBoundaryAt)boundary.SetActive(false);
            if(!xr && Camera.main){
                xr=Camera.main;
                xr.rect=new Rect(0,0,1,1);
                oldClear=xr.clearFlags; oldColor=xr.backgroundColor;
                xr.backgroundColor=Color.black;
                // A compact head-relative label is only present while there is no fresh picture.
                var text=new GameObject("同步提示",typeof(TextMesh)).GetComponent<TextMesh>();
                text.font=Resources.Load<Font>("BeamViewer/NotoSansSC");
                if(text.font)text.GetComponent<Renderer>().sharedMaterial=text.font.material;
                text.anchor=TextAnchor.MiddleCenter;text.alignment=TextAlignment.Center;
                text.fontSize=56; text.characterSize=.0025f;
                text.color=new Color(.65f,.91f,1);
                notice=text.transform;
                notice.SetParent(xr.transform,false);notice.localPosition=new Vector3(0,0,1.3f);
            }
            if(receiver==null || paused)return;
            try {
                int next=receiver.Call<int>("generation");
                if(next!=generation){ResetScene();generation=next;}
                if(Time.unscaledTime>=nextStatus){
                    nextStatus=Time.unscaledTime+.2f;
                    if(receiver.Call<bool>("needsRestart")){
                        if(restartAfter==0)restartAfter=Time.unscaledTime+1.5f;
                        if(Time.unscaledTime>=restartAfter){Restart();return;}
                    }
                    Discoverable=receiver.Call<bool>("advertised");
                    DeviceId=receiver.Call<string>("deviceId")??"";
                    Address=receiver.Call<string>("host")??"";
                    Pin=receiver.Call<string>("code")??"";
                    Pending=receiver.Call<string>("pending")??"";
                    Status=receiver.Call<string>("status")??"";
                }
                for(int k=0;k<6;k++) {
                    sbyte[] raw=receiver.Call<sbyte[]>("nextPacket");
                    if(raw==null || raw.Length==0)break;
                    var buffer=new byte[raw.Length];
                    Buffer.BlockCopy(raw,0,buffer,0,raw.Length);
                    TryAccept(buffer);
                }
            }catch(Exception e){
                Warn("receiver",e);
                // Stop only for a failed transport bridge. A retry starts a
                // new approval flow and is never triggered by media packets.
                Stop(); Status="接收服务异常，请重试";
                return;
            }
            try {
                decoder?.Tick();
                if(decoder!=null && decoder.Texture && decoder.RenderedFrames>rendered){
                    rendered=decoder.RenderedFrames;
                    sky.SetTexture("_MainTex",decoder.Texture);
                    lastVideo=Time.unscaledTime;
                }
            }catch(Exception e){
                Warn("video surface",e);
                needsKey=true;
                lastVideo=float.NegativeInfinity;
            }
            var pad=InputDevices.GetDeviceAtXRNode(XRNode.RightHand);
            bool pressed=pad.TryGetFeatureValue(CommonUsages.primaryButton,out bool down)&&down;
            if(pressed && !wasPressed)Recenter();
            wasPressed=pressed;
        }

        void LateUpdate()
        {
            if(!xr)return;
            bool active=HasScene;
            bool live=active && pose.mode=="live";
            bool visible=active && (!live || Time.unscaledTime-lastVideo<1.2f);
            xr.clearFlags=visible && live ? CameraClearFlags.Skybox : CameraClearFlags.SolidColor;
            if(site!=null && site.Root.activeSelf!=(visible && !live))site.Root.SetActive(visible && !live);
            if(notice){
                bool libraryTag=visible && IsLibrary;
                notice.gameObject.SetActive(!visible || libraryTag);
                if(notice.gameObject.activeSelf){
                    var label=notice.GetComponent<TextMesh>();
                    notice.localPosition=new Vector3(0,libraryTag ? .20f : 0,1.3f);
                    label.characterSize=libraryTag ? .0011f : .0025f;
                    label.color=libraryTag?new Color(1,.82f,.40f):new Color(.65f,.91f,1);
                    if(libraryTag){
                        if(label.text!=SceneTitle)label.text=SceneTitle;
                    }else{
                        var message=recovery!=null?recovery:live?"等待全景关键帧":pose!=null?"同步已暂停":Pending!=""?"请在 Beam Pro 上确认连接":
                            Status=="已连接"?"已连接，等待 Vision Pro 进入沉浸空间":"请在 Beam Pro 上连接 Vision Pro";
                        if(label.text!=message)label.text=message;
                    }
                }
            }
            if(!visible)return;
            if(needsCenter){
                basis.Align(xr.transform.forward,pose.Forward);
                Shader.SetGlobalMatrix("_SiteBasis",Matrix4x4.Rotate(basis.RoomToSite));
                sky.SetMatrix("_BeamBasis",Matrix4x4.Rotate(basis.RoomToSite));
                needsCenter=false;
            }
            if(!live && site!=null){
                site.Root.transform.SetPositionAndRotation(basis.Origin(xr.transform.position,pose.Eye),
                    Quaternion.Inverse(basis.RoomToSite));
            }
        }

        public void Stop(){
            if(boundary)boundary.SetActive(false);
            if(receiver!=null){
                receiver.Call("close");
                receiver.Dispose();receiver=null;
            }
            Discoverable=false; DeviceId="";restartAfter=0;
            ResetScene();Status="已停止";Pin="";Address="";Pending="";
        }
        void OnApplicationPause(bool background){
            if(!started || paused==background)return;
            paused=background;
            if(paused)Stop();else Restart();
        }
        void OnDestroy(){
            Stop();
            site?.Dispose();
            if(!started)return;
            if(xr){xr.clearFlags=oldClear;xr.backgroundColor=oldColor;}
            if(notice)Destroy(notice.gameObject);
            if(boundary)Destroy(boundary);
            if(borderMesh)Destroy(borderMesh);
            if(borderMaterial)Destroy(borderMaterial);
            Shader.SetGlobalFloat(BeamField.Uniform,1);
            RenderSettings.skybox=original;
            Destroy(sky);
        }
    }
}
