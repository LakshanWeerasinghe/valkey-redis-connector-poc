import ballerina/lang.runtime;
import ballerina/test;
import ballerina/uuid;
import ballerinax/redis;

// ---------------------------------------------------------------------------------------
// Command-level compatibility. Every test runs over TLS with full verification, pooled,
// i.e. the same client shape a service would use in production.
// ---------------------------------------------------------------------------------------

final redis:Client rc = check newClient(secureSocket = verifiedTls());
final string runPrefix = string `poc:test:${uuid:createType4AsString()}`;

isolated function k(string name) returns string => string `${runPrefix}:${name}`;

// Thin wrappers: Ballerina does not allow a remote action (`rc->get(...)`) directly inside
// a function argument such as `test:assertEquals(...)`. Each wrapper is one connector call.
isolated function rcGet(string key) returns string?|redis:Error {
    return rc->get(key);
}

isolated function rcSet(string key, string value) returns string|redis:Error {
    return rc->set(key, value);
}

isolated function rcSetEx(string key, string value, int seconds) returns string|redis:Error {
    return rc->setEx(key, value, seconds);
}

isolated function rcSetNxEx(string key, string value, int seconds) returns boolean|redis:Error {
    return rc->setNxEx(key, value, seconds);
}

isolated function rcTtl(string key) returns int|redis:Error {
    return rc->ttl(key);
}

isolated function rcIncrByFloat(string key, float delta) returns float|redis:Error {
    return rc->incrByFloat(key, delta);
}

isolated function rcMGetOptional(string[] keys) returns string?[]|redis:Error {
    return rc->mGetOptional(keys);
}

isolated function rcDel(string[] keys) returns int|redis:Error {
    return rc->del(keys);
}

isolated function rcKeys(string pattern) returns string[]|redis:Error {
    return rc->keys(pattern);
}

@test:AfterSuite {alwaysRun: true}
function cleanUp() returns error? {
    string[] leftovers = check rc->keys(runPrefix + ":*");
    if leftovers.length() > 0 {
        _ = check rc->del(leftovers);
    }
    check rc.close();
}

// --- GET / SET ------------------------------------------------------------------------

@test:Config {groups: ["commands"]}
function setThenGet() returns error? {
    test:assertEquals(check rcSet(k("str"), "hello"), "OK");
    test:assertEquals(check rcGet(k("str")), "hello");
}

@test:Config {groups: ["commands"]}
function getMissingKeyReturnsNil() returns error? {
    test:assertEquals(check rcGet(k("never-set")), ());
}

@test:Config {groups: ["commands"]}
function setOverwritesAndClearsTtl() returns error? {
    _ = check rcSetEx(k("overwrite"), "a", 300);
    _ = check rcSet(k("overwrite"), "b");
    test:assertEquals(check rcGet(k("overwrite")), "b");
    test:assertEquals(check rcTtl(k("overwrite")), -1, "plain SET removes an existing TTL");
}

@test:Config {groups: ["commands"]}
function decimalStringsRoundTrip() returns error? {
    // Values are stored as strings and parsed back as decimals by the caller.
    _ = check rcSet(k("dec"), "12.3450");
    string? v = check rcGet(k("dec"));
    test:assertEquals(check decimal:fromString(<string>v), 12.345d);
}

// --- TTL / SETEX ----------------------------------------------------------------------

@test:Config {groups: ["commands"]}
function setExAppliesTtl() returns error? {
    test:assertEquals(check rcSetEx(k("ttl"), "1", 600), "OK");
    int ttl = check rcTtl(k("ttl"));
    test:assertTrue(ttl > 590 && ttl <= 600, string `unexpected TTL ${ttl}`);
}

@test:Config {groups: ["commands"]}
function ttlOfMissingKeyIsMinusTwo() returns error? {
    test:assertEquals(check rcTtl(k("no-such-key")), -2);
}

@test:Config {groups: ["commands"]}
function ttlOfPersistentKeyIsMinusOne() returns error? {
    _ = check rcSet(k("persistent"), "1");
    test:assertEquals(check rcTtl(k("persistent")), -1);
}

@test:Config {groups: ["commands"]}
function setExKeyExpires() returns error? {
    _ = check rcSetEx(k("short-lived"), "1", 1);
    runtime:sleep(2.2);
    test:assertEquals(check rcGet(k("short-lived")), ());
    test:assertEquals(check rcTtl(k("short-lived")), -2);
}

@test:Config {groups: ["commands"]}
function setExWithLargeTtl() returns error? {
    // A week, plus slack: long-lived period counters.
    int week = 7 * 86400;
    _ = check rcSetEx(k("weekly"), "0", week);
    int ttl = check rcTtl(k("weekly"));
    test:assertTrue(ttl > week - 10 && ttl <= week);
}

// --- INCRBYFLOAT ----------------------------------------------------------------------

@test:Config {groups: ["commands"]}
function incrByFloatAccumulates() returns error? {
    _ = check rcSetEx(k("acc"), "1.5", 600);
    float after = check rcIncrByFloat(k("acc"), 2.25);
    test:assertEquals(after, 3.75);
    test:assertEquals(check rcGet(k("acc")), "3.75");
}

