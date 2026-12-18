package com.tsjy.beamviewer;

import android.graphics.SurfaceTexture;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Handler;
import android.os.Looper;
import android.view.Surface;
import java.nio.ByteBuffer;
import java.util.concurrent.atomic.AtomicBoolean;

/** One bounded decoder session. GL ownership stays on Unity's rendering thread. */
public final class DecoderBridge {
    static { System.loadLibrary("beamdecoder"); }
    private static native int nativeRegister(DecoderBridge bridge, int width, int height);
    private final int width, height, handle;
    private final byte[] sps, pps;
    private final DecoderPacketQueue pending = new DecoderPacketQueue(4);
    private final AtomicBoolean frameAvailable = new AtomicBoolean();
    private volatile boolean running = true;
    private volatile String status = "Waiting for render surface";
    private volatile long renderedFrames;
    private SurfaceTexture surfaceTexture;
    private Surface surface;
    private Thread thread;

    public DecoderBridge(int width, int height, byte[] sps, byte[] pps) {
        this.width = width; this.height = height;
        this.sps = sps.clone(); this.pps = pps.clone();
        handle = nativeRegister(this, width, height);
    }
    public int getHandle() { return handle; }
    public String getStatus() { return status; }
    public long getRenderedFrames() { return renderedFrames; }

    // Called by the native render event, on a thread with a current OpenGL context.
    public void onTextureCreated(int externalTexture) {
        if (!running) return;
        surfaceTexture = new SurfaceTexture(externalTexture);
        surfaceTexture.setDefaultBufferSize(width, height);
        surfaceTexture.setOnFrameAvailableListener(ignored -> frameAvailable.set(true),
                new Handler(Looper.getMainLooper()));
        surface = new Surface(surfaceTexture);
        thread = new Thread(this::decode, "Beam H264 decoder");
        thread.start();
    }

    public void enqueue(byte[] accessUnit, long timestampUs, boolean keyframe, boolean discontinuity) {
        if (running) pending.offer(accessUnit, timestampUs, keyframe, discontinuity);
    }

    private void decode() {
        MediaCodec codec = null;
        try {
            MediaFormat format = MediaFormat.createVideoFormat("video/avc", width, height);
            format.setByteBuffer("csd-0", ByteBuffer.wrap(sps));
            format.setByteBuffer("csd-1", ByteBuffer.wrap(pps));
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 8*1024*1024);
            // The hint is ignored by codecs that do not support low-latency operation.
            format.setInteger("low-latency", 1);
            codec = MediaCodec.createDecoderByType("video/avc");
            codec.configure(format, surface, null, 0);
            codec.start();
            status = "Decoder ready; waiting for keyframe";
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            DecoderPacketQueue.Packet packet = null;
            long codecGeneration = pending.generation();
            while (running) {
                long generation = pending.generation();
                if (codecGeneration != generation) {
                    // Only this thread touches MediaCodec. Reset may advance again
                    // during flush; the next iteration will observe that new epoch.
                    codec.flush();
                    codecGeneration = generation;
                    frameAvailable.set(false);
                    // A recovery IDR may already have been polled while reset woke
                    // the consumer. Keep it if it belongs to the flushed epoch.
                    if (packet != null && packet.generation != generation) packet = null;
                    continue;
                }
                int output;
                while ((output = codec.dequeueOutputBuffer(info, 0)) >= 0) {
                    codec.releaseOutputBuffer(output, info.size != 0);
                    status = "Live panorama decoding";
                }
                if (packet == null) packet = pending.poll(10);
                if (packet == null) continue;
                if (!pending.isCurrent(packet)) { packet = null; continue; }
                if (packet.generation != codecGeneration) continue;
                // Never hold the producer/reset lock across dequeue or byte copies.
                int input = codec.dequeueInputBuffer(2000);
                if (input >= 0) {
                    ByteBuffer buffer = codec.getInputBuffer(input);
                    int prefix = packet.keyframe ? sps.length + pps.length : 0;
                    if (buffer == null || packet.bytes.length + prefix > buffer.capacity())
                        throw new IllegalStateException("Access unit exceeds decoder input capacity");
                    buffer.clear();
                    // Resubmit parameter sets on IDR, including after a flush or overflow recovery.
                    if (packet.keyframe) { buffer.put(sps); buffer.put(pps); }
                    buffer.put(packet.bytes);
                    final MediaCodec activeCodec = codec;
                    final DecoderPacketQueue.Packet selected = packet;
                    final int size = packet.bytes.length + prefix;
                    // A reset between dequeue and submission invalidates this AU.
                    // The next loop flushes that input slot and submits the new IDR.
                    pending.submitIfCurrent(selected, () -> activeCodec.queueInputBuffer(
                            input, 0, size, selected.timestamp, 0));
                    packet = null;
                }
            }
        } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
        } catch (Exception error) {
            status = "Decoder error: " + error.getClass().getSimpleName();
        } finally {
            running = false;
            pending.close();
            if (codec != null) {
                try { codec.stop(); } catch (Exception ignored) { }
                codec.release();
            }
        }
    }

    // Native calls this only on Unity's render thread, including getTransformMatrix.
    public boolean updateFrame(float[] matrix) {
        if (surfaceTexture == null || !frameAvailable.getAndSet(false)) return false;
        try {
            surfaceTexture.updateTexImage();
            surfaceTexture.getTransformMatrix(matrix);
            renderedFrames++;
            return true;
        } catch (RuntimeException error) {
            status = "Surface error: " + error.getClass().getSimpleName();
            return false;
        }
    }

    public void stop() {
        running = false;
        pending.close();
        if (thread != null) {
            thread.interrupt();
            try { thread.join(1500); } catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
        }
    }

    // Called on the render thread after stop(), before deleting GL objects.
    public void releaseSurface() {
        if (surface != null) { surface.release(); surface = null; }
        if (surfaceTexture != null) {
            surfaceTexture.setOnFrameAvailableListener(null);
            surfaceTexture.release(); surfaceTexture = null;
        }
    }
}
