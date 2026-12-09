import ballerina/io;
import ballerina/uuid;
import ballerinax/redis;

# Smoke run: connects to the TLS instance with full certificate verification and walks
# through the command set that the test suite covers in depth. `bal test` is the real
# verification; this is a quick, human-readable check.
public function main() returns error? {
    redis:Client c = check newClient(secureSocket = verifiedTls());
    string prefix = string `poc:smoke:${uuid:createType4AsString()}`;
    string counter = prefix + ":counter";
    string flag = prefix + ":flag";
    string missing = prefix + ":missing";

    string pong = check c->ping();
    io:println("PING          -> ", pong);
    string setEx = check c->setEx(counter, "1.5", 120);
    io:println("SETEX         -> ", setEx);
    float incr = check c->incrByFloat(counter, 2.25);
    io:println("INCRBYFLOAT   -> ", incr);
    int ttl = check c->ttl(counter);
    io:println("TTL           -> ", ttl);
    boolean first = check c->setNxEx(flag, "1", 120);
    io:println("SET NX EX #1  -> ", first);
    boolean second = check c->setNxEx(flag, "1", 120);
    io:println("SET NX EX #2  -> ", second);
    string?[] values = check c->mGetOptional([counter, missing, flag]);
    io:println("MGET          -> ", values);
    string[] keys = check c->keys(prefix + ":*");
    io:println("KEYS          -> ", keys);
    int deleted = check c->del([counter, flag]);
    io:println("DEL           -> ", deleted);
    string? gone = check c->get(counter);
    io:println("GET (deleted) -> ", gone);
    check c.close();
    io:println("Smoke run OK against ", host, ":", tlsPort, " (TLS, verifyMode FULL)");
}
