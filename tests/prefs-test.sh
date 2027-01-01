#!/bin/bash
# usage: prefs-test.sh PREFS_TEST_BINARY TESTDIR — the choices through GSettings, with a private memory backend and no service,
# then as a sandboxed app sees them, from a stand-in service
bin=$1; here=$2
work=$(mktemp -d); pids=; trap 'kill $pids 2>/dev/null; rm -rf $work' EXIT
command -v glib-compile-schemas >/dev/null || exit 77
mkdir "$work/schemas"; cp "$here/org.orbylis.ai.gschema.xml" "$work/schemas/"; glib-compile-schemas "$work/schemas"
mkdir "$work/run"
XDG_RUNTIME_DIR=$work/run GSETTINGS_SCHEMA_DIR=$work/schemas GSETTINGS_BACKEND=memory "$bin" gsettings || exit 1
command -v python3 >/dev/null || exit 0
FAKE_SERVICE_ASKS=ask python3 -I "$here/fake-service.py" "$work/asks.sock" 2>"$work/asks.log" & pids="$pids $!"
FAKE_SERVICE_ASKS=never python3 -I "$here/fake-service.py" "$work/never.sock" & pids="$pids $!"
for i in $(seq 50); do [ -S "$work/asks.sock" ] && [ -S "$work/never.sock" ] && break; sleep 0.1; done
"$bin" asks "$work/asks.sock" "$work/never.sock" || exit 1
! grep FAIL "$work/asks.log"
