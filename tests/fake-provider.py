#!/usr/bin/python3 -I
"""An app that offers assistant tools, written with GIO alone as another desktop's app would be. Started by D-Bus.

usage: fake-provider.py INTERFACE.xml LOG
Every call is written to LOG, one line each."""
import sys
from gi.repository import Gio, GLib

xml, log = sys.argv[1], sys.argv[2]
INTERFACE = "org.orbylis.AssistantTools1"
ID = "com.example.Notes"


def note(line):
    with open(log, "a") as f:
        f.write(line + "\n")


def s(v):
    return GLib.Variant("s", v)


def b(v):
    return GLib.Variant("b", v)


def permission(id, remember):
    return {"id": s(id), "label": s("Label of " + id), "description": s("What " + id + " means."), "remember": b(remember)}


def tool(name, kind, permissions, **more):
    entry = {"name": s(name), "title": s("Title of " + name), "description": s("Does " + name + ". " + "x" * 2000),
             "input-schema": s('{"type":"object","properties":{"text":{"type":"string"}}}'), "kind": s(kind),
             "permissions": GLib.Variant("as", permissions)}
    for key, value in more.items():
        entry[key.replace("_", "-")] = b(value)
    return entry


def described():
    return {"version": GLib.Variant("u", 1),
            "permissions": GLib.Variant("aa{sv}", [permission("notes.read", True), permission("notes.write", True),
                                                   permission("notes.share", False)]),
            "tools": GLib.Variant("aa{sv}", [
                tool("search", "read", ["notes.read"]),
                tool("add", "change", ["notes.write"], undoable=True),
                tool("delete_forever", "change", ["notes.write"]),
                tool("send_note", "change", ["notes.write"]),
                tool("chime", "change", ["notes.write"], undoable=True, harmless=True),
                tool("post_message", "change", ["notes.write"], always_consent=True),
                tool("publish", "change", ["notes.share"]),
                tool("Bad Name", "read", ["notes.read"]),
                tool("undeclared", "read", ["nothing"]),
            ])}


def on_call(connection, sender, path, iface, method, parameters, invocation):
    args = parameters.unpack()
    if method == "Describe":
        note("describe")
        invocation.return_value(GLib.Variant("(a{sv})", (described(),)))
    elif method == "CallTool":
        note("call %s %s" % (args[0], args[1]))
        if args[0] == "search" and "fail" in args[1]:
            invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", "The notes are locked.")
            return
        result = {"text": s("ran " + args[0]), "summary": s("Did " + args[0])}
        if args[0] == "chime" and args[2].get("can-defer"):
            result["after-reply"] = s("later-1")
        if args[0] == "add":
            result["undo-token"] = s("token-1")
        invocation.return_value(GLib.Variant("(a{sv})", (result,)))
    elif method == "AfterReply":
        note("after " + args[0])
        invocation.return_value(None)
    elif method == "Undo":
        note("undo " + args[0])
        invocation.return_value(None)
    else:
        note(method)
        invocation.return_value(None)


node = Gio.DBusNodeInfo.new_for_xml(open(xml).read())
loop = GLib.MainLoop()
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
bus.register_object("/org/orbylis/AssistantTools", node.interfaces[0], on_call, None, None)
Gio.bus_own_name_on_connection(bus, ID, Gio.BusNameOwnerFlags.NONE, None, lambda *a: loop.quit())
GLib.timeout_add_seconds(60, loop.quit)
loop.run()
