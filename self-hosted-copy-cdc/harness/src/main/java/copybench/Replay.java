package copybench;

import com.mongodb.MongoNamespace;
import com.mongodb.bulk.BulkWriteResult;
import com.mongodb.client.MongoCollection;
import com.mongodb.client.model.BulkWriteOptions;
import com.mongodb.client.model.UpdateOneModel;
import com.mongodb.client.model.UpdateOptions;
import com.mongodb.client.model.WriteModel;
import com.mongodb.client.model.bulk.ClientBulkWriteOptions;
import com.mongodb.client.model.bulk.ClientBulkWriteResult;
import com.mongodb.client.model.bulk.ClientNamespacedWriteModel;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicReference;
import org.bson.BsonDocument;
import org.bson.RawBsonDocument;
import org.bson.codecs.BsonDocumentCodec;

/** Applies backlog write models as ordered bulk writes and checks every acknowledgement. */
final class Replay {
    private static final BsonDocumentCodec CODEC = new BsonDocumentCodec();
    private static final UpdateOptions UPSERT = new UpdateOptions().upsert(true);
    private static final BulkWriteOptions ORDERED = new BulkWriteOptions().ordered(true);
    private static final ClientBulkWriteOptions CLIENT_ORDERED = ClientBulkWriteOptions.clientBulkWriteOptions()
            .ordered(true);

    record Batch(List<WriteModel<RawBsonDocument>> models, int inserts, int updates) {
    }

    /** Timer readings: monotonic nanos for the interval, epoch millis only to place it on a wall clock. */
    record Timing(long startEpochMs, long endEpochMs, long elapsedNanos, int requests) {
        double elapsedSeconds() {
            return elapsedNanos / 1e9;
        }
    }

    private Replay() {
    }

    static RawBsonDocument encode(BsonDocument doc) {
        return new RawBsonDocument(doc, CODEC);
    }

    /**
     * Splits the trace into per-worker batch lists. Ops are partitioned by key so every op of one key stays in trace
     * order inside a single worker; with one worker this is exactly trace order. Every op becomes the request Copy's
     * MongoDB sink sends: an upsert of {_id} with $set of the document's full after-image. The after-image is rebuilt
     * from three ints per document (which op created it and last wrote note / payload), about 12 bytes per document
     * on top of the encoded models.
     */
    static List<List<Batch>> plan(Trace trace, int batchSize, int workers) {
        List<List<WriteModel<RawBsonDocument>>> perWorker = new ArrayList<>();
        List<List<Boolean>> kinds = new ArrayList<>();
        for (int w = 0; w < workers; w++) {
            perWorker.add(new ArrayList<>());
            kinds.add(new ArrayList<>());
        }
        int docs = (int) trace.expectedCount();
        int[] creator = new int[docs];
        int[] noteBy = new int[docs];
        int[] payloadBy = new int[docs];
        Arrays.fill(creator, -1);
        Arrays.fill(noteBy, -1);
        Arrays.fill(payloadBy, -1);
        boolean full = trace.workload.updateFields() == Workload.UpdateFields.FULL;
        for (int op = 0; op < trace.size(); op++) {
            int d = trace.docIndex(op);
            if (trace.isInsert(op)) {
                creator[d] = op;
            } else {
                noteBy[d] = op;
                if (full) {
                    payloadBy[d] = op;
                }
            }
            BsonDocument after = trace.document(d, Trace.seq(op), creator[d], noteBy[d], payloadBy[d]);
            int w = (int) Long.remainderUnsigned(trace.key(op), workers);
            perWorker.get(w).add(new UpdateOneModel<>(encode(trace.updateFilter(op)),
                    encode(new BsonDocument("$set", after)), UPSERT));
            kinds.get(w).add(trace.isInsert(op));
        }
        List<List<Batch>> plan = new ArrayList<>();
        for (int w = 0; w < workers; w++) {
            List<WriteModel<RawBsonDocument>> models = perWorker.get(w);
            List<Batch> batches = new ArrayList<>();
            for (int from = 0; from < models.size(); from += batchSize) {
                int to = Math.min(from + batchSize, models.size());
                int inserts = (int) kinds.get(w).subList(from, to).stream().filter(b -> b).count();
                batches.add(new Batch(models.subList(from, to), inserts, to - from - inserts));
            }
            plan.add(batches);
        }
        return plan;
    }

