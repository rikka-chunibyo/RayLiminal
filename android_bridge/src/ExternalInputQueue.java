package io.github.rikkachunibyo.rayliminal;

import java.util.ArrayDeque;
import java.util.Iterator;

/** Keeps mouse motion coalesced while delivering clicks and keys in order. */
final class ExternalInputQueue {
    private static final int LIMIT = 256;
    private final ArrayDeque<int[]> events = new ArrayDeque<>();

    synchronized void add(int[] event) {
        int[] last = events.peekLast();
        if (last != null && event[0] == 0 && last[0] == 0) {
            events.removeLast();
        } else if (last != null && event[0] == 2 && last[0] == 2
                && event[1] == last[1] && event[2] == last[2]
                && Integer.signum(event[4]) == Integer.signum(last[4])) {
            event[4] = Math.max(-32, Math.min(32, event[4] + events.removeLast()[4]));
        }
        if (events.size() >= LIMIT) {
            if (!discardMotion()) {
                if (event[0] == 0) return;
                events.clear();
                events.add(new int[] {4, 0, 0, 0, 0});
            }
        }
        events.add(event);
    }

    private boolean discardMotion() {
        for (Iterator<int[]> remaining = events.iterator(); remaining.hasNext();) {
            if (remaining.next()[0] == 0) {
                remaining.remove();
                return true;
            }
        }
        return false;
    }

    synchronized int[] drain() {
        int[] result = new int[events.size() * 5];
        int offset = 0;
        while (!events.isEmpty()) {
            System.arraycopy(events.remove(), 0, result, offset, 5);
            offset += 5;
        }
        return result;
    }
}
