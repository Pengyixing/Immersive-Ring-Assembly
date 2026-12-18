package com.tsjy.beamviewer;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Build;
import java.net.InetAddress;

// The DNS-SD record is a locator, never a pairing code or permission to watch.
final class BeamAnnouncement implements SharedSocket.Announcement, NsdManager.RegistrationListener {
    private final NsdManager nsd;
    private final ConnectivityManager cm;
    private final Network wifi;
    private final InetAddress local;
    private final SharedSocket peer;
    private boolean requested, watching, stopped;
    private final ConnectivityManager.NetworkCallback changes = new ConnectivityManager.NetworkCallback() {
        @Override public void onLinkPropertiesChanged(Network network, LinkProperties props) {
            if(!wifi.equals(network)) return;
            for(LinkAddress link: props.getLinkAddresses()) if(local.equals(link.getAddress())) return;
            peer.networkChanged();
        }
        @Override public void onLost(Network network) {
            if(wifi.equals(network)) peer.networkChanged();
        }
    };

    BeamAnnouncement(Context app, ConnectivityManager manager, Network network, InetAddress address, SharedSocket socket) {
        nsd=app.getSystemService(NsdManager.class);
        cm=manager; wifi=network; local=address; peer=socket;
    }

    @Override public synchronized void start(String identity) {
        if(stopped) return;
        try {
            cm.registerDefaultNetworkCallback(changes);
            watching=true;
        } catch(RuntimeException ignored) { /* Retry is still available on the phone. */ }
        try {
            NsdServiceInfo info=new NsdServiceInfo();
            info.setServiceName("Beam Pro "+identity.substring(0,6));
            info.setServiceType("_tsjy-beam._tcp");
            info.setPort(SharedSocket.PORT);
            info.setAttribute("v","1");
            info.setAttribute("id",identity);
            if(Build.VERSION.SDK_INT>=33) info.setNetwork(wifi);
            requested=true;
            nsd.registerService(info,NsdManager.PROTOCOL_DNS_SD,this);
        } catch(RuntimeException unavailable) {
            requested=false;
            peer.advertised(false);
        }
    }

    @Override public synchronized void onServiceRegistered(NsdServiceInfo service) {
        if(stopped) { unregister(); return; }
        peer.advertised(true);
    }
    @Override public synchronized void onRegistrationFailed(NsdServiceInfo service,int error) {
        requested=false;
        peer.advertised(false);
    }
    @Override public synchronized void onServiceUnregistered(NsdServiceInfo service) {
        requested=false;
        peer.advertised(false);
    }
    @Override public synchronized void onUnregistrationFailed(NsdServiceInfo service,int error) {
        peer.advertised(false);
    }
    private void unregister() {
        try { nsd.unregisterService(this); } catch(RuntimeException ignored) {}
    }
    @Override public synchronized void stop() {
        if(stopped) return;
        stopped=true;
        if(watching) try { cm.unregisterNetworkCallback(changes); } catch(RuntimeException ignored) {}
        if(requested) unregister();
        peer.advertised(false);
    }
}