@test:Config {groups: ["commands"]}
function incrByFloatKeepsExistingTtl() returns error? {
    // Callers set the TTL once (SETEX) and then only increment, so INCRBYFLOAT must not
    // drop the expiry.
    _ = check rcSetEx(k("acc-ttl"), "1", 600);
    _ = check rcIncrByFloat(k("acc-ttl"), 0.5);
    _ = check rcIncrByFloat(k("acc-ttl"), 0.5);
    int ttl = check rcTtl(k("acc-ttl"));
    test:assertTrue(ttl > 590 && ttl <= 600, string `TTL lost after INCRBYFLOAT: ${ttl}`);
}

@test:Config {groups: ["commands"]}
function incrByFloatOnMissingKeyStartsAtZero() returns error? {
    test:assertEquals(check rcIncrByFloat(k("fresh"), 0.75), 0.75);
    test:assertEquals(check rcTtl(k("fresh")), -1, "a key created by INCRBYFLOAT has no TTL");
}

@test:Config {groups: ["commands"]}
function incrByFloatExactForBinaryFractions() returns error? {
    // Deltas that are exact in binary floating point must accumulate exactly.
    _ = check rcSet(k("exact"), "0.1");
    foreach float d in [0.5, 0.25, 0.125, 2.0, 0.0625] {
        _ = check rcIncrByFloat(k("exact"), d);
    }
    string? stored = check rcGet(k("exact"));
    test:assertEquals(stored, "3.0375");
}

// KNOWN CONNECTOR ISSUE (ballerinax/redis <= 3.5.1, not Valkey-specific):
// The native binding is `StringCommands.incrByFloat(BObject, BString, float)`, i.e. a Java
// 32-bit `float`. The 64-bit Ballerina value is narrowed before it is sent, so 0.2 goes on
// the wire as 0.20000000298023224. The server math is fine (valkey-cli INCRBYFLOAT with
// "0.2" gives "0.3"). `hIncrByFloat` uses `double` and is not affected.
// This test pins today's behaviour so it fails, and gets updated, once the connector is fixed.
@test:Config {groups: ["commands", "known-issue"]}
function incrByFloatDeltaIsNarrowedToFloat32() returns error? {
    _ = check rcSet(k("precision"), "0.1");
    _ = check rcIncrByFloat(k("precision"), 0.2);
    string? stored = check rcGet(k("precision"));
    test:assertEquals(stored, "0.30000000298023224",
            "connector no longer narrows the delta: remove this known-issue test and assert \"0.3\"");

    // Size of the drift over many small increments: 100 x 0.01 should be 1.
    _ = check rcSet(k("precision2"), "0");
    foreach int i in 1 ... 100 {
        _ = check rcIncrByFloat(k("precision2"), 0.01);
    }
    string? sum = check rcGet(k("precision2"));
    decimal drift = (check decimal:fromString(<string>sum)) - 1d;
    test:assertTrue(drift != 0d && drift.abs() < 0.000001d, string `drift ${drift}`);
}

@test:Config {groups: ["commands"]}
function incrByFloatNegativeDelta() returns error? {
    _ = check rcSet(k("neg"), "10");
    test:assertEquals(check rcIncrByFloat(k("neg"), -2.5), 7.5);
}

@test:Config {groups: ["commands"]}
function incrByFloatOnNonNumericFails() returns error? {
    _ = check rcSet(k("text"), "abc");
    float|redis:Error r = rc->incrByFloat(k("text"), 1.0);
    test:assertTrue(r is redis:Error, "INCRBYFLOAT on a non-numeric value must error");
}

// --- SET NX EX ------------------------------------------------------------------------

@test:Config {groups: ["commands"]}
function setNxExOnlySetsOnce() returns error? {
    test:assertTrue(check rcSetNxEx(k("once"), "1", 600), "first SET NX must succeed");
    test:assertFalse(check rcSetNxEx(k("once"), "2", 600), "second SET NX must be a no-op");
    test:assertEquals(check rcGet(k("once")), "1");
    int ttl = check rcTtl(k("once"));
    test:assertTrue(ttl > 590 && ttl <= 600);
}

@test:Config {groups: ["commands"]}
function setNxExWorksAgainAfterDelete() returns error? {
    test:assertTrue(check rcSetNxEx(k("rearm"), "1", 600));
    _ = check rcDel([k("rearm")]);
    test:assertTrue(check rcSetNxEx(k("rearm"), "1", 600));
}

@test:Config {groups: ["commands"]}
function setNxExIsAtomicUnderConcurrency() returns error? {
    // 25 concurrent attempts on the same key: exactly one may win.
    future<boolean|redis:Error>[] attempts = [];
    foreach int i in 0 ..< 25 {
        future<boolean|redis:Error> attempt = start rc->setNxEx(k("race"), i.toString(), 600);
        attempts.push(attempt);
    }
    int winners = 0;
    foreach var f in attempts {
        boolean won = check wait f;
        if won {
            winners += 1;
        }
    }
    test:assertEquals(winners, 1);
}

