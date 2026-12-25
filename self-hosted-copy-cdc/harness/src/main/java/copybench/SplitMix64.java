package copybench;

/**
 * SplitMix64 with its own bounded and double draws. The trace must be identical on any machine and JDK, so it never
 * depends on JDK PRNG internals (SplittableRandom's bounded draws changed implementation in JDK 17).
 */
final class SplitMix64 {
    static final long GOLDEN = 0x9E3779B97F4A7C15L;

    private long state;

    SplitMix64(long seed) {
        state = seed;
    }

    /** SplitMix64 finalizer: a bijection on 64-bit values, which is what makes generated keys unique. */
    static long mix(long z) {
        z = (z ^ (z >>> 30)) * 0xBF58476D1CE4E5B9L;
        z = (z ^ (z >>> 27)) * 0x94D049BB133111EBL;
        return z ^ (z >>> 31);
    }

    long nextLong() {
        state += GOLDEN;
        return mix(state);
    }

    /** Uniform in [0, 1) from the top 53 bits. */
    double nextDouble() {
        return (nextLong() >>> 11) * 0x1.0p-53;
    }

    /** Uniform in [0, bound) by rejection, so large bounds are not biased. */
    int nextInt(int bound) {
        if (bound <= 0) {
            throw new IllegalArgumentException("bound must be positive: " + bound);
        }
        while (true) {
            long r = nextLong() >>> 1;
            long m = r % bound;
            if (r - m + (bound - 1) >= 0) {
                return (int) m;
            }
        }
    }

    private static final char[] HEX = "0123456789abcdef".toCharArray();

    String nextHex(int chars) {
        char[] out = new char[chars];
        long bits = 0;
        for (int i = 0; i < chars; i++) {
            if ((i & 15) == 0) {
                bits = nextLong();
            }
            out[i] = HEX[(int) (bits & 15)];
            bits >>>= 4;
        }
        return new String(out);
    }
}
