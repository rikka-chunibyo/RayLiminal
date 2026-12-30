package io.github.rikkachunibyo.rayliminal;

import java.util.Arrays;

public final class ExternalInputQueueTest {
    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }

    public static void main(String[] args) {
        ExternalInputQueue queue = new ExternalInputQueue();
        for (int x = 0; x < 1000; x++) queue.add(new int[] {0, x, 0, 0, 0});
        queue.add(new int[] {1, 999, 0, 1, 1});
        queue.add(new int[] {1, 999, 0, 1, 0});
        queue.add(new int[] {3, 31, 0, 4096, 0});
        for (int step = 0; step < 3; step++) queue.add(new int[] {2, 999, 0, 0, -1});
        check(Arrays.equals(queue.drain(), new int[] {
            0, 999, 0, 0, 0,
            1, 999, 0, 1, 1,
            1, 999, 0, 1, 0,
            3, 31, 0, 4096, 0,
            2, 999, 0, 0, -3
        }));

        queue.add(new int[] {1, 0, 0, 1, 1});
        for (int x = 0; x < 127; x++) {
            queue.add(new int[] {0, x, 0, 0, 0});
            queue.add(new int[] {2, x, 0, 0, 1});
        }
        queue.add(new int[] {0, 999, 0, 0, 0});
        queue.add(new int[] {1, 999, 0, 1, 0});
        int[] drained = queue.drain();
        check(drained.length == 256 * 5);
        check(drained[0] == 1 && drained[4] == 1);
        check(drained[drained.length - 5] == 1 && drained[drained.length - 1] == 0);
        check(queue.drain().length == 0);
        System.out.println("Android mouse queue: passed");
    }
}
