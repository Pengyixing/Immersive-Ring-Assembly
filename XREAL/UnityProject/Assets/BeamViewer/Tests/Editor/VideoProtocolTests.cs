using System;
using System.IO;
using System.Text;
using BeamViewer;
using NUnit.Framework;

public sealed class VideoProtocolTests
{
    const string Header = "{\"type\":\"videoFrame\",\"sequence\":42,\"timestamp\":1234.5,\"width\":2048,\"height\":1024,\"codec\":\"h264\",\"isKeyframe\":true}";

    [Test]
    public void MatchesMacJsonLfAvccContract()
    {
        byte[] prefix = Encoding.UTF8.GetBytes(Header + "\n");
        byte[] nal = { 0, 0, 0, 3, 0x65, 10, 9 }; // LF in payload must not split another header.
        var bytes = new byte[prefix.Length + nal.Length];
        prefix.CopyTo(bytes, 0); nal.CopyTo(bytes, prefix.Length);
        var packet = TsjyVideoProtocol.ParsePacket(bytes, 4096);
        Assert.AreEqual(42UL, packet.Header.sequence);
        Assert.IsTrue(packet.Header.isKeyframe);
        CollectionAssert.AreEqual(nal, packet.Avcc);
    }

    [TestCase(1)] [TestCase(2)] [TestCase(3)] [TestCase(4)]
    public void ConvertsMultipleAvccNals(int lengthBytes)
    {
        using (var bytes = new MemoryStream())
        {
            foreach (var nal in new[] { new byte[] { 0x65, 1 }, new byte[] { 0x06, 2, 3 } })
            {
                for (int i = lengthBytes - 1; i >= 0; i--) bytes.WriteByte((byte)(nal.Length >> (8 * i)));
                bytes.Write(nal, 0, nal.Length);
            }
            CollectionAssert.AreEqual(new byte[] { 0,0,0,1,0x65,1,0,0,0,1,0x06,2,3 },
                TsjyVideoProtocol.AvccToAnnexB(bytes.ToArray(), lengthBytes));
        }
    }

    [Test]
    public void RejectsTruncatedAndUnsignedOverflowNalLengths()
    {
        foreach (var bytes in new[] { new byte[] { 0,0 }, new byte[] { 255,255,255,255 }, new byte[] { 0,0,0,0 } })
            Assert.Throws<InvalidDataException>(() => TsjyVideoProtocol.AvccToAnnexB(bytes, 4));
    }

    [Test]
    public void RequiresBothSpsAndPps()
    {
        var config = new VideoConfiguration { codec="h264", width=2048, height=1024,
            nalUnitHeaderLength=4, parameterSets=new[] { "ZwE=", "aAI=" } };
        Assert.DoesNotThrow(config.Validate);
        config.parameterSets = new[] { "ZwE=", "ZwI=" };
        Assert.Throws<InvalidDataException>(config.Validate);
    }

    [Test]
    public void RejectsMissingHeaderAndOversizedPacket()
    {
        Assert.Throws<InvalidDataException>(() => TsjyVideoProtocol.ParsePacket(new byte[] { 1,2,3 }, 4096));
        Assert.Throws<InvalidDataException>(() => TsjyVideoProtocol.ParsePacket(new byte[4097], 4096));
    }

    [TestCase("../movie.mp4")] [TestCase("/tmp/movie.mp4")] [TestCase("https://host/movie.mp4")]
    public void LocalVideoDoesNotEscapeMediaDirectory(string file)
    {
        var config = new ViewerConfig { mode="localVideo", videoFile=file };
        Assert.Throws<ArgumentException>(config.Validate);
    }

    [Test]
    public void RejectsUnconfirmedFisheyeProjection()
    {
        Assert.Throws<ArgumentException>(() => new ViewerConfig { projection="dual-fisheye" }.Validate());
    }

    [TestCase("wss://example.com/v1/relay/room/control/consumer")]
    [TestCase("wss://example.com/v1/relay/room/video/provider")]
    [TestCase("wss://example.com/video?token=secret")]
    public void RejectsOperatorChannelsAndCredentialsInUrl(string url)
    {
        Assert.Throws<ArgumentException>(() => new ViewerConfig {
            mode="streamProbe", videoEndpoint=url, videoToken=new string('a',43)
        }.Validate());
    }

    [Test]
    public void AcceptsAuthenticatedVideoConsumer()
    {
        Assert.DoesNotThrow(() => new ViewerConfig { mode="streamProbe",
            videoEndpoint="wss://example.com/v1/relay/demo/video/consumer",
            videoToken=new string('a',43)
        }.Validate());
    }

    [TestCase("ws://example.com/video")]
    [TestCase("ws://8.8.8.8/video")]
    public void PublicVideoRequiresEncryption(string url)
    {
        Assert.Throws<ArgumentException>(() => new ViewerConfig { mode="remoteVideo", videoEndpoint=url }.Validate());
    }

    [Test]
    public void LocalDemoCanUseUnauthenticatedLanSocket()
    {
        Assert.DoesNotThrow(() => new ViewerConfig { mode="remoteVideo", videoEndpoint="ws://192.168.1.2:8876/video",
            stateEndpoint="ws://192.168.1.2:8876/observer" }.Validate());
    }

    [TestCase("not json")]
    [TestCase("{\"mode\":\"remoteVideo\",\"videoEndpoint\":\"bad address\"}")]
    public void InvalidSettingsRemainRecoverableInCalibration(string json)
    {
        var config=ViewerConfig.ParseOrCalibration(json,out bool fallback);
        Assert.IsTrue(fallback);
        Assert.AreEqual("calibration",config.mode);
        Assert.DoesNotThrow(config.Validate);
    }
}
