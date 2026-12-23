package copybench;

import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/** Parsed command line. Unknown or malformed options are errors, never ignored. */
final class Options {
    static final String USAGE = """
            usage: java -jar copybench.jar <load|prewrite|direct|verify> --uri <mongodb-uri>
                     [--db copybench] [--coll items] --seed S --initial N --backlog M
                     [--insert-ratio 0.5] [--update-fields small|full]
                     [--batch 1024 (prewrite 10000)] [--concurrency 4 (direct only)] [--write-concern majority] [--journal true]
                     [--wait] [--timeout-s 600] [--poll-ms 1000] [--out result.json]""";

    private static final Set<String> VALUED = Set.of("uri", "db", "coll", "seed", "initial", "backlog",
            "insert-ratio", "update-fields", "batch", "concurrency", "write-concern", "journal", "timeout-s",
            "poll-ms", "out");
    private static final Set<String> FLAGS = Set.of("wait");
    static final Set<String> COMMANDS = Set.of("load", "prewrite", "direct", "verify");
    // Equal to Tapstate's Copy sink defaults at revision 1b8c0e08 (BatchSpec.DEFAULT_MAX_RECORDS = 1024 and
    // ParallelismRequest.Kind.SINK(4)), so the default direct run is the configuration matched to Copy CDC.
    static final int DEFAULT_BATCH = 1024;
    static final int DEFAULT_DIRECT_CONCURRENCY = 4;
    // Prewrite is untimed setup, so it is not matched to the sink; large client-level bulk writes keep it fast.
    static final int DEFAULT_PREWRITE_BATCH = 10_000;

    final String command;
    final String uri;
    final String db;
    final String coll;
    final Workload workload;
    final int batch;
    final int concurrency;
    final String writeConcern;
    final boolean journal;
    final boolean waitForMatch;
    final int timeoutSeconds;
    final int pollMillis;
    final String out;

    Options(String[] args) {
        if (args.length == 0 || !COMMANDS.contains(args[0])) {
            throw new UsageException("first argument must be one of " + COMMANDS);
        }
        command = args[0];
        Map<String, String> v = new HashMap<>();
        for (int i = 1; i < args.length; i++) {
            if (!args[i].startsWith("--")) {
                throw new UsageException("unexpected argument: " + args[i]);
            }
            String name = args[i].substring(2);
            String value;
            if (FLAGS.contains(name)) {
                value = "true";
            } else if (VALUED.contains(name)) {
                if (i + 1 >= args.length) {
                    throw new UsageException("missing value for --" + name);
                }
                value = args[++i];
            } else {
                throw new UsageException("unknown option: --" + name);
            }
            if (v.put(name, value) != null) {
                throw new UsageException("duplicate option: --" + name);
            }
        }
        uri = required(v, "uri");
        db = v.getOrDefault("db", "copybench");
        coll = v.getOrDefault("coll", "items");
        String fields = v.getOrDefault("update-fields", "small");
        if (!fields.equals("small") && !fields.equals("full")) {
            throw new UsageException("--update-fields must be small or full: " + fields);
        }
        workload = new Workload(
                parseLong(required(v, "seed"), "seed"),
                parseInt(required(v, "initial"), "initial"),
                parseInt(required(v, "backlog"), "backlog"),
                parseDouble(v.getOrDefault("insert-ratio", "0.5"), "insert-ratio"),
                Workload.UpdateFields.valueOf(fields.toUpperCase(Locale.ROOT)));
        int defaultBatch = command.equals("prewrite") ? DEFAULT_PREWRITE_BATCH : DEFAULT_BATCH;
        batch = positive(v.getOrDefault("batch", String.valueOf(defaultBatch)), "batch");
        if (v.containsKey("concurrency") && !command.equals("direct")) {
            throw new UsageException("--concurrency only applies to direct; load and prewrite keep trace order");
        }
        concurrency = command.equals("direct")
                ? positive(v.getOrDefault("concurrency", String.valueOf(DEFAULT_DIRECT_CONCURRENCY)), "concurrency")
                : 1;
        writeConcern = v.getOrDefault("write-concern", "majority");
        String j = v.getOrDefault("journal", "true");
        if (!j.equals("true") && !j.equals("false")) {
            throw new UsageException("--journal must be true or false: " + j);
        }
        journal = Boolean.parseBoolean(j);
        waitForMatch = v.containsKey("wait");
        timeoutSeconds = positive(v.getOrDefault("timeout-s", "600"), "timeout-s");
        pollMillis = positive(v.getOrDefault("poll-ms", "1000"), "poll-ms");
        out = v.get("out");
        if (waitForMatch && !command.equals("verify")) {
            throw new UsageException("--wait only applies to verify");
        }
    }

    private static String required(Map<String, String> v, String name) {
        String value = v.get(name);
        if (value == null) {
            throw new UsageException("missing required option --" + name);
        }
        return value;
    }

    private static long parseLong(String s, String name) {
        try {
            return Long.parseLong(s);
        } catch (NumberFormatException e) {
            throw new UsageException("--" + name + " must be an integer: " + s);
        }
    }

    private static int parseInt(String s, String name) {
        try {
            return Integer.parseInt(s);
        } catch (NumberFormatException e) {
            throw new UsageException("--" + name + " must be an integer: " + s);
        }
    }

    private static double parseDouble(String s, String name) {
        try {
            return Double.parseDouble(s);
        } catch (NumberFormatException e) {
            throw new UsageException("--" + name + " must be a number: " + s);
        }
    }

    private static int positive(String s, String name) {
        int n = parseInt(s, name);
        if (n <= 0) {
            throw new UsageException("--" + name + " must be positive: " + s);
        }
        return n;
    }

    static final class UsageException extends RuntimeException {
        UsageException(String message) {
            super(message);
        }
    }
}
