import ballerina/io;
import ballerina/test;
import ballerinax/redis;

// ---------------------------------------------------------------------------------------
// Connection, authentication and TLS behaviour.
// Positive cases must connect and PING; negative cases must FAIL to connect. A negative
// case that succeeds means the connector is silently weaker than configured.
// ---------------------------------------------------------------------------------------

@test:Config {groups: ["connection"]}
function plainConnectionWithAclUser() returns error? {
    test:assertEquals(check connectAndPing(port = plainPort), "PONG");
}

@test:Config {groups: ["connection"]}
function plainConnectionWithoutPooling() returns error? {
    test:assertEquals(check connectAndPing(port = plainPort, pooling = false), "PONG");
}

@test:Config {groups: ["connection"]}
function wrongPasswordIsRejected() {
    string|error result = connectAndPing(port = plainPort, password = "not-the-password");
    expectFailure(result, "authentication with a wrong password must fail");
}

@test:Config {groups: ["connection"]}
function defaultUserIsDisabled() {
    // The ACL disables the default user, so an unknown user must be rejected.
    string|error result = connectAndPing(port = plainPort, username = "default");
    expectFailure(result, "the disabled default user must not authenticate");
}

@test:Config {groups: ["tls"]}
function tlsWithCaCertAndFullVerification() returns error? {
    // Production-like: server cert verified against the CA, hostname checked.
    test:assertEquals(check connectAndPing(secureSocket = verifiedTls()), "PONG");
}

@test:Config {groups: ["tls"]}
function tlsWithCaCertWithoutPooling() returns error? {
    test:assertEquals(check connectAndPing(secureSocket = verifiedTls(), pooling = false), "PONG");
}

@test:Config {groups: ["tls"]}
function tlsWithNonZeroDatabase() returns error? {
    test:assertEquals(check connectAndPing(secureSocket = verifiedTls(), database = 3), "PONG");
}

@test:Config {groups: ["tls"]}
function tlsRejectsUntrustedCa() {
    string|error result = connectAndPing(secureSocket = verifiedTls(untrustedCaCertPath));
    expectFailure(result, "a server cert not signed by the configured CA must be rejected");
}

@test:Config {groups: ["tls"]}
function tlsWithoutCaUsesJvmTrustStoreAndRejectsPrivateCa() {
    // No `cert` => JVM default trust store. Our private test CA is not in it, so this must
    // fail. (With a public-CA-signed managed endpoint this same config would succeed.)
    string|error result = connectAndPing(secureSocket = {verifyMode: redis:FULL});
    expectFailure(result, "a private CA must not be trusted by the JVM default trust store");
}

@test:Config {groups: ["tls"]}
function tlsFullVerificationRejectsHostnameMismatch() {
    // The server cert has SANs for DNS names only, not 127.0.0.1.
    string|error result = connectAndPing(host = "127.0.0.1", secureSocket = verifiedTls());
    expectFailure(result, "verifyMode FULL must reject a host not in the certificate SANs");
}

@test:Config {groups: ["tls"]}
function tlsCaVerificationSkipsHostnameCheck() returns error? {
    // verifyMode CA checks the chain but not the hostname, so the same connection works.
    // Documents the difference between CA and FULL; services should keep FULL.
    test:assertEquals(check connectAndPing(host = "127.0.0.1",
            secureSocket = {cert: caCertPath, verifyMode: redis:CA}), "PONG");
}

@test:Config {groups: ["tls"]}
function plainTextClientCannotTalkToTlsPort() {
    string|error result = connectAndPing();
    expectFailure(result, "a non-TLS client must not work against the TLS-only port");
}

@test:Config {groups: ["tls"]}
function tlsClientCannotTalkToPlainPort() {
    string|error result = connectAndPing(port = plainPort, secureSocket = verifiedTls());
    expectFailure(result, "a TLS client must not silently fall back to plain text");
}

@test:Config {groups: ["tls"]}
function tlsWrongPasswordIsRejected() {
    string|error result = connectAndPing(secureSocket = verifiedTls(), password = "not-the-password");
    expectFailure(result, "authentication must still be enforced over TLS");
}

@test:Config {groups: ["mtls"]}
function mutualTlsWithClientCertificate() returns error? {
    redis:SecureSocket mtls = {
        cert: caCertPath,
        key: {certFile: clientCertPath, keyFile: clientKeyPath},
        verifyMode: redis:FULL
    };
    test:assertEquals(check connectAndPing(port = mtlsPort, secureSocket = mtls), "PONG");
}

@test:Config {groups: ["mtls"]}
function mutualTlsRejectsMissingClientCertificate() {
    string|error result = connectAndPing(port = mtlsPort, secureSocket = verifiedTls());
    expectFailure(result, "a server requiring client certs must reject a client without one");
}

// Asserts a connection attempt failed and prints why, so a run shows each negative case
// failed for the intended reason (TLS handshake, auth, ...) and not something unrelated.
function expectFailure(string|error result, string expectation) {
    if result is error {
        io:println(string `[expected failure] ${expectation}`);
        io:println(string `    -> ${result.message()}`);
        error? cause = result.cause();
        if cause is error {
            io:println(string `    -> cause: ${cause.message()}`);
        }
        return;
    }
    test:assertFail(expectation);
}
