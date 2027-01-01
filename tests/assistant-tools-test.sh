#!/bin/bash
# usage: assistant-tools-test.sh TEST_BINARY TESTDIR   On a private bus with a fake app installed (skips without them).
bin=$1; here=$(realpath "$2")
command -v dbus-daemon >/dev/null || { echo "no dbus-daemon: skipped"; exit 77; }
python3 -c 'from gi.repository import Gio' 2>/dev/null || { echo "no PyGObject: skipped"; exit 77; }
work=$(mktemp -d); chmod 700 "$work"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$work"' EXIT
export XDG_RUNTIME_DIR=$work XDG_DATA_HOME=$work/data XDG_CONFIG_HOME=$work/config XDG_CACHE_HOME=$work/cache
export PROVIDER_LOG=$work/provider.log
mkdir -p "$work/data/applications" "$work/services"
touch "$PROVIDER_LOG"
cat > "$work/data/applications/com.example.Notes.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Example Notes
Exec=true
Implements=org.orbylis.AssistantTools1;
DESKTOP
cat > "$work/services/com.example.Notes.service" <<SERVICE
[D-BUS Service]
Name=com.example.Notes
Exec=$(command -v python3) -I $here/fake-provider.py $here/../protocol/org.orbylis.AssistantTools1.xml $PROVIDER_LOG
SERVICE
cat > "$work/bus.conf" <<BUS
<busconfig><type>session</type><listen>unix:dir=$work</listen><auth>EXTERNAL</auth><servicedir>$work/services</servicedir>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
BUS
dbus-daemon --config-file="$work/bus.conf" --nofork --print-address=3 3>"$work/address" &
for i in $(seq 50); do [ -s "$work/address" ] && break; sleep 0.2; done
DBUS_SESSION_BUS_ADDRESS=$(head -1 "$work/address") DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent GSETTINGS_BACKEND=memory "$bin"
