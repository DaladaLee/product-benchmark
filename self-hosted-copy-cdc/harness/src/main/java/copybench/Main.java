package copybench;

import com.mongodb.client.model.InsertOneModel;
import com.mongodb.client.model.WriteModel;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.logging.Level;
import java.util.logging.Logger;
import org.bson.Document;
import org.bson.RawBsonDocument;
import org.bson.json.JsonMode;
import org.bson.json.JsonWriterSettings;

/** Entry point: load, prewrite, direct, verify and await-writes for the Copy CDC benchmark. Exit 0 pass, 1 failure, 2 usage. */
public final class Main {
    private Main() {
    }

    public static void main(String[] args) {
        // Without SLF4J the driver logs nothing and only warns about that once through java.util.logging; silence
        // that notice so stderr carries real errors only. Driver failures still surface as exceptions.
        Logger.getLogger("org.mongodb.driver").setLevel(Level.SEVERE);
        Options o;
        try {
            o = new Options(args);
        } catch (Options.UsageException | IllegalArgumentException e) {
            System.err.println("error: " + e.getMessage());
            System.err.println(Options.USAGE);
            System.exit(2);
            return;
        }
        try {
            System.exit(run(o) ? 0 : 1);
        } catch (Exception e) {
            System.err.println(o.command + " FAILED: " + e);
            e.printStackTrace(System.err);
            System.exit(1);
        }
    }

    static boolean run(Options o) throws Exception {
        if (o.command.equals(Options.AWAIT_WRITES)) {
            try (Target target = new Target(o)) {
                Document result = new Document("command", o.command).append("hosts", target.hosts);
                boolean passed = AwaitWrites.run(o, target, result);
                write(o, result.append("passed", passed));
                System.out.println(o.command + " " + (passed ? "PASS" : "FAIL") + " expectUpdates=" + o.expectUpdates
                        + " polls=" + result.get("polls") + " firstMatchEpochMs=" + result.get("firstMatchEpochMs"));
                return passed;
            }
        }
        Workload w = o.workload;
        Trace trace = Trace.generate(w);
        try (Target target = new Target(o)) {
            Document result = new Document("command", o.command)
                    .append("db", o.db)
                    .append("coll", o.coll)
                    .append("hosts", target.hosts)
                    .append("seed", w.seed())
                    .append("initial", w.initial())
                    .append("backlog", w.backlog())
                    .append("insertRatio", w.insertRatio())
                    .append("updateFields", w.updateFields().name().toLowerCase(Locale.ROOT))
                    .append("batch", o.batch)
                    .append("concurrency", o.concurrency)
                    .append("writeConcern", new Document("w", o.writeConcern).append("j", o.journal))
                    .append("ops", new Document("inserts", trace.inserts).append("updates", trace.updates)
                            .append("total", trace.size()))
                    .append("traceSha256", trace.sha256())
                    .append("expected", new Document("count", trace.expectedCount())
                            .append("sumSeq", trace.expectedSumSeq))
                    .append("serverVersion", target.serverVersion())
                    .append("javaVersion", System.getProperty("java.version"));
            boolean passed;
            String extra;
            switch (o.command) {
                case "load" -> {
                    timed(result, load(target, w, o.batch));
                    passed = true;
                    extra = "docs=" + w.initial();
                }
                case "prewrite" -> {
                    target.requireInitialState(trace, "prewrite");
                    Replay.Timing t = Replay.prewrite(target, trace, o.batch);
                    timed(result, t);
                    result.append("requests", t.requests());
                    passed = true;
                    extra = "ops=" + trace.size();
                }
                case "direct" -> {
                    target.requireInitialState(trace, "direct");
                    // All write models are built and BSON-encoded before the timer starts.
                    List<List<Replay.Batch>> plan = Replay.plan(trace, o.batch, o.concurrency);
                    Replay.Timing t = Replay.run(target, plan);
                    timed(result, t);
                    double rate = trace.size() / t.elapsedSeconds();
                    result.append("requests", t.requests()).append("opsPerSecond", rate);
                    passed = true;
                    extra = String.format(Locale.ROOT, "ops=%d opsPerSecond=%.0f", trace.size(), rate);
                }
                case "verify" -> {
                    long start = System.currentTimeMillis();
                    passed = Verify.run(target, trace, result);
                    long end = System.currentTimeMillis();
                    result.append("startEpochMs", start).append("endEpochMs", end)
                            .append("elapsedSeconds", (end - start) / 1000.0);
                    Document observed = (Document) result.get("observed");
                    Document sample = (Document) result.get("sample");
                    extra = "count=" + observed.get("count") + "/" + trace.expectedCount()
                            + " sumSeq=" + observed.get("sumSeq") + "/" + trace.expectedSumSeq
                            + " sampleBad=" + sample.get("bad") + "/" + sample.get("checked");
                    if (!passed) {
                        for (Object ex : (List<?>) sample.get("examples")) {
                            System.err.println("mismatch: " + ex);
                        }
                    }
                }
                default -> throw new IllegalStateException("unreachable command " + o.command);
            }
            write(o, result.append("passed", passed));
            System.out.printf(Locale.ROOT, "%s %s %s elapsed=%.3fs seed=%d initial=%d backlog=%d batch=%d "
                            + "concurrency=%d w=%s j=%s trace=%s%n", o.command, passed ? "PASS" : "FAIL", extra,
                    result.getDouble("elapsedSeconds"), w.seed(), w.initial(), w.backlog(), o.batch,
                    o.concurrency, o.writeConcern, o.journal, result.getString("traceSha256").substring(0, 12));
            return passed;
        }
    }

    private static void write(Options o, Document result) throws IOException {
        if (o.out != null) {
            String json = result.toJson(JsonWriterSettings.builder().outputMode(JsonMode.RELAXED).indent(true).build());
            Files.writeString(Path.of(o.out), json + "\n", StandardCharsets.UTF_8);
        }
    }

    private static void timed(Document result, Replay.Timing t) {
        result.append("startEpochMs", t.startEpochMs()).append("endEpochMs", t.endEpochMs())
                .append("elapsedSeconds", t.elapsedSeconds());
    }

    /** Drops the collection and bulk-inserts the initial documents, generated batch by batch to bound memory. */
    static Replay.Timing load(Target target, Workload w, int batchSize) {
        long startEpochMs = System.currentTimeMillis();
        long t0 = System.nanoTime();
        target.raw.drop();
        int requests = 0;
        for (int from = 0; from < w.initial(); from += batchSize) {
            int to = Math.min(from + batchSize, w.initial());
            List<WriteModel<RawBsonDocument>> models = new ArrayList<>(to - from);
            for (int d = from; d < to; d++) {
                models.add(new InsertOneModel<>(Replay.encode(w.initialDoc(d))));
            }
            Replay.write(target.raw, new Replay.Batch(models, models.size(), 0));
            requests++;
        }
        long elapsed = System.nanoTime() - t0;
        return new Replay.Timing(startEpochMs, startEpochMs + elapsed / 1_000_000, elapsed, requests);
    }
}
