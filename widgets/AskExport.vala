/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

#if GTK4
namespace Marble {

/**
 * Lets Orby, the desktop's assistant, work with the Ask panel that is open: org.orbylis.Marble.AskPanel1 on the app's own
 * bus name. It answers only whoever owns org.orbylis.orby (a sandboxed app cannot own that name). Nothing is read until
 * Orby is asked something, and every tool runs through the panel's own runner, so its policy and cards apply.
 */
[DBus (name = "org.orbylis.Marble.AskPanel1")]
internal class AskExport : Object {
    public const string PATH = "/org/orbylis/Marble/AskPanel";

    private static AskExport? instance = null;
    // The same panel as org.orbylis.AssistantTools1; this interface stays for one release for an older Orby
    private static AssistantExport? tools = null;
    private static GenericArray<WeakHolder>? panels = null;
    private DBusConnection connection;
    // The panel a call is running in: stopping it works even after the panel was closed
    private WeakRef running = WeakRef (null);

    // A call now waits for the person's click in this app
    public signal void waiting (string title);

    private class WeakHolder {
        public WeakRef panel;
        public WeakHolder (AskPanel panel) {
            this.panel = WeakRef (panel);
        }
    }

    [DBus (visible = false)]
    public static void add (AskPanel panel) {
        if (panels == null) panels = new GenericArray<WeakHolder> ();
        for (int i = panels.length - 1; i >= 0; i--) {
            var other = panels[i].panel.get ();
            if (other == null || other == panel) panels.remove_index (i);
        }
        panels.add (new WeakHolder (panel));
        var app = GLib.Application.get_default ();
        var bus = app != null ? app.get_dbus_connection () : null;
        if (instance != null || bus == null) return;
        instance = new AskExport ();
        instance.connection = bus;
        try {
            bus.register_object (PATH, instance);
        } catch (IOError e) {
            warning ("Orby cannot use this app's Ask panel: %s", e.message);
        }
        tools = new AssistantExport ();
        try {
            bus.register_object (AssistantApp.ACTIVE_PATH, tools);
        } catch (IOError e) {
            warning ("Orby cannot use this app's tools: %s", e.message);
        }
    }

    [DBus (visible = false)]
    public static void tell_waiting (string title) {
        if (instance != null) instance.waiting (title);
        if (tools != null) tools.tell_waiting (title);
    }

    private async void check (BusName sender) throws DBusError, IOError {
        try {
            var reply = yield connection.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                "GetNameOwner", new Variant ("(s)", "org.orbylis.orby"), new VariantType ("(s)"), DBusCallFlags.NONE, 2000);
            unowned string owner;
            reply.get ("(&s)", out owner);
            if (owner == sender) return;
        } catch (Error e) {
            debug ("%s", e.message);
        }
        throw new DBusError.ACCESS_DENIED ("Only Orby may use the Ask panel.");
    }

    // The panel open in the window the person used last
    internal static AskPanel? open_panel () {
        var app = GLib.Application.get_default () as Gtk.Application;
        if (app == null) return null;
        // GTK keeps these with the most recently focused window first
        foreach (var window in app.get_windows ()) {
            if (!window.visible) continue;
            if (panels == null) return null;
            foreach (var holder in panels.data) {
                var panel = (AskPanel?) holder.panel.get ();
                if (panel != null && panel.get_root () == window && panel.get_mapped ()) return panel;
            }
            return null;
        }
        return null;
    }

    private static string to_json (Json.Builder b) {
        return new Json.Generator () { root = b.get_root () }.to_data (null);
    }

    public async string describe (BusName sender) throws DBusError, IOError {
        yield check (sender);
        var panel = open_panel ();
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("open").add_boolean_value (panel != null);
        if (panel != null) panel.describe_for_orby (b);
        b.end_object ();
        return to_json (b);
    }

    public async string read (BusName sender) throws DBusError, IOError {
        yield check (sender);
        var panel = open_panel ();
        if (panel == null) throw new IOError.NOT_FOUND ("The Ask panel is closed.");
        var b = new Json.Builder ();
        b.begin_object ();
        yield panel.read_for_orby (b);
        b.end_object ();
        return to_json (b);
    }

    public async string call_tool (string turn, string name, string arguments, string question, string[] sources,
                                   bool holds_private, uint support, BusName sender) throws DBusError, IOError {
        yield check (sender);
        var panel = open_panel ();
        if (panel == null) throw new IOError.NOT_FOUND ("The Ask panel is closed.");
        running = WeakRef (panel);
        return yield panel.call_for_orby (turn, name, arguments, question, sources, holds_private,
                                          (ToolSupport) uint.min (support, ToolSupport.FULL));
    }

    public async void cancel (BusName sender) throws DBusError, IOError {
        yield check (sender);
        var panel = (AskPanel?) running.get ();
        if (panel != null) panel.cancel_for_orby ();
    }
}

}
#endif
