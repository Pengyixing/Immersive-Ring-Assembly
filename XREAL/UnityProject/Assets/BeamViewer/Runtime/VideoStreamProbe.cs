using System;
using System.IO;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace BeamViewer
{
    // Receive-only protocol probe. Never joins the control channel or sends operator hello.
    // This stage validates AVCC framing; Android hardware decode/texture delivery is a separate milestone.
    public sealed class VideoStreamProbe : IDisposable
    {
        readonly CancellationTokenSource cancellation = new CancellationTokenSource();
        readonly ClientWebSocket socket = new ClientWebSocket();
        readonly int limit;
        readonly string endpoint;
        long frames, bytes;
        volatile string status = "Video probe idle";
        public string Status => status;
        public long Frames => Interlocked.Read(ref frames);
        public long Bytes => Interlocked.Read(ref bytes);
        public Action<VideoConfiguration> ConfigurationReceived;
        public Action<VideoPacket, byte[], bool> FrameReceived;

        public VideoStreamProbe(string endpoint, int limit, string token = "")
        {
            this.endpoint = endpoint; this.limit = limit;
            socket.Options.KeepAliveInterval = TimeSpan.FromSeconds(15);
            if (!string.IsNullOrEmpty(token)) socket.Options.SetRequestHeader("Authorization", "Bearer " + token);
        }

        public async Task RunAsync()
        {
            try
            {
                status = "Connecting to video channel";
                using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation.Token))
                {
                    timeout.CancelAfter(TimeSpan.FromSeconds(15));
                    await socket.ConnectAsync(new Uri(endpoint), timeout.Token);
                }
                status = "Connected; waiting for H.264 configuration";
                VideoConfiguration config = null;
                bool needKeyframe = true;
                ulong? lastSequence = null;
                byte[] chunk = new byte[32768];
                while (!cancellation.IsCancellationRequested && socket.State == WebSocketState.Open)
                {
                    using (var message = new MemoryStream())
                    {
                        WebSocketReceiveResult part;
                        WebSocketMessageType? type = null;
                        do
                        {
                            part = await socket.ReceiveAsync(new ArraySegment<byte>(chunk), cancellation.Token);
                            if (part.MessageType == WebSocketMessageType.Close) { status = "Video channel closed"; return; }
                            if (type.HasValue && type != part.MessageType) throw new InvalidDataException("Message type changed");
                            type = part.MessageType;
                            if (message.Length + part.Count > limit) throw new InvalidDataException("Video message exceeds limit");
                            message.Write(chunk, 0, part.Count);
                        } while (!part.EndOfMessage);

                        if (type == WebSocketMessageType.Text)
                        {
                            // Parsing happens here without accessing scene objects; configuration is validated before use.
                            config = TsjyVideoProtocol.ParseConfiguration(Encoding.UTF8.GetString(message.ToArray()));
                            ConfigurationReceived?.Invoke(config);
                            needKeyframe = true;
                            lastSequence = null;
                            status = "H.264 configured; waiting for keyframe (probe only)";
                            continue;
                        }
                        var packet = TsjyVideoProtocol.ParsePacket(message.ToArray(), limit);
                        if (config == null) continue;
                        if (packet.Header.width != config.width || packet.Header.height != config.height)
                            throw new InvalidDataException("Frame dimensions changed without configuration");
                        if (lastSequence.HasValue && packet.Header.sequence != lastSequence.Value + 1) needKeyframe = true;
                        lastSequence = packet.Header.sequence;
                        if (needKeyframe && !packet.Header.isKeyframe) continue;
                        // Validate the real sender's AVCC access unit before counting a usable frame.
                        var annexB = TsjyVideoProtocol.AvccToAnnexB(packet.Avcc, config.nalUnitHeaderLength);
                        FrameReceived?.Invoke(packet, annexB, needKeyframe);
                        needKeyframe = false;
                        Interlocked.Increment(ref frames);
                        Interlocked.Add(ref bytes, packet.Avcc.Length);
                        status = FrameReceived == null
                            ? "Video packets received; decoder not connected (probe only)"
                            : "Video packets receiving";
                    }
                }
            }
            catch (OperationCanceledException) { status = "Video probe stopped / connection timed out"; }
            catch (Exception ex) { status = "Video probe error: " + ex.GetType().Name; }
            finally { socket.Abort(); socket.Dispose(); }
        }

        public void Dispose()
        {
            cancellation.Cancel();
            try { socket.Abort(); } catch (ObjectDisposedException) { }
        }
    }
}
