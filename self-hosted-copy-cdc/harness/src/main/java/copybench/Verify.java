package copybench;

import com.mongodb.client.model.Filters;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.bson.BsonDocument;
import org.bson.BsonInt64;
import org.bson.BsonValue;
import org.bson.Document;

/** Compares a collection with the final state the trace implies. */
final class Verify {
    static final int SAMPLE = 1000;
    private static final int MAX_EXAMPLES = 5;

    record SampleResult(int checked, int bad, List<String> examples) {
    }

    private Verify() {
    }

    /** Deterministic sample of document indexes, all of them when the collection is small. */
    static List<Integer> sampleIndexes(Trace trace) {
        int count = (int) trace.expectedCount();
        List<Integer> out = new ArrayList<>();
        if (count <= SAMPLE) {
            for (int d = 0; d < count; d++) {
                out.add(d);
            }
            return out;
        }
        SplitMix64 rng = new SplitMix64(trace.workload.streamSeed(Workload.STREAM_SAMPLE));
        Set<Integer> picked = new LinkedHashSet<>();
        while (picked.size() < SAMPLE) {
            picked.add(rng.nextInt(count));
        }
        out.addAll(picked);
        return out;
    }

    /** Field-by-field (and type-strict) comparison of sampled documents, including unexpected extra fields. */
    static SampleResult checkSample(Target target, Trace trace) {
        List<Integer> indexes = sampleIndexes(trace);
        List<BsonValue> keys = new ArrayList<>();
        for (int d : indexes) {
            keys.add(new BsonInt64(trace.workload.key(d)));
        }
        Map<BsonValue, BsonDocument> actual = new HashMap<>();
        for (BsonDocument doc : target.docs.find(Filters.in("_id", keys))) {
            actual.put(doc.get("_id"), doc);
        }
        int bad = 0;
        List<String> examples = new ArrayList<>();
        for (int d : indexes) {
            BsonDocument expected = trace.expectedDoc(d);
            String problem = diff(expected, actual.get(expected.get("_id")));
            if (problem != null) {
                bad++;
                if (examples.size() < MAX_EXAMPLES) {
                    examples.add("_id " + expected.getInt64("_id").getValue() + ": " + problem);
                }
            }
        }
        return new SampleResult(indexes.size(), bad, examples);
    }

    static String diff(BsonDocument expected, BsonDocument actual) {
        if (actual == null) {
            return "missing";
        }
        for (Map.Entry<String, BsonValue> e : expected.entrySet()) {
            BsonValue got = actual.get(e.getKey());
            if (!e.getValue().equals(got)) {
                return "field " + e.getKey() + " expected " + brief(e.getValue()) + " got " + brief(got);
            }
        }
        for (String name : actual.keySet()) {
            if (!expected.containsKey(name)) {
                return "unexpected field " + name;
            }
        }
        return null;
    }

    private static String brief(BsonValue v) {
        if (v == null) {
            return "<absent>";
        }
        String s = v.getBsonType() + " " + (v.isString() ? v.asString().getValue() : v.toString());
        return s.length() > 60 ? s.substring(0, 60) + "..." : s;
    }

    /** One comparison of count, sum(seq) and the sample. Scans the collection, so it never runs inside a timed phase. */
    static boolean run(Target target, Trace trace, Document result) {
        Target.Totals totals = target.totals();
        boolean totalsOk = totals.count() == trace.expectedCount() && totals.sumSeq() == trace.expectedSumSeq;
        SampleResult sample = checkSample(target, trace);
        result.append("observed", new Document("count", totals.count()).append("sumSeq", totals.sumSeq()))
                .append("sample", new Document("checked", sample.checked()).append("bad", sample.bad())
                        .append("examples", sample.examples()));
        return totalsOk && sample.bad() == 0;
    }
}
