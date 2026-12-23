package copybench;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import org.bson.BsonDocument;
import org.bson.BsonInt32;
import org.bson.Document;

/**
 * Waits until the target mongod has executed a given number of update statements. Each poll is one serverStatus,
 * so its cost does not grow with the data. The baseline is read before the ready file is written, so the caller
 * must not let anything write to the target until that file exists.
 */
final class AwaitWrites {
    record Counters(long updateStatements, long updateCommands) {
    }

    private AwaitWrites() {
    }

    static Counters read(Target target) {
        BsonDocument s = target.client.getDatabase("admin")
                .runCommand(new BsonDocument("serverStatus", new BsonInt32(1)), BsonDocument.class);
        long statements = s.getDocument("opcounters").getNumber("update").longValue();
        long commands = s.getDocument("metrics").getDocument("commands").getDocument("update")
                .getNumber("total").longValue();
        return new Counters(statements, commands);
    }

    /**
     * Polls every pollMillis on a monotonic schedule. firstMatchEpochMs is taken when the first poll at or above the
     * threshold returns (upper bound); lastBelowEpochMs is the start of the last poll below it (lower bound). Epoch
     * values only place the interval on the timeline; the waiting itself uses System.nanoTime.
     */
    static boolean run(Options o, Target target, Document result) throws Exception {
        Counters base = read(target);
        Files.writeString(Path.of(o.readyFile), System.currentTimeMillis() + "\n", StandardCharsets.UTF_8);
        long period = o.pollMillis * 1_000_000L;
        long deadline = System.nanoTime() + o.timeoutSeconds * 1_000_000_000L;
        long next = System.nanoTime();
        int polls = 0;
        Long lastBelowEpochMs = null;
        Long firstMatchEpochMs = null;
        Counters at;
        while (true) {
            long pollStartEpochMs = System.currentTimeMillis();
            at = read(target);
            polls++;
            if (at.updateStatements() - base.updateStatements() >= o.expectUpdates) {
                firstMatchEpochMs = System.currentTimeMillis();
                break;
            }
            lastBelowEpochMs = pollStartEpochMs;
            if (System.nanoTime() > deadline) {
                break;
            }
            next += period;
            long sleep = next - System.nanoTime();
            if (sleep > 0) {
                Thread.sleep(sleep / 1_000_000, (int) (sleep % 1_000_000));
            }
        }
        result.append("expectUpdates", o.expectUpdates).append("pollMillis", o.pollMillis)
                .append("timeoutSeconds", o.timeoutSeconds)
                .append("baseline", new Document("updateStatements", base.updateStatements())
                        .append("updateCommands", base.updateCommands()))
                .append("atLastPoll", new Document("updateStatements", at.updateStatements() - base.updateStatements())
                        .append("updateCommands", at.updateCommands() - base.updateCommands()))
                .append("polls", polls).append("lastBelowEpochMs", lastBelowEpochMs)
                .append("firstMatchEpochMs", firstMatchEpochMs).append("timedOut", firstMatchEpochMs == null);
        if (firstMatchEpochMs == null) {
            System.err.println(Options.AWAIT_WRITES + " TIMED OUT after " + o.timeoutSeconds + "s: "
                    + (at.updateStatements() - base.updateStatements()) + " of " + o.expectUpdates + " update statements");
        }
        return firstMatchEpochMs != null;
    }
}
