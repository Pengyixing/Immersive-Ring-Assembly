using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using UnityEngine;
using UnityEngine.Rendering;

namespace BeamViewer
{
    [Serializable] public sealed class SitePart
    {
        public string id, source;
        public float[] m;
        public void Validate()
        {
            if(m==null || m.Length!=12) throw new InvalidDataException();
            foreach(var x in m) if(!float.IsFinite(x) || Mathf.Abs(x)>100) throw new InvalidDataException();
            Vector3 right=new Vector3(m[0],m[1],m[2]), up=new Vector3(m[3],m[4],m[5]), forward=new Vector3(m[6],m[7],m[8]);
            if(forward.sqrMagnitude<1e-8f || up.sqrMagnitude<1e-8f || right.sqrMagnitude<1e-8f ||
               Vector3.Dot(Vector3.Cross(right.normalized,up.normalized),forward.normalized)<.99f)
                throw new InvalidDataException("Invalid part basis");
        }
        internal void ApplyValidated(Transform item)
        {
            Vector3 right=new Vector3(m[0],m[1],m[2]), up=new Vector3(m[3],m[4],m[5]), forward=new Vector3(m[6],m[7],m[8]);
            item.localPosition=new Vector3(m[9],m[10],m[11]);
            item.localRotation=Quaternion.LookRotation(forward,up);
            item.localScale=new Vector3(right.magnitude,up.magnitude,forward.magnitude);
        }
        public void Apply(Transform item) { Validate(); ApplyValidated(item); }
    }

    [Serializable] public sealed class SharedPose
    {
        public string mode, asset, piece, panoramaKind;
        public int count;
        public float[] position, forward;
        public SitePart[] parts;
        static Vector3 Read(float[] f)
        {
            if (f==null || f.Length!=3)throw new InvalidDataException();
            var v=new Vector3(f[0],f[1],f[2]);
            if (!(v.sqrMagnitude<10000)) throw new InvalidDataException();
            return v;
        }
        public Vector3 Eye => Read(position);
        public Vector3 Forward => Read(forward).normalized;
    }

    // Keep the original XREAL pose provider in charge of the camera at all times.
    // Only the site and the skybox are transformed into the local tracking frame.
    public sealed class SharedBearing
    {
        public Quaternion RoomToSite {get; private set;} = Quaternion.identity;
        public void Align(Vector3 local,Vector3 remote)
        {
            if(local.sqrMagnitude<.5f || remote.sqrMagnitude<.5f)return;
            RoomToSite=Quaternion.LookRotation(remote,Vector3.up)*
                Quaternion.Inverse(Quaternion.LookRotation(local,Vector3.up));
        }
        public Vector3 Origin(Vector3 camera,Vector3 observer)
            => camera-Quaternion.Inverse(RoomToSite)*observer;
    }

    public sealed class SharedSite : IDisposable
    {
        public readonly GameObject Root=new GameObject("盾构隧道 · 同看");
        public string Hash { get; private set; }
        readonly Dictionary<string, GameObject> parts=new Dictionary<string,GameObject>();
        readonly Dictionary<string, GameObject> slots=new Dictionary<string,GameObject>();
        readonly Dictionary<string, Material> mats=new Dictionary<string,Material>();
        readonly List<Mesh> meshes=new List<Mesh>();
        readonly HashSet<string> seen=new HashSet<string>();
        readonly GameObject[] resolved=new GameObject[68];
        readonly BeamDrawBounds viewBounds=new BeamDrawBounds();
        public void SetView(Vector3 eyeInSite,float span) =>
            viewBounds.Update(Root.transform.TransformPoint(eyeInSite),span);
        Material target;
        static string Str(BinaryReader r) => Encoding.UTF8.GetString(r.ReadBytes(r.ReadUInt16()));
        GameObject Group(string id)
        {
            if (!parts.TryGetValue(id,out var root)) {
                root=parts[id]=new GameObject(id);root.transform.SetParent(Root.transform,false);
            }
            return root;
        }
        Material Surface(string id,Color tint,string file="")
        {
            if (mats.TryGetValue(id,out var mat))return mat;
            var shader=Resources.Load<Shader>("BeamShared/Site");
            if(!shader)throw new InvalidDataException("Missing shader");
            mat=new Material(shader){name=id,color=tint};
            if(file!="") mat.mainTexture=Resources.Load<Texture2D>("BeamShared/"+file);
            mats.Add(id,mat); return mat;
        }

