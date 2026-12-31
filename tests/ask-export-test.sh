#!/bin/bash
# usage: ask-export-test.sh TEST_BINARY TESTDIR LIBDIR...   On a private bus and a headless display (skips without them).
bin=$1; here=$2; shift 2
command -v dbus-daemon >/dev/null || { echo "no dbus-daemon: skipped"; exit 77; }
command -v gtk4-broadwayd >/dev/null || command -v mutter >/dev/null || { echo "no headless display: skipped"; exit 77; }
work=$(mktemp -d); chmod 700 $work
trap 'kill $(jobs -p) 2>/dev/null; rm -rf $work' EXIT
export XDG_RUNTIME_DIR=$work XDG_DATA_HOME=$work XDG_CONFIG_HOME=$work
cat > $work/bus.conf <<BUS
<busconfig><type>session</type><listen>unix:dir=$work</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
BUS
dbus-daemon --config-file=$work/bus.conf --nofork --print-address=3 3>$work/address &
python3 -I "$here/fake-service.py" "$work/api.sock" &
if command -v gtk4-broadwayd >/dev/null; then
    display=:$((20 + RANDOM % 70))
    gtk4-broadwayd $display >$work/display.log 2>&1 &
    sleep 1
    export GDK_BACKEND=broadway BROADWAY_DISPLAY=$display
else
    sock=marble-export-$$
    mutter --headless --wayland --no-x11 --wayland-display=$sock --virtual-monitor 800x600 >$work/mutter.log 2>&1 &
    export GDK_BACKEND=wayland WAYLAND_DISPLAY=$sock
fi
for i in $(seq 50); do [ -S "$work/api.sock" ] && [ -s "$work/address" ] && break; sleep 0.2; done
libs=$(IFS=:; echo "$*")
DBUS_SESSION_BUS_ADDRESS=$(head -1 $work/address) DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent GSK_RENDERER=cairo \
  GTK_A11Y=none NO_AT_BRIDGE=1 GSETTINGS_BACKEND=memory ORBYLIS_MODELS_SOCKET=$work/api.sock LD_LIBRARY_PATH=$libs:$LD_LIBRARY_PATH "$bin"
