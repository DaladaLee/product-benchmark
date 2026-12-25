package copybench;

import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.HexFormat;
import org.bson.BsonDocument;
import org.bson.BsonInt64;
import org.bson.BsonString;

/**
 * The ordered backlog of one workload and the final collection state it implies. Op i has seq i + 1. An insert creates
 * the next document index; an update targets a uniformly chosen document that exists at that point of the trace.
 */
final class Trace {
    final Workload workload;
    private final boolean[] insert;
    private final int[] doc;
    final int inserts;
    final int updates;

    // Final state per document index: last seq, and which op last wrote note / payload (-1 = the creating write).
    private final long[] finalSeq;
    private final int[] creatorOp;
    private final int[] noteOp;
    private final int[] payloadOp;
    final long expectedSumSeq;

    private Trace(Workload w) {
        workload = w;
        int m = w.backlog();
        insert = new boolean[m];
        doc = new int[m];
        SplitMix64 rng = new SplitMix64(w.streamSeed(Workload.STREAM_TRACE));
        int existing = w.initial();
        int ins = 0;
        for (int i = 0; i < m; i++) {
            // With no documents yet an update has no target, so the op must be an insert.
            boolean isInsert = existing == 0 || rng.nextDouble() < w.insertRatio();
            insert[i] = isInsert;
            if (isInsert) {
                doc[i] = existing++;
                ins++;
            } else {
                doc[i] = rng.nextInt(existing);
            }
        }
        inserts = ins;
        updates = m - ins;

        int count = w.initial() + inserts;
        finalSeq = new long[count];
        creatorOp = new int[count];
        noteOp = new int[count];
        payloadOp = new int[count];
        Arrays.fill(creatorOp, -1);
        Arrays.fill(noteOp, -1);
        Arrays.fill(payloadOp, -1);
        boolean full = w.updateFields() == Workload.UpdateFields.FULL;
        for (int i = 0; i < m; i++) {
            int d = doc[i];
            finalSeq[d] = seq(i);
            if (insert[i]) {
                creatorOp[d] = i;
            } else {
                noteOp[d] = i;
                if (full) {
                    payloadOp[d] = i;
                }
            }
        }
        long sum = 0;
        for (long s : finalSeq) {
            sum += s;
        }
        expectedSumSeq = sum;
    }

    static Trace generate(Workload w) {
        return new Trace(w);
    }

    static long seq(int op) {
        return op + 1L;
    }

    int size() {
        return insert.length;
    }

    boolean isInsert(int op) {
        return insert[op];
    }

    /** Document index the op creates or updates. */
    int docIndex(int op) {
        return doc[op];
    }

    long key(int op) {
        return workload.key(doc[op]);
    }

    long expectedCount() {
        return finalSeq.length;
    }

    BsonDocument insertDoc(int op) {
        return Workload.document(key(op), seq(op), workload.opContent(op));
    }

    BsonDocument updateFilter(int op) {
        return new BsonDocument("_id", new BsonInt64(key(op)));
    }

    BsonDocument updateSet(int op) {
        Workload.Content c = workload.opContent(op);
        BsonDocument set = new BsonDocument("seq", new BsonInt64(seq(op))).append("note", new BsonString(c.note()));
        if (workload.updateFields() == Workload.UpdateFields.FULL) {
            set.append("payload", new BsonString(c.payload()));
        }
        return new BsonDocument("$set", set);
    }

    /** The document expected at document index d once every backlog op has been applied. */
    BsonDocument expectedDoc(int d) {
        return document(d, finalSeq[d], creatorOp[d], noteOp[d], payloadOp[d]);
    }

    /** Document d with the given seq whose fields were last written by the given ops (-1 = the creating write). */
    BsonDocument document(int d, long seq, int creator, int noteBy, int payloadBy) {
        Workload.Content created = creator < 0 ? workload.initialContent(d) : workload.opContent(creator);
        String note = noteBy < 0 ? created.note() : workload.opContent(noteBy).note();
        String payload = payloadBy < 0 ? created.payload() : workload.opContent(payloadBy).payload();
        return Workload.document(workload.key(d), seq, new Workload.Content(created.group(), note, payload));
    }

    /** SHA-256 over every op's type, key and written fields: identifies the trace independently of BSON encoding. */
    String sha256() {
        MessageDigest md;
        try {
            md = MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
        boolean full = workload.updateFields() == Workload.UpdateFields.FULL;
        ByteArrayOutputStream buf = new ByteArrayOutputStream(1024);
        DataOutputStream out = new DataOutputStream(buf);
        try {
            for (int i = 0; i < size(); i++) {
                buf.reset();
                Workload.Content c = workload.opContent(i);
                out.writeBoolean(insert[i]);
                out.writeLong(key(i));
                out.writeLong(seq(i));
                if (insert[i]) {
                    out.writeInt(c.group());
                }
                out.write(c.note().getBytes(StandardCharsets.US_ASCII));
                if (insert[i] || full) {
                    out.write(c.payload().getBytes(StandardCharsets.US_ASCII));
                }
                out.flush();
                md.update(buf.toByteArray());
            }
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        return HexFormat.of().formatHex(md.digest());
    }
}
