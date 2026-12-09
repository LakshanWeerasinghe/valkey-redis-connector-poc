# Valkey with the Ballerina Redis connector

A proof of concept that checks whether [Valkey](https://valkey.io/) can replace Redis for a Ballerina service
that talks to it through [`ballerinax/redis`](https://central.ballerina.io/ballerinax/redis), including over TLS.

## Result

**Valkey works with the Redis connector.** In the latest run, all 45 tests passed against Valkey 9.2.2, both
over plain TCP and over TLS with full certificate and hostname verification. The tests use the same client
setup a production service would.

We found one issue. It is in the **connector**, not in Valkey, and it affects Redis just the same:
`incrByFloat` narrows the increment to a 32-bit float before sending it. See [Known issues](#known-issues).

| Component | Version tested |
|---|---|
| Valkey | 9.2.2 (`valkey/valkey:latest`, pulled 2026-12-09) |
| `ballerinax/redis` | 3.5.1 (latest on Central at the time) |
| Ballerina | 2201.14.2 (Swan Lake Update 14) |
| Docker Engine | 29.9.2 |

## Repository layout

```
.
├── Ballerina.toml / Dependencies.toml
├── client.bal               # client factory: the one place a connector client is built
├── main.bal                 # `bal run` smoke check over TLS
├── tests/
│   ├── tls_test.bal         # connection, auth, TLS and mTLS (positive and negative)
│   └── commands_test.bal    # command-level compatibility and concurrency
├── docker-compose.yml       # three Valkey instances: plain, TLS, mTLS
├── docker/
│   ├── conf/                # valkey-*.conf (users.acl is generated)
│   └── healthcheck.sh       # authenticated PING used by compose healthchecks
└── scripts/setup.sh         # makes the certs, the ACL file and both Config.toml files
```

## Quick start

Prerequisites: Docker with Compose v2, Ballerina 2201.14.x, and `openssl`.

```bash
./scripts/setup.sh
```

```bash
docker compose up -d --wait
```

```bash
bal run
```

```bash
bal test
```

To run only part of the suite:

```bash
bal test --groups tls,mtls
```

To tear down:

```bash
docker compose down
```

`setup.sh` creates a new CA and a random password each time it runs. Restart the containers after running it
again (`docker compose up -d --force-recreate --wait`).

## Docker setup

`docker-compose.yml` runs three instances from one image. All three use the same ACL file, and none of them
persists data.

| Service | Host port | Transport | Purpose |
|---|---|---|---|
| `valkey-plain` | 16379 | Plain TCP | Baseline without TLS |
| `valkey-tls` | 16380 | **TLS only** (`port 0`) | Production-like: the client verifies the server cert, no client cert |
| `valkey-mtls` | 16381 | TLS only + `tls-auth-clients yes` | Optional: mutual TLS |

The host ports avoid clashing with a local Redis on 6379. You can override them with `VALKEY_PLAIN_PORT`,
`VALKEY_TLS_PORT` and `VALKEY_MTLS_PORT`. If you do, export the same variables before running `setup.sh`, so
that `Config.toml` uses the same ports.

**Image.** The image is pinned to the version these tests last passed on. To try the newest release:

```bash
VALKEY_IMAGE=valkey/valkey:latest docker compose up -d --force-recreate --wait
```

**Authentication.** `user default off` turns off the default user. A single named user,
`user poc_app on >… ~poc:* &* +@all`, is limited to the `poc:*` key space. Every connection therefore has to
send a username and password, the way managed Valkey/Redis services work.

**TLS material** (`certs/`, generated and git-ignored):

| File | Use |
|---|---|
| `ca.crt` | Test CA. The client trusts it through `secureSocket.cert` |
| `server.crt` / `server.key` | Server cert. SANs: `localhost`, `valkey-tls`, `valkey-mtls` only, **not** `127.0.0.1` |
| `client.crt` / `client.key` | Client cert for mTLS. The key is PKCS#8, as the connector requires |
| `untrusted-ca.crt` | A CA that did not sign the server cert. Used by the negative test |

Leaving `127.0.0.1` out of the SANs is deliberate. Connecting by IP is how the suite proves that
`verifyMode: FULL` really checks the hostname.

**TLS server settings:** `tls-protocols "TLSv1.2 TLSv1.3"`, and `tls-auth-clients no` (server-only TLS) on the
TLS instance.

## Client configuration under test

Every test builds its client with `newClient` in `client.bal`. The defaults match the shape a production
service uses:

```ballerina
redis:Client c = check new ({
    connection: {
        host, port, username, password,
        options: {
            database: 0,
            connectionTimeout: 10,
            keepAlive: {idle: 60, interval: 10, count: 3}
        }
    },
    connectionPooling: true,
    secureSocket: {cert: "/path/to/ca.crt", verifyMode: redis:FULL}
});
```

## What is tested

### Connection, auth and TLS (`tests/tls_test.bal`)

| Test | Expectation | Result |
|---|---|---|
| Plain connection, ACL user, with and without pooling | connects | ✅ |
| Wrong password (plain and TLS) | rejected | ✅ |
| Disabled `default` user | rejected | ✅ |
| TLS, CA cert, `verifyMode: FULL` | connects | ✅ |
| TLS without pooling; TLS with non-zero DB index | connects | ✅ |
| TLS against a server cert signed by an **untrusted CA** | rejected | ✅ |
| TLS with **no `cert`** (JVM default trust store) against the private CA | rejected | ✅ |
| TLS `FULL` to `127.0.0.1` (not in SANs): **hostname mismatch** | rejected | ✅ |
| TLS `CA` mode to `127.0.0.1` | connects (CA mode skips the hostname check, so keep `FULL`) | ✅ |
| Plain client to the TLS-only port | rejected | ✅ |
| TLS client to the plain port (no silent downgrade) | rejected | ✅ |
| mTLS with client cert + key | connects | ✅ |
| mTLS **without** client cert | rejected | ✅ |

The connector reports every failed connect with the same message (`Unable to connect to host:port`), so the
client side can't show *why* a negative case failed. We checked the reason on the server side:

| Negative case | Valkey server log / `ACL LOG` |
|---|---|
| Untrusted CA, JVM trust store, hostname mismatch | `SSL routines::ssl/tls alert certificate unknown`: the **client** aborted the handshake |
| Plain client to TLS port | `SSL routines::wrong version number` |
| mTLS without client cert | `SSL routines::peer did not return a certificate` |
| Wrong password, disabled default user | `ACL LOG` entry with `reason auth`, `object HELLO` |
| Write outside `poc:*` | `ACL LOG` entry with `reason key` |

To check these yourself after a test run:

```bash
docker logs valkey-poc-tls 2>&1 | grep "Error accepting"
```

```bash
docker logs valkey-poc-mtls 2>&1 | grep "Error accepting"
```

### Commands (`tests/commands_test.bal`)

All command tests run over **TLS with `verifyMode: FULL` and pooling on**.

| Area | Covered | Result |
|---|---|---|
| `PING` | basic liveness | ✅ |
| `GET` / `SET` | round trip; missing key returns `()`; overwrite; `SET` clears an existing TTL; decimal strings parse back exactly | ✅ |
| `SETEX` / `TTL` | TTL applied; `-2` for a missing key, `-1` for a persistent key; key actually expires; week-long TTL | ✅ |
| `INCRBYFLOAT` | accumulates; **keeps the existing TTL**; missing key starts at 0 with no TTL; negative delta; non-numeric value errors; exact for binary fractions | ✅ |
| `INCRBYFLOAT` precision | delta narrowed to float32 by the connector | ⚠️ known issue, pinned by a test |
| `SET NX EX` (`setNxEx`) | sets once; second call returns `false`; TTL applied; works again after `DEL`; **one winner out of 25 concurrent attempts** | ✅ |
| `MGET` (`mGetOptional`) | keeps order, returns `()` for missing keys; all missing; 6 keys | ✅ |
| `DEL` | returns the number of keys removed; missing key gives 0 | ✅ |
| `KEYS` | pattern match | ✅ |
| ACL key pattern | write outside `poc:*` denied through the connector | ✅ |
| DB index | data in DB 5 is not visible from DB 0 | ✅ |
| Concurrency (pooled client) | 200 concurrent `INCRBYFLOAT` give the exact total and keep the TTL; 100 concurrent reads mixed with 100 writes | ✅ |

Each run uses its own `poc:test:<uuid>:` key prefix, and `@AfterSuite` deletes those keys.

## Known issues

### `incrByFloat` sends the increment as a 32-bit float (connector bug, `ballerinax/redis` ≤ 3.5.1)

The native binding is `io.ballerina.lib.redis.StringCommands.incrByFloat(BObject, BString, float)`. The last
parameter is a Java `float` (32-bit). The Ballerina `float` (64-bit) is narrowed to it and then widened back
(`f2d`) before it goes to Lettuce. As a result:

| Call | Stored value |
|---|---|
| `SET k 0.1`, then `incrByFloat(k, 0.2)` | `0.30000000298023224` (expected `0.3`) |
| `valkey-cli INCRBYFLOAT k 0.2` on the same server | `0.3` |
| 100 × `incrByFloat(k, 0.01)` from `0` | ≈ `0.99999998`, not `1` |

- **Not Valkey-specific.** The server does the arithmetic correctly. Redis would store the same values.
- **Size of the error.** About 1e-8 relative per increment, and it accumulates. Integers and binary
  fractions (0.5, 0.25, …) are exact.
- **`hIncrByFloat` is not affected.** Its binding takes a `double`.
- **Workarounds:** store amounts as scaled integers and use `incrBy`; use a hash field with `hIncrByFloat`;
  or accept the drift and round when reading.
- **Fix upstream:** change the native parameter type to `double` in `StringCommands.incrByFloat` and
  `RedisStringCommandExecutor`.

`incrByFloatDeltaIsNarrowedToFloat32` pins the current behaviour. When a fixed connector is released, that test
fails, telling us to replace it with an exact assertion.

## Not covered

- Cluster mode (`isClusterConnection: true`), Sentinel, and replicas/failover
- Reconnecting after a server restart or network loss (keep-alive is configured, but not exercised)
- Pub/Sub, streams, scripting and transactions
- Performance or load comparison against Redis
- Managed Valkey services. To try one, point `host`, `tlsPort`, `username`, `password` and `caCertPath` in
  `Config.toml` at the endpoint and run `bal test --groups commands`. If the provider uses a public CA, leave
  `cert` out (JVM trust store) and keep `verifyMode: FULL`.
