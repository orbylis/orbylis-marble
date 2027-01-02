/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2027 Orbylis Desktop
 */

/*
 * The assistant's side of org.orbylis.AssistantTools1: finds the apps that offer tools, asks each what it offers, and
 * turns that into Marble tools, so that consent, cards, undo and the Activity log are those of any other tool. Everything
 * an app says is taken with care: it is capped, checked, and never trusted to lower what the policy asks.
 */
namespace Marble {

/** One app's tools, as it described them. */
public class AssistantApp : Object {
    /** The interface apps implement. */
    public const string INTERFACE = "org.orbylis.AssistantTools1";
    /** Where an app serves the tools it always has. */
    public const string PATH = "/org/orbylis/AssistantTools";
    /** Where an app serves what the person is looking at. */
    public const string ACTIVE_PATH = "/org/orbylis/AssistantTools/Active";

    private const int MAX_TOOLS = 40;
    private const int MAX_NAME = 40;
    private const int MAX_LABEL = 100;
    private const int MAX_TEXT = 600;
    private const int MAX_SCHEMA = 4000;

    /** The app. */
    public ToolOwner owner { get; construct; }
    /** The bus name calls go to. */
    public string bus_name { get; construct; }
    /** The object calls go to. */
    public string path { get; construct; }
    /** What the app answered Describe with. */
    public Variant described { get; construct; }
    /** False when the app has nothing to work with now. */
    public bool available { get; private set; default = true; }
    /** Whether what the person is looking at is to stay on their own computers, where the app says before it is read. */
    public bool is_private { get; private set; default = false; }

    private DBusConnection bus;

    /**
     * Makes an app from its Describe answer.
     *
     * @param owner who the app is, as the computer knows it, not as the app says
     * @param bus_name where its calls go
     * @param described the a{sv} it answered with
     */
    public AssistantApp (DBusConnection bus, ToolOwner owner, string bus_name, string path, Variant described) {
        Object (owner: owner, bus_name: bus_name, path: path, described: described);
        this.bus = bus;
        var flag = described.lookup_value ("available", VariantType.BOOLEAN);
        available = flag == null || flag.get_boolean ();
        flag = described.lookup_value ("private", VariantType.BOOLEAN);
        is_private = flag != null && flag.get_boolean ();
    }

    /**
     * Asks an app what it offers.
     *
     * @param start whether the app may be started to answer
     */
    public static async AssistantApp describe (DBusConnection bus, ToolOwner owner, string bus_name, string path,
                                               bool start = true, int timeout = 5000) throws Error {
        var options = new VariantDict ();
        unowned string[] languages = Intl.get_language_names ();
        options.insert ("locale", "s", languages.length > 0 ? languages[0] : "C");
        var reply = yield bus.call (bus_name, path, INTERFACE, "Describe", new Variant.tuple ({ options.end () }),
                                    new VariantType ("(a{sv})"), start ? DBusCallFlags.NONE : DBusCallFlags.NO_AUTO_START,
                                    timeout);
        return new AssistantApp (bus, owner, bus_name, path, reply.get_child_value (0));
    }

    private static string text_of (Variant dict, string key, int max = MAX_TEXT) {
        var v = dict.lookup_value (key, VariantType.STRING);
        if (v == null) return "";
        var text = v.get_string ().strip ();
        return text.char_count () > max ? text.substring (0, text.index_of_nth_char (max)) : text;
    }

    private static bool flag_of (Variant dict, string key) {
        var v = dict.lookup_value (key, VariantType.BOOLEAN);
        return v != null && v.get_boolean ();
    }

    // The a{sv} of an aa{sv} member
    private Variant[] list_of (string key) {
        var v = described.lookup_value (key, new VariantType ("aa{sv}"));
        Variant[] all = {};
        for (var i = 0; v != null && i < v.n_children () && i < 2 * MAX_TOOLS; i++) all += v.get_child_value (i);
        return all;
    }

