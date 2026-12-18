using System;
using System.IO;
using BeamViewer;
class DecodeTest
{
    static void Main()
    {
        // PeerTest compares each received byte with the fixture. Use the actual
        // receiver's AVCC converter to prepare its contents for independent decoding.
        byte[] message=File.ReadAllBytes("from-peer");
        int i=Array.IndexOf(message,(byte)10)+1;
        if(i<2)throw new InvalidDataException();
        var payload=new byte[message.Length-i];
        Buffer.BlockCopy(message,i,payload,0,payload.Length);
        using(var output=File.Create("received.h264")){
            var headers=File.ReadAllBytes("headers");
            var annex=TsjyVideoProtocol.AvccToAnnexB(payload,4);
            output.Write(headers,0,headers.Length);
            output.Write(annex,0,annex.Length);
        }
    }
}