        public void Load()
        {
            Root.SetActive(false);
            var bytes=Resources.Load<TextAsset>("BeamShared/SiteMesh");
            if(!bytes)throw new InvalidDataException("Missing site");
            using(var reader=new BinaryReader(new MemoryStream(bytes.bytes)))
            {
                if(Str(reader)!="TSJY1")throw new InvalidDataException();
                Hash=Str(reader);
                int n=reader.ReadInt32();
                for(int index=0;index<n;index++)
                {
                    var parent=Group(Str(reader));
                    string id=Str(reader), tex=Str(reader);
                    var color=new Color(reader.ReadSingle(),reader.ReadSingle(),reader.ReadSingle());
                    int vertices=reader.ReadInt32(), indices=reader.ReadInt32();
                    var mesh=new Mesh {name=parent.name+"."+id};
                    var data=new float[vertices*8];
                    Buffer.BlockCopy(reader.ReadBytes(vertices*32),0,data,0,vertices*32);
                    var points=new Vector3[vertices];
                    var normals=new Vector3[vertices];
                    var uv=new Vector2[vertices];
                    for(int j=0;j<vertices;j++){
                        int k=j*8;
                        points[j]=new Vector3(data[k],data[k+1],data[k+2]);
                        normals[j]=new Vector3(data[k+3],data[k+4],data[k+5]);
                        uv[j]=new Vector2(data[k+6],data[k+7]);
                    }
                    mesh.vertices=points;
                    mesh.normals=normals;
                    mesh.uv=uv;
                    var tri=new int[indices];
                    Buffer.BlockCopy(reader.ReadBytes(indices*4),0,tri,0,indices*4);
                    if(vertices>65535)mesh.indexFormat=IndexFormat.UInt32;
                    mesh.SetIndices(tri,MeshTopology.Triangles,0,true);
                    mesh.UploadMeshData(true);
                    meshes.Add(mesh);
                    var child=new GameObject(id,typeof(MeshFilter),typeof(MeshRenderer));
                    child.transform.SetParent(parent.transform,false);
                    child.GetComponent<MeshFilter>().sharedMesh=mesh;
                    child.GetComponent<MeshRenderer>().sharedMaterial=Surface(id,color,tex);
                }
            }
            Resources.UnloadAsset(bytes);
            foreach(var name in new[]{"Liner","Support","Crown","Near","Gallery","Balcony","Overhead"}) {
                var rear=UnityEngine.Object.Instantiate(parts[name],Root.transform,false);
                rear.transform.localPosition=new Vector3(11.4f,0,0);
            }
            Surround();
            viewBounds.Include(Root);
            // Target copies use the same source mesh, with the same local origin.
            target=new Material(Resources.Load<Shader>("BeamShared/Target"));
            foreach(var go in parts.Values) go.SetActive(false);
        }

