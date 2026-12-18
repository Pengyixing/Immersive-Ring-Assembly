package com.tsjy.beamviewer;

import java.util.ArrayDeque;
import java.util.concurrent.TimeUnit;

/** Bounded access units with an epoch fence between reset and codec submission. */
final class DecoderPacketQueue {
    static final class Packet {
        final byte[] bytes;
        final long timestamp, generation;
        final boolean keyframe;
        Packet(byte[] bytes, long timestamp, boolean keyframe, long generation) {
            this.bytes = bytes;
            this.timestamp = timestamp;
            this.keyframe = keyframe;
            this.generation = generation;
        }
    }

    private final int capacity;
    private final ArrayDeque<Packet> packets = new ArrayDeque<>();
    private long generation;
    private boolean needKeyframe = true, closed;

    DecoderPacketQueue(int capacity) {
        if (capacity < 1) throw new IllegalArgumentException("capacity");
        this.capacity = capacity;
    }

    synchronized long generation() { return generation; }
    synchronized int size() { return packets.size(); }

    synchronized boolean offer(byte[] bytes, long timestamp, boolean keyframe, boolean discontinuity) {
        if (closed || bytes == null || bytes.length == 0 || bytes.length > 8 * 1024 * 1024) return false;
        if (discontinuity) reset();
        if (needKeyframe && !keyframe) return false;
        if (packets.size() == capacity) {
            reset();
            if (!keyframe) return false;
        }
        packets.addLast(new Packet(bytes, timestamp, keyframe, generation));
        needKeyframe = false;
        notifyAll();
        return true;
    }

    private void reset() {
        packets.clear();
        generation++;
        needKeyframe = true;
    }

    synchronized Packet poll(long timeoutMs) throws InterruptedException {
        long remaining = TimeUnit.MILLISECONDS.toNanos(timeoutMs);
        long deadline = System.nanoTime() + remaining;
        while (packets.isEmpty() && !closed && remaining > 0) {
            TimeUnit.NANOSECONDS.timedWait(this, remaining);
            remaining = deadline - System.nanoTime();
        }
        return packets.pollFirst();
    }

    synchronized boolean isCurrent(Packet packet) {
        return !closed && packet != null && packet.generation == generation;
    }

    /** Only the final queueInputBuffer call belongs in this short critical section. */
    synchronized boolean submitIfCurrent(Packet packet, Runnable submit) {
        if (!isCurrent(packet)) return false;
        submit.run();
        return true;
    }

    synchronized void close() {
        closed = true;
        packets.clear();
        notifyAll();
    }
}