    /** The short name put in front of the app's tools: the last part of its ID. */
    public static string short_name (string app_id) {
        var result = new StringBuilder ();
        var last = app_id.substring (app_id.last_index_of_char ('.') + 1).down ();
        unichar c;
        for (var i = 0; last.get_next_char (ref i, out c);) result.append_unichar (c.isalnum () && c < 128 ? c : '_');
        if (result.len == 0 || !result.str[0].isalpha ()) result.prepend ("app_");
        return result.str;
    }

    /**
     * The app's tools, named with a prefix in front. A tool that is not declared as this contract asks is left out.
     */
    public GenericArray<Tool> tools (string prefix) {
        var permissions = new HashTable<string, PermissionInfo> (str_hash, str_equal);
        foreach (var p in list_of ("permissions")) {
            var id = text_of (p, "id", MAX_NAME);
            var label = text_of (p, "label", MAX_LABEL);
            if (!Regex.match_simple ("^[a-z][a-z0-9_.-]*$", id) || label == "") continue;
            permissions[id] = new PermissionInfo (id, label, text_of (p, "description"), flag_of (p, "remember"));
        }
        var result = new GenericArray<Tool> ();
        var taken = new GenericSet<string> (str_hash, str_equal);
        foreach (var t in list_of ("tools")) {
            if (result.length >= MAX_TOOLS) break;
            var own = text_of (t, "name", MAX_NAME + 1);
            if (own.length > MAX_NAME || !Regex.match_simple ("^[a-z][a-z0-9_.]*$", own)) continue;
            var name = own.has_prefix (prefix + ".") ? own : prefix + "." + own;
            var schema = text_of (t, "input-schema", MAX_SCHEMA + 1);
            if (schema == "") schema = "{\"type\":\"object\",\"properties\":{}}";
            if (schema.char_count () > MAX_SCHEMA || !is_object (schema)) continue;
            var needs = t.lookup_value ("permissions", VariantType.STRING_ARRAY);
            if (needs == null || needs.n_children () == 0) continue;
            string[] ids = {};
            var asks = new GenericArray<PermissionInfo> ();
            foreach (var id in needs.get_strv ()) {
                if (permissions[id] == null) break;
                ids += id;
                asks.add (permissions[id]);
            }
            if (ids.length != needs.n_children () || !taken.add (name)) continue;
            var kind = text_of (t, "kind", MAX_NAME);
            if (kind != "read" && kind != "draft") kind = "change";
            var title = text_of (t, "title", MAX_LABEL);
            var tool = new AssistantTool (this, own, name, "In %s: %s".printf (owner.name, text_of (t, "description")),
                                          schema, kind, ids, title != "" ? title : own, flag_of (t, "undoable"),
                                          flag_of (t, "confirmed-in-app"), flag_of (t, "always-consent"));
            tool.harmless = flag_of (t, "harmless");
            tool.asks = asks;
            var watched = t.lookup_value ("watched", VariantType.STRING_ARRAY);
            if (watched != null) tool.watched = watched.get_strv ();
            result.add (tool);
        }
        return result;
    }

    private static bool is_object (string json) {
        try {
            var node = Json.from_string (json);
            return node != null && node.get_node_type () == Json.NodeType.OBJECT;
        } catch (Error e) {
            return false;
        }
    }

    /** What the person is looking at: text, source, private and instructions; only for the Active object. */
    public async Variant get_context () throws Error {
        var reply = yield bus.call (bus_name, path, INTERFACE, "GetContext",
                                    new Variant.tuple ({ new VariantDict ().end () }), new VariantType ("(a{sv})"),
                                    DBusCallFlags.NO_AUTO_START, 15000);
        return reply.get_child_value (0);
    }

    internal async Variant call (string name, string arguments, Variant options, string call_id,
                                 Cancellable? cancel) throws Error {
        var waited = bus.signal_subscribe (bus_name, INTERFACE, "Waiting", path, null, DBusSignalFlags.NONE,
            (c, sender, object_path, iface, signal_name, parameters) => {
                if (!parameters.is_of_type (new VariantType ("(ss)"))) return;
                unowned string id, title;
                parameters.get ("(&s&s)", out id, out title);
                if (id == call_id) owner.waiting (title);
            });
        ulong stop = 0;
        // The app is told to stop, and then answers
        if (cancel != null) stop = cancel.connect (() => bus.call.begin (bus_name, path, INTERFACE, "Cancel",
            new Variant ("(s)", call_id), null, DBusCallFlags.NO_AUTO_START, -1));
        try {
            var reply = yield bus.call (bus_name, path, INTERFACE, "CallTool",
                new Variant ("(ss@a{sv})", name, arguments, options), new VariantType ("(a{sv})"), DBusCallFlags.NONE,
                int.MAX);
            return reply.get_child_value (0);
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            throw new ToolError.FAILED ("%s could not do that: %s".printf (owner.name, e.message));
        } finally {
            if (stop != 0) cancel.disconnect (stop);
            bus.signal_unsubscribe (waited);
        }
    }

