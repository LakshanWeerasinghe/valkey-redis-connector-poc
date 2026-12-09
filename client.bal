import ballerinax/redis;

// All values come from Config.toml, which ./scripts/setup.sh generates.
configurable string host = "localhost";
configurable int plainPort = 16379;
configurable int tlsPort = 16380;
configurable int mtlsPort = 16381;
configurable string username = ?;
configurable string password = ?;
configurable string caCertPath = ?;
configurable string untrustedCaCertPath = ?;
configurable string clientCertPath = ?;
configurable string clientKeyPath = ?;

# Options for building a client. Defaults match the configuration used by the service
# under evaluation: username + password auth, an explicit database index, a short connect
# timeout, TCP keep-alive and connection pooling.
public type ClientOptions record {|
    string host = host;
    int port = tlsPort;
    string username = username;
    string password = password;
    int database = 0;
    boolean pooling = true;
    redis:SecureSocket? secureSocket = ();
|};

# Server-side TLS, verifying the server certificate against our CA, including hostname.
public isolated function verifiedTls(string ca = caCertPath) returns redis:SecureSocket =>
    {cert: ca, verifyMode: redis:FULL};

# Builds a connector client the same way for every test case.
public isolated function newClient(*ClientOptions opts) returns redis:Client|redis:Error {
    redis:ConnectionConfig config = {
        connection: {
            host: opts.host,
            port: opts.port,
            username: opts.username,
            password: opts.password,
            options: {
                database: opts.database,
                connectionTimeout: 10,
                keepAlive: {idle: 60, interval: 10, count: 3}
            }
        },
        connectionPooling: opts.pooling
    };
    redis:SecureSocket? secureSocket = opts.secureSocket;
    if secureSocket is redis:SecureSocket {
        config.secureSocket = secureSocket;
    }
    return new (config);
}

# Connects and runs PING. Some failures surface at client creation, others only on the
# first command (lazy connect), so negative tests check both through this helper.
public isolated function connectAndPing(*ClientOptions opts) returns string|error {
    redis:Client c = check newClient(opts);
    string|error pong = c->ping();
    error? closed = c.close();
    if pong is error {
        return pong;
    }
    if closed is error {
        return closed;
    }
    return pong;
}
