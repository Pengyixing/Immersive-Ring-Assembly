using System;
using System.IO;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using UnityEngine;

namespace BeamViewer
{
    [Serializable] public sealed class ObserverMonitoring
    {
        public string trialID, conditionName, actionName, mode;
        public bool isRecording;
    }
    [Serializable] public sealed class ObserverSnapshot
    {
        public string gatewayName, siteStatus, lockState;
        public ObserverMonitoring monitoring;
    }
    [Serializable] public sealed class ObserverMessage
    {
        public string type, message, commandID;
        public bool accepted;
        public ObserverSnapshot snapshot;
        public double gatewayReceiveTimestamp, registerWriteTimestamp, deviceFeedbackTimestamp;
    }

    // A separate read-only endpoint must forward snapshots. This class never sends hello or control commands.
    public sealed class ObserverStateClient : IDisposable
    {
        readonly ClientWebSocket socket = new ClientWebSocket();
        readonly CancellationTokenSource cancellation = new CancellationTokenSource();
        readonly string endpoint;
        public ObserverMessage Latest { get; private set; }
        public float LastReceivedAt { get; private set; } = float.NegativeInfinity;
        public string Status { get; private set; } = "Observer not connected";

        public ObserverStateClient(string endpoint, string token)
        {
            this.endpoint = endpoint;
            if (!string.IsNullOrEmpty(token)) socket.Options.SetRequestHeader("Authorization", "Bearer " + token);
            socket.Options.KeepAliveInterval = TimeSpan.FromSeconds(15);
        }

        public async Task RunAsync()
        {
            try
            {
                using (var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation.Token))
                { deadline.CancelAfter(TimeSpan.FromSeconds(15)); await socket.ConnectAsync(new Uri(endpoint), deadline.Token); }
                Status = "Observer connected";
                var buffer = new byte[8192];
                while (!cancellation.IsCancellationRequested && socket.State == WebSocketState.Open)
                {
                    using (var bytes = new MemoryStream())
                    {
                        WebSocketReceiveResult part;
                        do
                        {
                            part = await socket.ReceiveAsync(new ArraySegment<byte>(buffer), cancellation.Token);
                            if (part.MessageType == WebSocketMessageType.Close) { Status = "Observer disconnected"; return; }
                            if (part.MessageType != WebSocketMessageType.Text || bytes.Length + part.Count > 131072)
                                throw new InvalidDataException("Invalid observer message");
                            bytes.Write(buffer, 0, part.Count);
                        } while (!part.EndOfMessage);
                        var message = JsonUtility.FromJson<ObserverMessage>(Encoding.UTF8.GetString(bytes.ToArray()));
                        if (message == null || string.IsNullOrEmpty(message.type)) throw new InvalidDataException("Missing observer type");
                        Latest = message;
                        LastReceivedAt = Time.unscaledTime;
                    }
                }
            }
            catch (OperationCanceledException) { Status = "Observer stopped / connection timed out"; }
            catch (Exception ex) { Status = "Observer error: " + ex.GetType().Name; }
            finally { socket.Dispose(); }
        }
        public void Dispose()
        {
            cancellation.Cancel();
            try { socket.Abort(); } catch (ObjectDisposedException) { }
        }
    }
}
