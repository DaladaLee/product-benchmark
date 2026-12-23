package copybench;

import org.bson.BsonDocument;
import org.bson.BsonInt64;
import org.bson.BsonString;

/**
 * Deterministic workload parameters plus the per-document and per-operation content they imply. Content is derived
 * from an index rather than a running stream so any document can be regenerated on its own (verify samples need this
 * without materialising every payload).
 */
record Workload(long seed, int initial, int backlog, double insertRatio, UpdateFields updateFields) {

    enum UpdateFields { SMALL, FULL }

    static final int GROUPS = 1000;
    static final int NOTE_HEX = 32;
    static final int PAYLOAD_HEX = 920;

    // Distinct stream tags keep initial content, backlog content, trace decisions and verify sampling independent.
    private static final long STREAM_INITIAL = 1;
    private static final long STREAM_BACKLOG = 2;
    static final long STREAM_TRACE = 3;
    static final long STREAM_SAMPLE = 4;

    record Content(int group, String note, String payload) {
    }

    Workload {
        if (initial < 0 || backlog < 0) {
            throw new IllegalArgumentException("--initial and --backlog must be >= 0");
        }
        if ((long) initial + backlog > Integer.MAX_VALUE - 1) {
            throw new IllegalArgumentException("--initial + --backlog is too large");
        }
        if (!(insertRatio >= 0 && insertRatio <= 1)) {
            throw new IllegalArgumentException("--insert-ratio must be in [0, 1]: " + insertRatio);
        }
    }

    /** Random-looking, unique signed 64-bit key of the doc-th document ever created (initial first, then inserts). */
    long key(int doc) {
        return SplitMix64.mix(doc + seed * SplitMix64.GOLDEN);
    }

    long streamSeed(long tag) {
        return SplitMix64.mix(seed * SplitMix64.GOLDEN + tag * 0xD1B54A32D192ED03L);
    }

    Content initialContent(int doc) {
        return content(new SplitMix64(SplitMix64.mix(streamSeed(STREAM_INITIAL) + doc)));
    }

    /** Content drawn for backlog op `op`; an update uses its note (and payload for FULL) and ignores the group. */
    Content opContent(int op) {
        return content(new SplitMix64(SplitMix64.mix(streamSeed(STREAM_BACKLOG) + op)));
    }

    private static Content content(SplitMix64 rng) {
        int group = rng.nextInt(GROUPS);
        String note = rng.nextHex(NOTE_HEX);
        String payload = rng.nextHex(PAYLOAD_HEX);
        return new Content(group, note, payload);
    }

    static BsonDocument document(long key, long seq, Content c) {
        return new BsonDocument("_id", new BsonInt64(key))
                .append("seq", new BsonInt64(seq))
                .append("group", new BsonInt64(c.group()))
                .append("note", new BsonString(c.note()))
                .append("payload", new BsonString(c.payload()));
    }

    /** Initial documents start at seq 0; backlog op i writes seq i + 1, so seq only grows per key. */
    BsonDocument initialDoc(int doc) {
        return document(key(doc), 0, initialContent(doc));
    }
}
