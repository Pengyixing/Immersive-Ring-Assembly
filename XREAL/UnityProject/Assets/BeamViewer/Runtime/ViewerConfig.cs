using System;
using System.Net;
using UnityEngine;

namespace BeamViewer
{
    [Serializable]
    public sealed class ViewerConfig
    {
        public static ViewerConfig ParseOrCalibration(string text, out bool usedFallback)
        {
            try
            {
                if (string.IsNullOrEmpty(text) || text.Length > 131072) throw new ArgumentException("Invalid settings size");
                var parsed = JsonUtility.FromJson<ViewerConfig>(text);
                if (parsed == null) throw new ArgumentException("Missing settings");
                parsed.Validate(); usedFallback = false; return parsed;
            }
            catch (Exception)
            {
                usedFallback = true;
                return new ViewerConfig();
            }
        }

        // calibration, localVideo, streamProbe, remoteVideo.
        public string mode = "calibration";
        public string videoFile = "panorama.mp4";
        public string videoEndpoint = "";
        public string videoToken = "";
        public string stateEndpoint = "";
        public string stateToken = "";
        public string projection = "equirectangular";
        public float yawOffset = 0;
        public bool showStatus = true;
        public int maxPacketBytes = 8388608;

        public void Validate()
        {
            if (mode != "calibration" && mode != "localVideo" && mode != "streamProbe" && mode != "remoteVideo")
                throw new ArgumentException("Unknown viewer mode");
            if (projection != "equirectangular")
                throw new ArgumentException("Only verified equirectangular content is supported");
            if (maxPacketBytes < 1024 || maxPacketBytes > 16777216)
                throw new ArgumentException("Packet size limit must be 1 KiB–16 MiB");
            if (float.IsNaN(yawOffset) || float.IsInfinity(yawOffset))
                throw new ArgumentException("Invalid yaw offset");
            if (mode == "localVideo" && (string.IsNullOrWhiteSpace(videoFile) ||
                System.IO.Path.IsPathRooted(videoFile) || videoFile.Contains("..") ||
                videoFile.Contains(":") || videoFile.Contains("\\")))
                throw new ArgumentException("Video must be a relative file inside the app media directory");
            if ((mode == "streamProbe" || mode == "remoteVideo") && (!Uri.TryCreate(videoEndpoint, UriKind.Absolute, out var uri) ||
                (uri.Scheme != "ws" && uri.Scheme != "wss") || !string.IsNullOrEmpty(uri.UserInfo) ||
                !string.IsNullOrEmpty(uri.Query) || !string.IsNullOrEmpty(uri.Fragment)))
                throw new ArgumentException("A ws/wss video-only endpoint is required");
            if (mode == "streamProbe" || mode == "remoteVideo")
            {
                var endpoint = new Uri(videoEndpoint);
                if (endpoint.Scheme == "ws" && !IsLocalHost(endpoint.Host))
                    throw new ArgumentException("Internet video endpoints require WSS");
                if (endpoint.AbsolutePath.Contains("/control") || endpoint.AbsolutePath.EndsWith("/provider"))
                    throw new ArgumentException("Use the video consumer endpoint, not the operator channel");
                if (!string.IsNullOrEmpty(videoToken))
                {
                    if (endpoint.Scheme != "wss") throw new ArgumentException("Bearer authentication requires WSS");
                    if (videoToken.Length < 43 || videoToken.Length > 256)
                        throw new ArgumentException("Invalid relay token length");
                    foreach (char c in videoToken)
                        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                            (c >= '0' && c <= '9') || c == '-' || c == '_'))
                            throw new ArgumentException("Invalid relay token characters");
                }
                if (endpoint.AbsolutePath.Contains("/v1/relay/") && string.IsNullOrEmpty(videoToken))
                    throw new ArgumentException("The authenticated relay endpoint requires a token");
            }
            if (!string.IsNullOrEmpty(stateEndpoint))
            {
                if (!Uri.TryCreate(stateEndpoint, UriKind.Absolute, out var observer) ||
                    (observer.Scheme != "ws" && observer.Scheme != "wss") ||
                    !string.IsNullOrEmpty(observer.UserInfo) || !string.IsNullOrEmpty(observer.Query) ||
                    !string.IsNullOrEmpty(observer.Fragment) || observer.AbsolutePath.Contains("/control") ||
                    observer.AbsolutePath.EndsWith("/provider") || !observer.AbsolutePath.Contains("/observer"))
                    throw new ArgumentException("A separate observer endpoint is required");
                if (observer.Scheme == "ws" && !IsLocalHost(observer.Host))
                    throw new ArgumentException("Internet observer endpoints require WSS");
                if (!string.IsNullOrEmpty(stateToken) && (observer.Scheme != "wss" ||
                    stateToken.Contains("\r") || stateToken.Contains("\n") || stateToken.Length > 256))
                    throw new ArgumentException("Invalid observer token or unencrypted connection");
            }
        }

        static bool IsLocalHost(string host)
        {
            if (host == "localhost" || host.EndsWith(".local", StringComparison.OrdinalIgnoreCase)) return true;
            if (!IPAddress.TryParse(host.Trim('[', ']'), out var address)) return false;
            if (IPAddress.IsLoopback(address) || address.IsIPv6LinkLocal) return true;
            if (address.IsIPv4MappedToIPv6) address = address.MapToIPv4();
            byte[] bytes = address.GetAddressBytes();
            if (bytes.Length == 16) return (bytes[0] & 0xfe) == 0xfc;
            return bytes[0] == 10 || (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31)
                || (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254);
        }
    }
}