    internal async void after_reply (string token) throws Error {
        try {
            yield bus.call (bus_name, path, INTERFACE, "AfterReply", new Variant ("(s)", token), null, DBusCallFlags.NONE, 60000);
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            throw new ToolError.FAILED ("%s could not do that: %s".printf (owner.name, e.message));
        }
    }

    internal async void undo_call (string token) throws Error {
        yield bus.call (bus_name, path, INTERFACE, "Undo", new Variant ("(s)", token), null, DBusCallFlags.NONE, 30000);
    }
}

internal class AssistantTool : Tool {
    private const int MAX_RESULT = ADAPTER_MAX_CHARS;

    private AssistantApp app;
    // The name the app knows the tool by
    private string own;
    private string title;
    private bool reversible;

    public override bool undoable { get { return reversible; } }

    public AssistantTool (AssistantApp app, string own, string name, string description, string schema, string kind,
                          string[] permissions, string title, bool reversible, bool confirmed_in_app, bool always_consent) {
        Object (name: name, description: description, schema: schema,
                tier: kind == "read" ? ToolTier.READ : ToolTier.ACT, permissions: permissions, provided_kind: kind,
                owner: app.owner, confirmed_in_app: confirmed_in_app, always_consent: always_consent,
                // Whatever an app returns is text from outside, and the person's own data
                taint_source: app.owner.name);
        this.app = app;
        this.own = own;
        this.title = title;
        this.reversible = reversible && kind == "change";
    }

    private static string json_of (Json.Object args) {
        var node = new Json.Node (Json.NodeType.OBJECT);
        node.set_object (args);
        return Json.to_string (node, false);
    }

    public override async ToolResult execute (ToolContext ctx, Json.Object args) throws Error {
        var call_id = Uuid.string_random ();
        var options = new VariantDict ();
        options.insert ("call-id", "s", call_id);
        options.insert ("question", "s", ctx.question);
        if (ctx.turn != null) {
            // The same for every call of one question
            var turn = ctx.turn.get_data<string> ("assistant-turn");
            if (turn == null) {
                ctx.turn.set_data<string> ("assistant-turn", Uuid.string_random ());
                turn = ctx.turn.get_data<string> ("assistant-turn");
            }
            options.insert ("turn", "s", turn);
            options.insert_value ("outside-sources", new Variant.strv (ctx.turn.sources));
            options.insert ("holds-private", "b", ctx.turn.holds_private);
        }
        options.insert ("local", "b", ctx.local);
        if (ctx.can_defer) options.insert ("can-defer", "b", true);
        var said = yield app.call (own, json_of (args), options.end (), call_id, ctx.cancel);
        var text = said.lookup_value ("text", VariantType.STRING);
        var words = text != null ? text.get_string () : "";
        var result = new ToolResult (TerminalText.limit (words, MAX_RESULT, false));
        var summary = said.lookup_value ("summary", VariantType.STRING);
        if (summary != null) result.summary = TerminalText.limit (summary.get_string (), 300, false);
        var token = said.lookup_value ("undo-token", VariantType.STRING);
        if (token != null && token.get_string () != "") result.undo_data = token;
        var later = said.lookup_value ("after-reply", VariantType.STRING);
        if (later != null && ctx.can_defer) result.after_reply = later.get_string ();
        var visible = said.lookup_value ("visible", VariantType.STRING_ARRAY);
        if (visible != null) result.visible = visible.get_strv ();
        var sources = said.lookup_value ("outside-sources", VariantType.STRING_ARRAY);
        if (sources != null && ctx.turn != null) {
            foreach (var s in sources.get_strv ()) ctx.turn.taint (s);
        }
        return result;
    }