    /**
     * Runs the plan with one thread per worker. The workers share the target's client pool and each pings it before
     * the start signal; the timer starts right before that signal and stops at the latest final acknowledgement
     * across workers.
     */
    static Timing run(Target target, List<List<Batch>> plan) throws InterruptedException {
        int workers = plan.size();
        CountDownLatch ready = new CountDownLatch(workers);
        CountDownLatch start = new CountDownLatch(1);
        AtomicReference<RuntimeException> warmUpFailure = new AtomicReference<>();
        ExecutorService pool = Executors.newFixedThreadPool(workers);
        try {
            List<Future<Long>> futures = new ArrayList<>();
            for (List<Batch> batches : plan) {
                futures.add(pool.submit(() -> {
                    try {
                        target.ping();
                    } catch (RuntimeException e) {
                        warmUpFailure.compareAndSet(null, e);
                        throw e;
                    } finally {
                        // Count down even on failure so the coordinator never waits forever for a dead worker.
                        ready.countDown();
                    }
                    start.await();
                    for (Batch b : batches) {
                        write(target.raw, b);
                    }
                    return System.nanoTime();
                }));
            }
            ready.await();
            // The latch publishes any warm-up failure; abort before a single write is sent.
            if (warmUpFailure.get() != null) {
                throw new IllegalStateException("worker warm-up failed: " + warmUpFailure.get(), warmUpFailure.get());
            }
            long startEpochMs = System.currentTimeMillis();
            long t0 = System.nanoTime();
            start.countDown();
            long t1 = t0;
            for (Future<Long> f : futures) {
                try {
                    t1 = Math.max(t1, f.get());
                } catch (ExecutionException e) {
                    throw new IllegalStateException("bulk write failed: " + e.getCause(), e.getCause());
                }
            }
            long elapsed = t1 - t0;
            int requests = plan.stream().mapToInt(List::size).sum();
            return new Timing(startEpochMs, startEpochMs + elapsed / 1_000_000, elapsed, requests);
        } finally {
            pool.shutdownNow();
        }
    }

    /**
     * Applies the whole trace in trace order, chunkSize ops per client-level bulk write. A collection-level ordered
     * bulk write sends one command per run of same-type ops, about two ops per command for a mixed trace, so large
     * backlogs took hours; the client-level bulkWrite command carries mixed ops in one ordered command, keeping the
     * oplog in trace order. Untimed setup, so models are built per chunk to bound memory instead of pre-encoded.
     */
    static Timing prewrite(Target target, Trace trace, int chunkSize) {
        MongoNamespace ns = target.raw.getNamespace();
        long startEpochMs = System.currentTimeMillis();
        long t0 = System.nanoTime();
        int requests = 0;
        for (int from = 0; from < trace.size(); from += chunkSize) {
            int to = Math.min(from + chunkSize, trace.size());
            List<ClientNamespacedWriteModel> models = new ArrayList<>(to - from);
            int inserts = 0;
            for (int op = from; op < to; op++) {
                if (trace.isInsert(op)) {
                    models.add(ClientNamespacedWriteModel.insertOne(ns, trace.insertDoc(op)));
                    inserts++;
                } else {
                    models.add(ClientNamespacedWriteModel.updateOne(ns, trace.updateFilter(op), trace.updateSet(op)));
                }
            }
            // The client-level bulk write takes the client's write concern, which Target sets in the client settings.
            ClientBulkWriteResult r = target.client.bulkWrite(models, CLIENT_ORDERED);
            checkResult(r.isAcknowledged(), r.getInsertedCount(), r.getMatchedCount(), r.getModifiedCount(), inserts,
                    to - from - inserts);
            requests++;
        }
        long elapsed = System.nanoTime() - t0;
        return new Timing(startEpochMs, startEpochMs + elapsed / 1_000_000, elapsed, requests);
    }

    static void write(MongoCollection<RawBsonDocument> coll, Batch b) {
        BulkWriteResult r = coll.bulkWrite(b.models(), ORDERED);
        // Load sends inserts; direct sends upserts, where a backlog insert is an upsert that creates the document.
        checkResult(r.wasAcknowledged(), r.getInsertedCount() + r.getUpserts().size(), r.getMatchedCount(), r.getModifiedCount(), b.inserts(),
                b.updates());
    }

    private static void checkResult(boolean acknowledged, long inserted, long matched, long modified, int inserts,
            int updates) {
        if (!acknowledged) {
            throw new IllegalStateException("bulk write was not acknowledged; an acknowledged write concern is required");
        }
        // Every update changes seq, so a matched-but-unmodified update means the target already had that write.
        if (inserted != inserts || matched != updates || modified != updates) {
            throw new IllegalStateException("unexpected bulk result: expected " + inserts + " inserts and " + updates
                    + " updates, got inserted " + inserted + ", matched " + matched + ", modified " + modified);
        }
    }
}