// --- MGET -----------------------------------------------------------------------------

@test:Config {groups: ["commands"]}
function mGetOptionalPreservesOrderAndMissingKeys() returns error? {
    _ = check rcSet(k("m1"), "1.25");
    _ = check rcSet(k("m3"), "3");
    string?[] values = check rcMGetOptional([k("m1"), k("m2-missing"), k("m3"), k("m4-missing")]);
    test:assertEquals(values, ["1.25", (), "3", ()]);
}

@test:Config {groups: ["commands"]}
function mGetOptionalAllMissing() returns error? {
    string?[] values = check rcMGetOptional([k("x1"), k("x2"), k("x3")]);
    test:assertEquals(values, [(), (), ()]);
}

@test:Config {groups: ["commands"]}
function mGetOptionalSixKeys() returns error? {
    string[] keys = [];
    foreach int i in 0 ..< 6 {
        keys.push(k(string `six${i}`));
        if i % 2 == 0 {
            _ = check rcSet(k(string `six${i}`), i.toString());
        }
    }
    test:assertEquals(check rcMGetOptional(keys), ["0", (), "2", (), "4", ()]);
}

// --- DEL / KEYS -----------------------------------------------------------------------

@test:Config {groups: ["commands"]}
function delReturnsNumberOfRemovedKeys() returns error? {
    _ = check rcSet(k("d1"), "1");
    _ = check rcSet(k("d2"), "1");
    test:assertEquals(check rcDel([k("d1"), k("d2"), k("d3-missing")]), 2);
    test:assertEquals(check rcMGetOptional([k("d1"), k("d2")]), [(), ()]);
}

@test:Config {groups: ["commands"]}
function delOfMissingKeyIsZero() returns error? {
    test:assertEquals(check rcDel([k("nothing-here")]), 0);
}

@test:Config {groups: ["commands"]}
function keysMatchesPattern() returns error? {
    string ns = k("ns") + ":";
    _ = check rcSet(ns + "a", "1");
    _ = check rcSet(ns + "b", "1");
    _ = check rcSet(k("other"), "1");
    string[] found = check rcKeys(ns + "*");
    test:assertEquals(found.sort(), [ns + "a", ns + "b"]);
}

@test:Config {groups: ["commands"]}
function aclKeyPatternIsEnforced() returns error? {
    // The ACL user may only touch poc:* keys. Proves the server-side ACL applies through
    // the connector (useful when a managed service scopes users by key prefix).
    string|redis:Error r = rc->set("outside:scope", "1");
    test:assertTrue(r is redis:Error, "writes outside the permitted key pattern must be denied");
}

// --- Database selection ---------------------------------------------------------------

@test:Config {groups: ["commands"]}
function databaseIndexIsolatesData() returns error? {
    redis:Client db5 = check newClient(secureSocket = verifiedTls(), database = 5);
    string key = k("db-isolation");
    _ = check db5->set(key, "in-db-5");
    string? inDb5 = check db5->get(key);
    test:assertEquals(inDb5, "in-db-5");
    test:assertEquals(check rcGet(key), (), "db 0 must not see db 5 data");
    _ = check db5->del([key]);
    check db5.close();
}

// --- Concurrency on a pooled client ---------------------------------------------------

@test:Config {groups: ["concurrency"]}
function concurrentIncrementsAreAtomic() returns error? {
    string key = k("concurrent");
    _ = check rcSetEx(key, "0", 600);
    future<float|redis:Error>[] incs = [];
    foreach int i in 0 ..< 200 {
        future<float|redis:Error> inc = start rc->incrByFloat(key, 0.5);
        incs.push(inc);
    }
    foreach var f in incs {
        _ = check wait f;
    }
    string? total = check rcGet(key);
    test:assertEquals(check decimal:fromString(<string>total), 100d);
    test:assertTrue(check rcTtl(key) > 0, "TTL must survive concurrent increments");
}

@test:Config {groups: ["concurrency"]}
function concurrentMixedReadsAndWrites() returns error? {
    string a = k("mix-a");
    string b = k("mix-b");
    _ = check rcSet(a, "1");
    _ = check rcSet(b, "2");
    future<string?[]|redis:Error>[] reads = [];
    future<float|redis:Error>[] writes = [];
    foreach int i in 0 ..< 100 {
        future<string?[]|redis:Error> read = start rc->mGetOptional([a, b, k("mix-missing")]);
        future<float|redis:Error> write = start rc->incrByFloat(a, 1.0);
        reads.push(read);
        writes.push(write);
    }
    foreach var f in reads {
        string?[] v = check wait f;
        test:assertEquals(v.length(), 3);
        test:assertEquals(v[1], "2");
        test:assertEquals(v[2], ());
    }
    foreach var f in writes {
        _ = check wait f;
    }
    test:assertEquals(check rcGet(a), "101");
}
