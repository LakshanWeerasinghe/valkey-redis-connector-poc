#!/bin/sh
# Container healthcheck: authenticates as the ACL user from users.acl and expects PONG.
# Usage: healthcheck.sh <port> [extra valkey-cli args, e.g. TLS flags]
set -eu
PORT="$1"; shift
LINE="$(grep -v '^user default ' /etc/valkey/users.acl | grep '^user ' | head -n 1)"
USER_NAME="$(echo "$LINE" | awk '{print $2}')"
USER_PASS="$(echo "$LINE" | awk '{print $4}' | sed 's/^>//')"
valkey-cli -p "$PORT" "$@" --user "$USER_NAME" --pass "$USER_PASS" --no-auth-warning ping | grep -q PONG