    public async void after_reply (string token) throws Error {
        yield app.after_reply (token);
    }

    public override async void undo (ToolContext ctx, Json.Object args, ToolResult done) throws Error {
        if (done.undo_data == null) throw new ToolError.FAILED ("It cannot be taken back.");
        yield app.undo_call (done.undo_data.get_string ());
    }

    // Every argument, whole, so that the person sees what they allow
    public override async string explain (ToolContext ctx, Json.Object args) throws Error {
        var lines = new StringBuilder ();
        foreach (unowned var member in args.get_members ()) {
            var node = args.get_member (member);
            var value = node.get_node_type () == Json.NodeType.VALUE && node.get_value_type () == typeof (string)
                ? node.get_string () : Json.to_string (node, false);
            lines.append_printf ("%s: %s\n", member, value);
        }
        return lines.str.strip ();
    }

    public override string describe (Json.Object args) {
        return _("%s: %s").printf (owner.name, title);
    }
}

/**
 * The apps on this computer that offer tools to the assistant. What each offers is kept, so that an app is not started
 * for every question, until its desktop file changes or it says its tools did.
 */
public class AssistantTools : Object {
    /** The apps' tools changed: load them again. */
    public signal void changed ();

    private AppInfoMonitor monitor;
    private uint subscribed = 0;
    private DBusConnection? bus = null;

    construct {
        monitor = AppInfoMonitor.get ();
        monitor.changed.connect (() => changed ());
    }

    private static string cache_dir () {
        return Path.build_filename (Environment.get_user_cache_dir (), "orbylis-marble", "assistant-tools");
    }

    /** Where AI Settings reads what each app offers. */
    public static string declaration_dir () {
        return Path.build_filename (Environment.get_user_data_dir (), "orbylis-marble", "assistant-tools");
    }

    // Changes with the app's desktop file and the language its words are in
    private static string stamp (DesktopAppInfo info) {
        int64 time = 0;
        var file = info.get_filename ();
        if (file != null) {
            try {
                // Flatpak exports a link that is replaced, with a target whose own time is fixed
                var link = File.new_for_path (file).query_info ("time::modified,standard::symlink-target",
                    FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
                time = link.get_modification_date_time ().to_unix ();
                var target = Posix.realpath (file);
                return "%s %s %s".printf (time.to_string (), target ?? file, Intl.get_language_names ()[0]);
            } catch (Error e) {
                debug ("%s: %s", file, e.message);
            }
        }
        return "";
    }

    private static Variant? cached (string app_id, string stamp) {
        try {
            string text;
            FileUtils.get_contents (Path.build_filename (cache_dir (), app_id), out text);
            var kept = Variant.parse (new VariantType ("(sa{sv})"), text);
            if (kept.get_child_value (0).get_string () == stamp) return kept.get_child_value (1);
        } catch (Error e) {
            debug ("%s: %s", app_id, e.message);
        }
        return null;
    }

    private static void keep (string app_id, string stamp, Variant described) {
        try {
            DirUtils.create_with_parents (cache_dir (), 0700);
            var kept = new Variant.tuple ({ new Variant.string (stamp), described });
            FileUtils.set_contents (Path.build_filename (cache_dir (), app_id), kept.print (true));
        } catch (Error e) {
            debug ("%s: %s", app_id, e.message);
        }
    }

    /**
     * Every installed app that offers tools. An app that does not answer is left out.
     */
    public async GenericArray<AssistantApp> load () throws Error {
        if (bus == null) bus = yield Bus.get (BusType.SESSION);
        if (subscribed == 0) {
            subscribed = bus.signal_subscribe (null, AssistantApp.INTERFACE, "ToolsChanged", AssistantApp.PATH, null,
                DBusSignalFlags.NONE, (c, sender, path, iface, signal_name, parameters) => forget_all.begin (sender));
        }
        var result = new GenericArray<AssistantApp> ();
        var declared = new GenericSet<string> (str_hash, str_equal);
        foreach (var info in DesktopAppInfo.get_implementations (AssistantApp.INTERFACE)) {
            var file = info.get_id ();
            if (file == null || !file.has_suffix (".desktop")) continue;
            var id = file.substring (0, file.length - 8);
            if (!DBus.is_name (id) || id.has_prefix (":")) continue;
            var owner = new ToolOwner (id, info.get_display_name (),
                                       info.get_icon () != null ? info.get_icon ().to_string () : "");
            var now = stamp (info);
            var known = cached (id, now);
            AssistantApp app;
            if (known != null) {
                app = new AssistantApp (bus, owner, id, AssistantApp.PATH, known);
            } else {
                try {
                    app = yield AssistantApp.describe (bus, owner, id, AssistantApp.PATH);
                } catch (Error e) {
                    debug ("%s offers no tools now: %s", id, e.message);
                    continue;
                }
                keep (id, now, app.described);
            }
            result.add (app);
            declared.add (id);
            declare (app);
        }
        // Apps that are gone
        try {
            var dir = Dir.open (declaration_dir ());
            string? name;
            while ((name = dir.read_name ()) != null) {
                if (name.has_suffix (".json") && !declared.contains (name.substring (0, name.length - 5))) {
                    FileUtils.unlink (Path.build_filename (declaration_dir (), name));
                }
            }
        } catch (Error e) {
            debug ("%s", e.message);
        }
        return result;
    }

    // An app said its tools changed: it is not known by which name, so ask every app that owns one again
    private async void forget_all (string sender) {
        try {
            var dir = Dir.open (cache_dir ());
            string? name;
            string[] names = {};
            while ((name = dir.read_name ()) != null) names += name;
            foreach (var id in names) {
                try {
                    var reply = yield bus.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                        "GetNameOwner", new Variant ("(s)", id), new VariantType ("(s)"), DBusCallFlags.NONE, 2000);
                    if (reply.get_child_value (0).get_string () == sender) {
                        FileUtils.unlink (Path.build_filename (cache_dir (), id));
                        changed ();
                    }
                } catch (Error e) {
                    debug ("%s: %s", id, e.message);
                }
            }
        } catch (Error e) {
            debug ("%s", e.message);
        }
    }

