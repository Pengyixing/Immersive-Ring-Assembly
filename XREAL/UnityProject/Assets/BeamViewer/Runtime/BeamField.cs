using System.Collections.Generic;
using UnityEngine;

namespace BeamViewer
{
    // Scale the width and height of the sampled scene at a fixed depth.
    // This is a tangent ratio, not an angle, eye-buffer size or IPD adjustment.
    public enum ViewWidth { Native, Wide, Overview }

    public static class BeamField
    {
        public const string Preference = "BeamViewer.Width.v1";
        public const string Uniform = "_BeamViewSpan";
        public static ViewWidth FromPreference(int value) => value>=0 && value<=2 ? (ViewWidth)value : ViewWidth.Wide;
        public static float Span(ViewWidth mode) => mode==ViewWidth.Wide ? 1.20f : mode==ViewWidth.Overview ? 1.40f : 1f;
        public static float HorizontalAngle(Matrix4x4 projection,float span)
        {
            // Each eye can have an asymmetric projection. Keep the principal point.
            float m=Mathf.Abs(projection.m00);
            if(!(m>.01f) || Mathf.Abs(projection.m02)>=1f || Mathf.Abs(projection.m32)<.5f)return 0;
            return Mathf.Rad2Deg*(Mathf.Atan((1+projection.m02)*span/m)+Mathf.Atan((1-projection.m02)*span/m));
        }
    }

    // The XR culler sees the native frustum before the site shaders run. Pad
    // individual bounds, including the transparent target and cloned K blocks.
    // For slope t the largest angular difference atan(s*t)-atan(t) occurs at
    // t=1/sqrt(s). A sphere with that angular radius includes the native ray.
    public sealed class BeamDrawBounds
    {
        struct Entry
        {
            public MeshRenderer renderer;
            public Bounds original;
            public Vector3 padding;
        }
        readonly List<Entry> entries=new List<Entry>();
        readonly List<MeshRenderer> scratch=new List<MeshRenderer>();
        public void Include(GameObject group)
        {
            group.GetComponentsInChildren(true,scratch);
            foreach(var r in scratch) {
                var mesh=r.GetComponent<MeshFilter>().sharedMesh;
                r.ResetLocalBounds();
                entries.Add(new Entry{renderer=r,original=mesh.bounds});
            }
            scratch.Clear();
        }

        public void Update(Vector3 eye,float span)
        {
            float slope=(span-1)/(2*Mathf.Sqrt(span));
            for(int i=0;i<entries.Count;i++) {
                var item=entries[i];
                var r=item.renderer;
                if(span<=1) {
                    if(item.padding==Vector3.zero)continue;
                    r.ResetLocalBounds();
                    item.padding=Vector3.zero;
                } else {
                    var matrix=r.localToWorldMatrix;
                    Vector3 size=matrix.lossyScale;
                    float extent=Vector3.Scale(item.original.extents,size).magnitude;
                    float distance=Vector3.Distance(eye,matrix.MultiplyPoint3x4(item.original.center));
                    // Include stereo offset and round up to avoid changing a static
                    // renderer's bounds for every tiny movement of the viewer.
                    float radius=Mathf.Ceil((distance+extent+.15f)*slope*4f)*.25f;
                    Vector3 pad=new Vector3(radius/Mathf.Max(.0001f,Mathf.Abs(size.x)),
                        radius/Mathf.Max(.0001f,Mathf.Abs(size.y)),radius/Mathf.Max(.0001f,Mathf.Abs(size.z)));
                    if(pad==item.padding)continue;
                    var bounds=item.original;
                    bounds.Expand(pad*2);
                    r.localBounds=bounds;
                    item.padding=pad;
                }
                entries[i]=item;
            }
        }
    }
}
