#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
export WEEKLY_FIXTURE=$(mktemp -d /tmp/weekly021-tls.XXXXXX)
echo "TLS fixture directory: $WEEKLY_FIXTURE"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext subjectAltName=IP:127.0.0.1 -keyout "$WEEKLY_FIXTURE/fixture.key" -out "$WEEKLY_FIXTURE/fixture.crt" >/dev/null 2>&1
python3 tool/mail_fixture.py "$WEEKLY_FIXTURE" >"$WEEKLY_FIXTURE/server.log" 2>&1 &
fixture_pid=$!
trap 'kill "$fixture_pid" 2>/dev/null || true' EXIT
while [ ! -s "$WEEKLY_FIXTURE/ports" ]; do sleep 0.1; done
flutter test --no-pub --reporter expanded test/sync_acceptance_test.dart
