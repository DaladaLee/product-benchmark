package copybench;

import com.mongodb.ConnectionString;
import com.mongodb.MongoClientSettings;
import com.mongodb.WriteConcern;
import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoCollection;
import com.mongodb.client.MongoDatabase;
import java.util.List;
import org.bson.BsonDocument;
import org.bson.BsonInt32;
import org.bson.BsonNull;
import org.bson.BsonString;
import org.bson.RawBsonDocument;

/** One MongoDB collection reached through one client, with the configured write concern on every write. */
final class Target implements AutoCloseable {
    record Totals(long count, long sumSeq) {
    }

    final MongoClient client;
    final MongoDatabase database;
    /** Writes go through pre-encoded documents so BSON encoding stays outside the timed interval. */
    final MongoCollection<RawBsonDocument> raw;
    final MongoCollection<BsonDocument> docs;
    final List<String> hosts;

    Target(Options o) {
        ConnectionString cs = new ConnectionString(o.uri);
        hosts = cs.getHosts();
        // Set on the client, not only the database: client-level bulk writes (prewrite) use the client's write concern.
        client = MongoClients.create(MongoClientSettings.builder().applyConnectionString(cs)
                .writeConcern(writeConcern(o.writeConcern, o.journal)).build());
        database = client.getDatabase(o.db);
        raw = database.getCollection(o.coll, RawBsonDocument.class);
        docs = database.getCollection(o.coll, BsonDocument.class);
    }

    static WriteConcern writeConcern(String w, boolean journal) {
        WriteConcern wc = w.matches("\\d+") ? new WriteConcern(Integer.parseInt(w)) : new WriteConcern(w);
        return wc.withJournal(journal);
    }

    String serverVersion() {
        return database.runCommand(new BsonDocument("buildInfo", new BsonInt32(1)), BsonDocument.class)
                .getString("version").getValue();
    }

    void ping() {
        database.runCommand(new BsonDocument("ping", new BsonInt32(1)));
    }

    /** Document count and sum of seq, read in one aggregation so both describe the same moment. */
    Totals totals() {
        BsonDocument group = new BsonDocument("$group", new BsonDocument("_id", BsonNull.VALUE)
                .append("n", new BsonDocument("$sum", new BsonInt32(1)))
                .append("s", new BsonDocument("$sum", new BsonString("$seq"))));
        BsonDocument row = docs.aggregate(List.of(group)).first();
        if (row == null) {
            return new Totals(0, 0);
        }
        if (!row.get("s").isInt64() && !row.get("s").isInt32()) {
            throw new IllegalStateException("sum of seq is not an integer (overflow or non-integer seq): " + row);
        }
        return new Totals(row.getNumber("n").longValue(), row.getNumber("s").longValue());
    }

    /** Fails unless the collection holds exactly the loaded initial data and nothing from the backlog. */
    void requireInitialState(Trace trace, String command) {
        Totals t = totals();
        if (t.count() != trace.workload.initial() || t.sumSeq() != 0) {
            throw new IllegalStateException(command + " expects a freshly loaded collection with "
                    + trace.workload.initial() + " documents and sum(seq) 0, found count " + t.count()
                    + " and sum(seq) " + t.sumSeq() + "; run load first");
        }
    }

    @Override
    public void close() {
        client.close();
    }
}
