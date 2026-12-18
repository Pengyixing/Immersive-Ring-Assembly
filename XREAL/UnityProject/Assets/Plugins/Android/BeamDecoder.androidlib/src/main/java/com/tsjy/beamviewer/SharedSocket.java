package com.tsjy.beamviewer;

import java.io.*;
import java.net.*;
import java.security.MessageDigest;
import java.util.*;
import javax.net.ssl.*;

// Single incoming stream. The only application byte ever sent is the local
// viewer's approval. No remote-control, file, URL or arbitrary command parser.
public final class SharedSocket implements AutoCloseable {
    static final int PORT=48166, MAX=8*1024*1024;
    interface Announcement {
        void start(String identity);
        void stop();
    }
    private volatile boolean visible, rebind;
    private volatile String identity="";
    public boolean advertised(){return visible;}
    void advertised(boolean value){visible=value;}
    public String deviceId(){return identity.isEmpty()?"":identity.substring(0,6);}
    boolean running(){return alive;}
    void networkChanged(){rebind=true;}
    public boolean needsRestart(){return rebind && alive;}
    private final ArrayDeque<byte[]> packets=new ArrayDeque<>();
    private int queued;
    private volatile boolean alive=true, approved=false;
    private volatile String pending="", status="准备接收", pin="", host="";
    private volatile SSLSocket peer;
    private volatile SSLServerSocket server;
    private volatile int generation;
    public String host(){return host;}
    public String code(){return pin;}
    public String status(){return status;}
    public String pending(){return pending;}
    public int generation(){return generation;}
    public synchronized void allow(String ip){
        if(alive && !pending.isEmpty() && pending.equals(ip)) {
            approved=true;
        }
    }
    public void reject(){closeSocket(peer);}
    private static void closeSocket(Socket s) { if (s!=null) try {s.close();}catch(IOException ignored){} }
    public static String fingerprint(byte[] certificate) throws Exception {
        return hex(MessageDigest.getInstance("SHA-256").digest(certificate)).substring(0,12);
    }
    static String discoveryId(byte[] certificate) throws Exception {
        MessageDigest digest=MessageDigest.getInstance("SHA-256");
        digest.update("tsjy-beam-discovery-v1:".getBytes("US-ASCII"));
        return hex(digest.digest(certificate));
    }
    private static String hex(byte[] digest) {
        StringBuilder hex=new StringBuilder();
        for(byte b:digest) hex.append(String.format(Locale.ROOT,"%02X",b&255));
        return hex.toString();
    }

    public void failure(String reason){status=reason;}
    public void serve(SSLContext context, byte[] cert, InetAddress address) {
        serve(context,cert,address,null);
    }
    public void serve(SSLContext context, byte[] cert, InetAddress address, Announcement announcement) {
        try(SSLServerSocket listener=(SSLServerSocket)context.getServerSocketFactory().createServerSocket()) {
            if(!alive) return;
            listener.setReuseAddress(true);
            listener.bind(new InetSocketAddress(address,PORT),1);
            server=listener;
            if(!alive) return;
            host=address.getHostAddress();
            pin=fingerprint(cert);
            identity=discoveryId(cert);
            if(announcement!=null) announcement.start(identity);
            while(alive) {
                status="等待 Vision Pro";
                try(SSLSocket socket=(SSLSocket)listener.accept()) {
                    peer=socket;
                    if (!alive) break;
                    InetAddress remote=socket.getInetAddress();
                    if(!remote.isSiteLocalAddress() && !remote.isLoopbackAddress())continue;
                    socket.setSoTimeout(6500);
                    socket.setTcpNoDelay(true);
                    socket.startHandshake();
                    synchronized(this) {
                        approved=false;
                        status="请确认连接";
                        pending=remote.getHostAddress();
                    }
                    // No sender data is valid before local approval. Periodic reads
                    // let a cancelled Vision Pro request disappear without waiting 35s.
                    InputStream stream=socket.getInputStream();
                    socket.setSoTimeout(250);
                    long deadline=System.nanoTime()+35_000_000_000L;
                    while(alive && !approved && !socket.isClosed() && System.nanoTime()<deadline) {
                        try {
                            stream.read();
                            throw new IOException("Closed or sent data before approval");
                        } catch(SocketTimeoutException waitForApproval) {}
                    }
                    pending="";
                    if(!approved || !alive || socket.isClosed())continue;
                    socket.getOutputStream().write(0x42);
                    socket.getOutputStream().flush();
                    // A first-time user may tap Allow here before comparing the
                    // displayed code in Vision Pro. Keep the code visible until data.
                    status="等待 Vision Pro 确认";
                    socket.setSoTimeout(45000);
                    DataInputStream in=new DataInputStream(new BufferedInputStream(stream));
                    byte[] first=read(in);
                    // A cold immersive space can stall the sender's main actor.
                    // The renderer still hides stale poses after 1.2 s. This grace
                    // period is only for a peer that already completed approval.
                    socket.setSoTimeout(30000);
                    status="已连接";
                    offer(first);
                    while(alive) offer(read(in));
                } catch(IOException ignored) {
                    if(listener.isClosed())break;
                    if(alive)System.err.println("[Beam] peer ended: "+ignored.getClass().getSimpleName());
                } finally {
                    synchronized(this) {
                        pending=""; peer=null; packets.clear(); queued=0; generation++;
                    }
                }
            }
        } catch(Exception error) { if(alive)status="接收失败，请重试"; }
        finally {
            if(announcement!=null) announcement.stop();
            host="";pin="";identity=""; if(!alive)status="已停止";
        }
    }

    static byte[] read(DataInputStream in) throws IOException {
        int kind=in.readUnsignedByte(), size=in.readInt();
        if(kind>3 || size<0 || size>MAX || (kind<3 && size>131072) ||
            ((kind==0)!=(size==0)))throw new IOException("Invalid packet header");
        byte[] data=new byte[size+1];
        data[0]=(byte)kind;
        in.readFully(data,1,size);
        return data;
    }
    private synchronized void offer(byte[] data){
        int kind=data[0];
        if(kind==0 || kind==2) {packets.clear();queued=0;}
        // Coalesce pose updates even on a busy render thread.
        if(kind==1) {
            Iterator<byte[]> it=packets.iterator();
            while(it.hasNext()){byte[] prev=it.next(); if(prev[0]==1){it.remove();queued-=prev.length;}}
        }
        while(queued+data.length>MAX*2 || packets.size()>=9) {
            byte[] drop=null;
            for(byte[] p:packets)if(p[0]==3){drop=p; break;}
            if(drop==null)return;
            packets.remove(drop);
            queued-=drop.length;
        }
        queued+=data.length; packets.addLast(data);
    }
    public synchronized byte[] poll(){
        byte[] data=packets.pollFirst(); if(data!=null)queued-=data.length;return data;
    }
    private static final byte[] EMPTY=new byte[0];
    public byte[] nextPacket(){
        byte[] bytes=poll();
        return bytes==null?EMPTY:bytes;
    }
    @Override public void close(){
        alive=false;
        synchronized(this){packets.clear();queued=0;}
        closeSocket(peer);
        SSLServerSocket listener=server;
        if(listener!=null)try{listener.close();}catch(IOException ignored){}
    }
}
