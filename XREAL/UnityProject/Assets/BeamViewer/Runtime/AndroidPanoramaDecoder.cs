using System;
using System.Runtime.InteropServices;
using UnityEngine;

namespace BeamViewer
{
    public sealed class AndroidPanoramaDecoder : IDisposable
    {
        readonly int width, height;
        public Texture2D Texture { get; private set; }
        public string Status { get; private set; } = "Decoder not initialized";
        public long RenderedFrames { get; private set; }
#if UNITY_ANDROID && !UNITY_EDITOR
        [DllImport("beamdecoder")] static extern IntPtr GetBeamRenderEventFunc();
        [DllImport("beamdecoder")] static extern int GetBeamTextureId(int handle);
        [DllImport("beamdecoder")] static extern int GetBeamDecoderError(int handle);
        AndroidJavaObject bridge;
        int handle;
        IntPtr renderEvent;
        double firstTimestamp = double.NaN;
        float nextStatusRead;
#endif
        public AndroidPanoramaDecoder(VideoConfiguration config)
        {
            width = config.width; height = config.height;
#if UNITY_ANDROID && !UNITY_EDITOR
            byte[] sps = null, pps = null;
            foreach (var encoded in config.parameterSets)
            {
                var nal = Convert.FromBase64String(encoded);
                if ((nal[0] & 31) == 7) sps = AnnexB(nal);
                if ((nal[0] & 31) == 8) pps = AnnexB(nal);
            }
            if (sps == null || pps == null) throw new ArgumentException("SPS/PPS missing");
            bridge = new AndroidJavaObject("com.tsjy.beamviewer.DecoderBridge", width, height, JavaBytes(sps), JavaBytes(pps));
            handle = bridge.Call<int>("getHandle");
            if (handle <= 0) throw new InvalidOperationException("Cannot register decoder surface");
            renderEvent = GetBeamRenderEventFunc();
            GL.IssuePluginEvent(renderEvent, handle << 2);
            Status = "Preparing hardware decoder";
#else
            Status = "Live decoding requires Android device";
#endif
        }

        static byte[] AnnexB(byte[] nal)
        {
            var result = new byte[nal.Length + 4];
            result[3] = 1; Buffer.BlockCopy(nal, 0, result, 4, nal.Length);
            return result;
        }

        // Java bytes are signed. Preserve all bit patterns without Unity's obsolete
        // byte[] JNI conversion, which otherwise logs twice for every video packet.
        static sbyte[] JavaBytes(byte[] bytes)
        {
            var signed = new sbyte[bytes.Length];
            Buffer.BlockCopy(bytes, 0, signed, 0, bytes.Length);
            return signed;
        }

        public void Feed(VideoPacket packet, byte[] annexB, bool discontinuity)
        {
#if UNITY_ANDROID && !UNITY_EDITOR
            if (bridge == null) return;
            if (double.IsNaN(firstTimestamp)) firstTimestamp = packet.Header.timestamp;
            long timestamp = Math.Max(0, (long)((packet.Header.timestamp - firstTimestamp) * 1000000));
            bridge.Call("enqueue", JavaBytes(annexB), timestamp, packet.Header.isKeyframe, discontinuity);
#endif
        }

        // Called once at the end of each Unity frame, before the next frame samples the texture.
        public void Tick()
        {
#if UNITY_ANDROID && !UNITY_EDITOR
            if (bridge == null) return;
            if (GetBeamDecoderError(handle) != 0) { Status = "Video texture bridge failed"; return; }
            if (!Texture)
            {
                int texture = GetBeamTextureId(handle);
                if (texture == 0) return;
                Texture = Texture2D.CreateExternalTexture(width, height, TextureFormat.RGBA32,
                    false, true, new IntPtr(texture));
                Texture.wrapModeU = TextureWrapMode.Repeat;
                Texture.wrapModeV = TextureWrapMode.Clamp;
            }
            GL.IssuePluginEvent(renderEvent, (handle << 2) | 1);
            if (Time.unscaledTime >= nextStatusRead)
            {
                nextStatusRead = Time.unscaledTime + .25f;
                Status = bridge.Call<string>("getStatus");
                RenderedFrames = bridge.Call<long>("getRenderedFrames");
            }
#endif
        }

        public void Dispose()
        {
#if UNITY_ANDROID && !UNITY_EDITOR
            var old = bridge;
            bridge = null;
            try { old?.Call("stop"); }
            finally
            {
                try { if (old != null && handle > 0) GL.IssuePluginEvent(renderEvent, (handle << 2) | 2); }
                finally
                {
                    old?.Dispose();
                    if (Texture) { UnityEngine.Object.Destroy(Texture); Texture = null; }
                }
            }
#endif
        }
    }
}
