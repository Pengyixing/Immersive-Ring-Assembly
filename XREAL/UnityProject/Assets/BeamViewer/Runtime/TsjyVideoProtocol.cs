using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using UnityEngine;

namespace BeamViewer
{
    [Serializable] public sealed class VideoConfiguration
    {
        public string codec;
        public int width, height, targetFPS, bitrate, nalUnitHeaderLength;
        public string[] parameterSets;
        public string streamName;

        public void Validate()
        {
            if (codec != "h264" || width <= 0 || height <= 0 || width > 8192 || height > 8192)
                throw new InvalidDataException("Unsupported codec or video dimensions");
            if (nalUnitHeaderLength < 1 || nalUnitHeaderLength > 4)
                throw new InvalidDataException("Invalid AVCC length field");
            if (parameterSets == null || parameterSets.Length < 2 || parameterSets.Length > 8)
                throw new InvalidDataException("H.264 parameter sets are missing");
            bool sps = false, pps = false;
            foreach (var item in parameterSets)
            {
                byte[] bytes;
                try { bytes = Convert.FromBase64String(item); }
                catch (FormatException) { throw new InvalidDataException("Invalid parameter set encoding"); }
                if (bytes.Length == 0 || bytes.Length > 65536)
                    throw new InvalidDataException("Invalid parameter set size");
                sps |= (bytes[0] & 31) == 7;
                pps |= (bytes[0] & 31) == 8;
            }
            if (!sps || !pps) throw new InvalidDataException("SPS/PPS are required");
        }
    }

    [Serializable] public sealed class VideoFrameHeader
    {
        public string type, codec;
        public ulong sequence;
        public double timestamp;
        public int width, height;
        public bool isKeyframe;
    }

    public sealed class VideoPacket
    {
        public VideoFrameHeader Header;
        public byte[] Avcc;
    }

    public static class TsjyVideoProtocol
    {
        public static VideoConfiguration ParseConfiguration(string json)
        {
            if (string.IsNullOrWhiteSpace(json) || json.Length > 131072)
                throw new InvalidDataException("Invalid configuration message size");
            var config = JsonUtility.FromJson<VideoConfiguration>(json);
            if (config == null) throw new InvalidDataException("Missing video configuration");
            config.Validate();
            return config;
        }

        // One complete binary WebSocket message: UTF-8 JSON + LF + AVCC access unit.
        public static VideoPacket ParsePacket(byte[] message, int limit)
        {
            if (message == null || message.Length > limit || message.Length < 3)
                throw new InvalidDataException("Invalid video packet size");
            int newline = Array.IndexOf(message, (byte)10, 0, Math.Min(message.Length, 4097));
            if (newline <= 0 || newline > 4096 || newline == message.Length - 1)
                throw new InvalidDataException("Missing frame header or payload");
            var header = JsonUtility.FromJson<VideoFrameHeader>(Encoding.UTF8.GetString(message, 0, newline));
            if (header == null || header.type != "videoFrame" || header.codec != "h264" ||
                header.width <= 0 || header.height <= 0 || header.width > 8192 || header.height > 8192 ||
                double.IsNaN(header.timestamp) || double.IsInfinity(header.timestamp))
                throw new InvalidDataException("Unsupported video frame header");
            byte[] payload = new byte[message.Length - newline - 1];
            Buffer.BlockCopy(message, newline + 1, payload, 0, payload.Length);
            return new VideoPacket { Header = header, Avcc = payload };
        }

        public static byte[] AvccToAnnexB(byte[] avcc, int lengthBytes)
        {
            if (avcc == null || avcc.Length == 0 || lengthBytes < 1 || lengthBytes > 4)
                throw new InvalidDataException("Invalid AVCC input");
            using (var output = new MemoryStream())
            {
                int offset = 0, count = 0;
                while (offset < avcc.Length)
                {
                    if (avcc.Length - offset < lengthBytes) throw new InvalidDataException("Truncated NAL length");
                    uint size = 0;
                    for (int i = 0; i < lengthBytes; i++) size = (size << 8) | avcc[offset++];
                    if (size == 0 || size > avcc.Length - offset || ++count > 4096)
                        throw new InvalidDataException("Invalid NAL size/count");
                    output.Write(new byte[] { 0, 0, 0, 1 }, 0, 4);
                    output.Write(avcc, offset, (int)size);
                    offset += (int)size;
                }
                return output.ToArray();
            }
        }
    }
}