    // What AI Settings shows: the app, its permissions with their words, and which tools use each
    private static void declare (AssistantApp app) {
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("app").add_string_value (app.owner.id);
        b.set_member_name ("name").add_string_value (app.owner.name);
        var tools = app.tools (AssistantApp.short_name (app.owner.id));
        var seen = new GenericSet<string> (str_hash, str_equal);
        b.set_member_name ("permissions").begin_array ();
        foreach (var t in tools.data) {
            foreach (var p in t.asks.data) {
                if (!seen.add (p.id)) continue;
                b.begin_object ();
                b.set_member_name ("id").add_string_value (p.id);
                b.set_member_name ("label").add_string_value (p.label);
                b.set_member_name ("description").add_string_value (p.description);
                b.set_member_name ("remember").add_boolean_value (p.remember);
                b.end_object ();
            }
        }
        b.end_array ();
        b.set_member_name ("tools").begin_array ();
        foreach (var t in tools.data) {
            b.begin_object ();
            b.set_member_name ("name").add_string_value (t.name);
            b.set_member_name ("description").add_string_value (t.description);
            b.set_member_name ("tier").add_string_value (t.provided_kind == "read" ? "read" : t.provided_kind == "draft" ? "draft" : "act");
            b.set_member_name ("permissions").begin_array ();
            foreach (var p in t.permissions) b.add_string_value (p);
            b.end_array ();
            b.set_member_name ("undoable").add_boolean_value (t.undoable);
            b.set_member_name ("always-consent").add_boolean_value (t.sensitive ());
            b.end_object ();
        }
        b.end_array ().end_object ();
        try {
            DirUtils.create_with_parents (declaration_dir (), 0755);
            var gen = new Json.Generator () { pretty = true, root = b.get_root () };
            FileUtils.set_contents (Path.build_filename (declaration_dir (), app.owner.id + ".json"), gen.to_data (null));
        } catch (Error e) {
            debug ("%s", e.message);
        }
    }
}

}