        void Surround()
        {
            var dark=Surface("Tunnel",new Color(.073f,.082f,.093f));
            var steel=Surface("EndWall",new Color(.27f,.26f,.24f));
            var yellow=Surface("RearRail",new Color(.85f,.56f,.11f));
            var enamel=Surface("WallPanels",new Color(.52f,.48f,.39f));
            var strip=Surface("ServiceLight",new Color(2f,1.94f,1.76f));
            void Box(Vector3 position,Vector3 size, Material mat) {
                var o=GameObject.CreatePrimitive(PrimitiveType.Cube);
                Release(o.GetComponent<Collider>());
                o.transform.SetParent(Root.transform,false);
                o.transform.localPosition=position; o.transform.localScale=size;
                o.GetComponent<MeshRenderer>().sharedMaterial=mat;
            }
            Box(new Vector3(-7.16f,0,0),new Vector3(.15f,13,13),dark);
            Box(new Vector3(23.15f,0,0),new Vector3(.3f,13,13),steel);
            for(int i=-4;i<=4;i++)Box(new Vector3(22.94f,0,-1.08f*i),new Vector3(.12f,10.6f,.98f),enamel);
            Box(new Vector3(22.7f,0,0),new Vector3(.34f,7.75f,4.6f),steel);
            for(int i=-11;i<=11;i++)Box(new Vector3(22.5f,.3f*i,0),new Vector3(.25f,.2f,4.2f),dark);
            for(int i=0;i<10;i++)Box(new Vector3(14.6f+.84f*i,-4.22f,0),new Vector3(.7f,.16f,3.4f),steel);
            foreach(float s in new[]{-1f,1f}) {
                Box(new Vector3(18.5f,-4.28f,s*1.75f),new Vector3(8.3f,.28f,.14f),enamel);
                Box(new Vector3(18.5f,-3.36f,s*1.75f),new Vector3(8.3f,.07f,.07f),yellow);
                for(int i=0;i<7;i++)Box(new Vector3(14.7f+i*1.32f,-3.84f,s*1.75f),new Vector3(.07f,1,.07f),yellow);
                for(int i=0;i<10;i++)Box(new Vector3(1.88f+i*2.17f,.79f,s*4.847f),new Vector3(1.42f,.098f,.034f),strip);
                Box(new Vector3(-4.4f,-.25f,s*4.6f),new Vector3(1.9f,.09f,.08f),strip);
            }
            var tube=GameObject.CreatePrimitive(PrimitiveType.Cylinder);
            Release(tube.GetComponent<Collider>());
            tube.transform.SetParent(Root.transform,false);
            tube.transform.localPosition=new Vector3(8,0,0);
            tube.transform.localRotation=Quaternion.Euler(0,0,90);
            tube.transform.localScale=new Vector3(13,16,13);
            tube.GetComponent<MeshRenderer>().sharedMaterial=dark;
        }

        GameObject Resolve(SitePart p)
        {
            if(parts.TryGetValue(p.id,out var existing))return existing;
            bool ghost=p.id=="Target";
            if(!ghost && (p.id.Length!=5 || !p.id.StartsWith("Slot") || p.id[4]<'0'||p.id[4]>'9'))throw new InvalidDataException();
            if(p.source!="SegmentA" && p.source!="SegmentBP" && p.source!="SegmentBN" &&
               p.source!="SegmentK" && !(ghost && p.source=="Clamp"))throw new InvalidDataException();
            string key=p.id+p.source;
            if(slots.TryGetValue(key,out var copy))return copy;
            copy=slots[key]=new GameObject(key);
            copy.SetActive(false);
            copy.transform.SetParent(Root.transform,false);
            void Add(string id) {
                var instance=UnityEngine.Object.Instantiate(parts[id],copy.transform,false);
                instance.transform.localPosition=Vector3.zero;
                instance.transform.localRotation=Quaternion.identity;
                instance.transform.localScale=Vector3.one;
                instance.SetActive(true);
            }
            Add(p.source);
            if(!ghost)Add("Bolts");
            else foreach(var r in copy.GetComponentsInChildren<MeshRenderer>(true))r.sharedMaterial=target;
            viewBounds.Include(copy);
            return copy;
        }

        public void Apply(SharedPose pose)
        {
            if(pose.asset!=Hash || pose.parts==null || pose.parts.Length==0 || pose.parts.Length>resolved.Length)
                throw new InvalidDataException("Site version mismatch");
            // Validate the complete snapshot before moving any visible part.
            seen.Clear();
            for(int i=0;i<pose.parts.Length;i++) {
                var p=pose.parts[i];
                if(p==null || string.IsNullOrEmpty(p.id) || !seen.Add(p.id))throw new InvalidDataException();
                p.Validate();
                resolved[i]=Resolve(p);
            }
            seen.Clear();
            for(int i=0;i<pose.parts.Length;i++) {
                var go=resolved[i];
                pose.parts[i].ApplyValidated(go.transform);
                seen.Add(go.name);
            }
            foreach(var x in parts) if(x.Value.activeSelf!=seen.Contains(x.Key))x.Value.SetActive(!x.Value.activeSelf);
            foreach(var x in slots) if(x.Value.activeSelf!=seen.Contains(x.Key))x.Value.SetActive(!x.Value.activeSelf);
        }
        static void Release(UnityEngine.Object o)
        {
            if(Application.isPlaying)UnityEngine.Object.Destroy(o);
            else UnityEngine.Object.DestroyImmediate(o);
        }
        public void Dispose()
        {
            Release(Root);
            foreach(var m in mats.Values)Release(m);
            foreach(var m in meshes)Release(m);
            if(target)Release(target);
        }
    }
}
