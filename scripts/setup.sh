#!/usr/bin/env bash
# Generates everything the local stack needs that must not be committed:
#   certs/                  test CA, server cert, client cert, and an unrelated "untrusted" CA
#   docker/conf/users.acl   ACL file with a random password for the test user
#   tests/Config.toml       Ballerina test configuration pointing at the generated files
#   Config.toml             same values for `bal run`
#
# Re-running regenerates all of it (new CA, new password). Restart the containers afterwards.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CERTS="$ROOT/certs"
USERNAME="${VALKEY_TEST_USER:-poc_app}"
PASSWORD="${VALKEY_TEST_PASSWORD:-$(openssl rand -hex 24)}"
DAYS=825

rm -rf "$CERTS"
mkdir -p "$CERTS"
cd "$CERTS"

# --- Trusted test CA ----------------------------------------------------------------------
openssl req -x509 -new -nodes -newkey rsa:2048 -sha256 -days "$DAYS" \
  -keyout ca.key -out ca.crt -subj "/CN=Valkey PoC Test CA" 2>/dev/null

# --- Server certificate -------------------------------------------------------------------
# SANs deliberately cover only DNS names (localhost and the compose service name), NOT
# 127.0.0.1. Connecting by IP is how the tests prove hostname verification (verifyMode FULL).
cat > server.ext <<'EOF'
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost, DNS:valkey-tls, DNS:valkey-mtls
EOF
openssl req -new -nodes -newkey rsa:2048 -keyout server.key -out server.csr \
  -subj "/CN=localhost" 2>/dev/null
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out server.crt -days "$DAYS" -sha256 -extfile server.ext 2>/dev/null

# --- Client certificate (only used by the optional mTLS instance) -------------------------
cat > client.ext <<'EOF'
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = clientAuth
EOF
openssl req -new -nodes -newkey rsa:2048 -keyout client.key.rsa -out client.csr \
  -subj "/CN=valkey-poc-client" 2>/dev/null
openssl x509 -req -in client.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out client.crt -days "$DAYS" -sha256 -extfile client.ext 2>/dev/null
# The Ballerina connector expects the client private key in PKCS#8.
openssl pkcs8 -topk8 -nocrypt -in client.key.rsa -out client.key
rm -f client.key.rsa

# --- An unrelated CA that did NOT sign the server cert (negative TLS test) ----------------
openssl req -x509 -new -nodes -newkey rsa:2048 -sha256 -days "$DAYS" \
  -keyout untrusted-ca.key -out untrusted-ca.crt -subj "/CN=Untrusted PoC CA" 2>/dev/null

rm -f ./*.csr ./*.ext ./*.srl
# The Valkey container runs as a non-root user and must be able to read the mounted key.
chmod 644 ./*.crt ./*.key

# --- ACL file -----------------------------------------------------------------------------
# The default user is disabled so every connection must authenticate as the named user
# (username + password, as with managed Valkey/Redis offerings). The user is limited to
# the poc:* key space.
cat > "$ROOT/docker/conf/users.acl" <<EOF
user default off
user $USERNAME on >$PASSWORD ~poc:* &* +@all
EOF
chmod 644 "$ROOT/docker/conf/users.acl"

# --- Ballerina configuration --------------------------------------------------------------
write_config() {
  cat > "$1" <<EOF
[lakshanweerasinghe.valkey_redis_poc]
host = "localhost"
plainPort = ${VALKEY_PLAIN_PORT:-16379}
tlsPort = ${VALKEY_TLS_PORT:-16380}
mtlsPort = ${VALKEY_MTLS_PORT:-16381}
username = "$USERNAME"
password = "$PASSWORD"
caCertPath = "$CERTS/ca.crt"
untrustedCaCertPath = "$CERTS/untrusted-ca.crt"
clientCertPath = "$CERTS/client.crt"
clientKeyPath = "$CERTS/client.key"
EOF
}
write_config "$ROOT/tests/Config.toml"
write_config "$ROOT/Config.toml"

echo "Generated certs in $CERTS, ACL file, and Config.toml files (user: $USERNAME)."
