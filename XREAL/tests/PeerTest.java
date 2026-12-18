package com.tsjy.beamviewer;

import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.security.KeyStore;
import java.util.Arrays;
import javax.net.ssl.*;

public class PeerTest {
    static void expect(boolean ok,String reason) { if(!ok)throw new AssertionError(reason); }
    public static void main(String[] args)throws Exception{
        for(byte[] header:new byte[][]{{0,0,0,0,1},{9,0,0,0,1},{3,-1,-1,-1,-1},{1,0,4,0,0},{2,0,0,0,0}}){
            try{SharedSocket.read(new DataInputStream(new ByteArrayInputStream(header)));throw new AssertionError("invalid frame accepted");}
            catch(EOFException e){throw new AssertionError("oversized input not rejected");}
            catch(IOException e){}
        }
        char[] password=args[1].toCharArray();
        KeyStore keys=KeyStore.getInstance("PKCS12");
        try(InputStream file=Files.newInputStream(Paths.get(args[0]))){keys.load(file,password);}
        KeyManagerFactory km=KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        km.init(keys,password);
        SSLContext ssl=SSLContext.getInstance("TLS");
        ssl.init(km.getKeyManagers(),null,null);
        byte[] cert=keys.getCertificate("beam").getEncoded();
        SharedSocket server=new SharedSocket();
        Thread worker=new Thread(()->{try { server.serve(ssl,cert,InetAddress.getByName("127.0.0.1")); }
            catch(Exception e){ throw new RuntimeException(e); }});
        worker.setDaemon(true);worker.start();
        long end=System.currentTimeMillis()+35000;
        while(server.code().isEmpty() && System.currentTimeMillis()<end)Thread.sleep(20);
        String identity=SharedSocket.discoveryId(cert);
        expect(identity.length()==64 && identity.startsWith(server.deviceId()),"incorrect ID");
        expect(SharedSocket.discoveryId("abc".getBytes("UTF-8")).equals(
            "63EDCF3598339388BED7E4593C30DFE82CCDA6522C684EDA3D51C75F34F47AD3"),"domain mismatch");
        Files.write(Paths.get("device"),identity.getBytes("UTF-8"));
        Files.write(Paths.get("pair"),server.code().getBytes("UTF-8"));
        int received=0;
        int last=-1;
        while(received<4 && System.currentTimeMillis()<end){
            if(last!=server.generation()){last=server.generation();System.out.println("peer generation "+last+" "+server.status());}
            if(!server.pending().isEmpty()){
                int generation=server.generation();
                expect(generation>=3,"bad certificate pin admitted");
                if(generation==3){Thread.sleep(10);continue;}
                if(generation==4){server.reject();Thread.sleep(20);continue;}
                server.allow(server.pending());
                if(generation==5) Files.write(Paths.get("approved"),new byte[0]);
            }
            byte[] next=server.nextPacket();
            if(next.length>0){
                if(server.generation()>=5 && server.generation()<=7){
                    expect(next[0]==0, "payload without approval");
                    String token=new String[]{"first","second","third"}[server.generation()-5];
                    Files.write(Paths.get(token),new byte[0]);
                    continue;
                }
                int kind=new int[]{1,2,3,0}[received];
                expect(next[0]==kind,"bad type or order");
                if(kind>0)expect(Arrays.equals(Arrays.copyOfRange(next,1,next.length),Files.readAllBytes(Paths.get("sample"+kind))),"bytes changed");
                if(kind==3)Files.write(Paths.get("from-peer"),Arrays.copyOfRange(next,1,next.length));
                received++;
                System.out.println("received "+kind+" / "+(next.length-1)+" bytes");
            }
            Thread.sleep(10);
        }
        server.close();
        expect(received==4,"missing packets");
        System.out.println("TLS, consent, bad pin, packet sizes and contents OK");
    }
}
