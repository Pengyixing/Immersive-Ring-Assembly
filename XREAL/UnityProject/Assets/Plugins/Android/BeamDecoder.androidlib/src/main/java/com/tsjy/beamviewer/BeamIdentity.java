package com.tsjy.beamviewer;

import android.content.Context;
import android.net.*;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.net.*;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import javax.net.ssl.*;

public final class BeamIdentity {
    private static final String ALIAS="tsjy.beam.shared.session";
    private static synchronized void prepare(SharedSocket peer,Context app) throws Exception {
        ConnectivityManager cm=(ConnectivityManager)app.getSystemService(Context.CONNECTIVITY_SERVICE);
        Network wifi=cm.getActiveNetwork();
        NetworkCapabilities caps=cm.getNetworkCapabilities(wifi);
        LinkProperties properties=cm.getLinkProperties(wifi);
        InetAddress address=null;
        if(caps!=null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && properties!=null)
            for(LinkAddress entry:properties.getLinkAddresses()) {
                InetAddress a=entry.getAddress();
                if(a instanceof Inet4Address && a.isSiteLocalAddress()){address=a;break;}
            }
        if(address==null){peer.failure("请连接局域网 Wi-Fi，再点重试");return;}
        KeyStore store=KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        // Keep the non-exportable key across app starts, network changes and updates.
        // An app reset or a lost key creates a different receiver that needs fresh consent.
        if(!store.isKeyEntry(ALIAS) || store.getCertificate(ALIAS)==null) {
            KeyPairGenerator generator=KeyPairGenerator.getInstance("EC","AndroidKeyStore");
            generator.initialize(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_SIGN|KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_NONE, KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_SHA384, KeyProperties.DIGEST_SHA512)
                .build());
            generator.generateKeyPair();
        }
        byte[] der=store.getCertificate(ALIAS).getEncoded();
        KeyManagerFactory factory=KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        factory.init(store,null);
        SSLContext tls=SSLContext.getInstance("TLS");
        tls.init(factory.getKeyManagers(),null,new SecureRandom());
        final InetAddress bindAddress=address;
        if(!peer.running()) return;
        BeamAnnouncement service=new BeamAnnouncement(app,cm,wifi,address,peer);
        new Thread(()->peer.serve(tls,der,bindAddress,service),"Beam viewer TLS").start();
    }

    public static SharedSocket start(Context context) {
        final SharedSocket peer=new SharedSocket();
        new Thread(()->{
            try{prepare(peer,context.getApplicationContext());}
            catch(Exception e){peer.failure("无法创建配对码，请重试");}
        },"Beam viewer identity").start();
        return peer;
    }
}
