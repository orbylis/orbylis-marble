/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2027 Orbylis Desktop
 */

#if GTK4
namespace Marble {

/**
 * The open Ask panel as org.orbylis.AssistantTools1, at /org/orbylis/AssistantTools/Active on the app's own bus name:
 * what the person is looking at, and the panel's tools. Nothing is read until GetContext is called, and every tool runs
 * through the panel's own runner, so its policy and cards apply.
 */
[DBus (name = "org.orbylis.AssistantTools1")]
internal class AssistantExport : Object {
    // The call that is running, for its Waiting signal and Cancel
    private string running_id = "";
    private WeakRef running = WeakRef (null);
    private DBusConnection connection;

    public signal void tools_changed ();
    public signal void waiting (string call_id, string title);

    public AssistantExport (DBusConnection connection) {
        this.connection = connection;
    }

    // Any program on the bus can reach the app: only Orby is answered
    private async void check (BusName sender) throws DBusError {
        yield require_assistant (connection, sender, "Only Orby may use this app's tools.");
    }

    [DBus (visible = false)]
    public void tell_waiting (string title) {
        if (running_id != "") waiting (running_id, title);
    }

    private static HashTable<string, Variant> dict () {
        return new HashTable<string, Variant> (str_hash, str_equal);
    }

    private static Json.Object parse (string json) throws IOError {
        try {
            return Json.from_string (json).get_object ();
        } catch (Error e) {
            throw new IOError.FAILED (e.message);
        }
    }

    // A permission's id in the contract's letters: a folder's permission holds its path
    private static string id_of (string permission) {
        var result = new StringBuilder ();
        unichar c;
        for (var i = 0; permission.get_next_char (ref i, out c);) {
            result.append_unichar (c < 128 && (c.isalnum () || c == '.' || c == '-') ? c.tolower () : '_');
        }
        return result.len > 40 ? result.str.substring (0, 40) : result.str;
    }

    private static string label_of (string permission) {
        var domain = permission.split (":", 2)[0].split (".", 2)[0];
        var reads = ToolPolicy.is_read_permission (permission);
        switch (domain) {
            case "document": return reads ? _("Read your document") : _("Change your document");
            case "mail": return reads ? _("Read your mail") : _("Write mail");
            case "page": return reads ? _("Read the web page") : _("Change how the page is shown");
            case "terminal": return reads ? _("Read the terminal") : _("Use the terminal");
            case "selection": return reads ? _("Read your selection") : _("Change your selection");
            case "context": return _("Read what you have open");
            case "files": return reads ? _("Read your files") : _("Change your files");
            case "calendar": return reads ? _("Read your calendar") : _("Change your calendar");
            case "tasks": return reads ? _("Read your tasks") : _("Change your tasks");
            default: return reads ? _("Read from this app") : _("Make changes in this app");
        }
    }

    public async HashTable<string, Variant> describe (HashTable<string, Variant> options, BusName sender)
        throws DBusError, IOError {
        yield check (sender);
        var result = dict ();
        result["version"] = new Variant.uint32 (1);
        var panel = AskExport.open_panel ();
        result["available"] = new Variant.boolean (panel != null);
        if (panel == null) return result;
        var b = new Json.Builder ();
        b.begin_object ();
        panel.describe_for_orby (b);
        b.end_object ();
        var about = b.get_root ().get_object ();

        Variant[] tools = {};
        Variant[] permissions = {};
        var seen = new GenericSet<string> (str_hash, str_equal);
        foreach (var node in about.get_array_member ("tools").get_elements ()) {
            var t = node.get_object ();
            var name = t.get_string_member ("name");
            var tier = t.get_string_member ("tier");
            var kind = tier == "read" ? "read" : tier == "draft" ? "draft" : "change";
            string[] ids = {};
            foreach (var p in panel.permissions_of (name)) {
                var id = id_of (p);
                ids += id;
                if (!seen.add (id)) continue;
                var one = new VariantDict ();
                one.insert ("id", "s", id);
                one.insert ("label", "s", label_of (p));
                one.insert ("description", "s", _("While the Ask panel is open."));
                one.insert ("remember", "b", true);
                permissions += one.end ();
            }
            var tool = new VariantDict ();
            tool.insert ("name", "s", name);
            tool.insert ("title", "s", t.get_string_member ("description"));
            tool.insert ("description", "s", t.get_string_member ("description"));
            tool.insert ("input-schema", "s", t.get_string_member ("schema"));
            tool.insert ("kind", "s", kind);
            tool.insert_value ("permissions", new Variant.strv (ids));
            // The panel's own card asks for a suggestion or a change
            tool.insert ("confirmed-in-app", "b", kind != "read");
            tools += tool.end ();
        }
        result["tools"] = new Variant.array (VariantType.VARDICT, tools);
        result["permissions"] = new Variant.array (VariantType.VARDICT, permissions);
        result["private"] = new Variant.boolean (about.get_boolean_member ("private"));
        return result;
    }

    public async HashTable<string, Variant> get_context (HashTable<string, Variant> options, BusName sender)
        throws DBusError, IOError {
        yield check (sender);
        var panel = AskExport.open_panel ();
        if (panel == null) throw new IOError.NOT_FOUND ("The Ask panel is closed.");
        var b = new Json.Builder ();
        b.begin_object ();
        yield panel.read_for_orby (b);
        b.end_object ();
        var shared = b.get_root ().get_object ();
        var result = dict ();
        result["text"] = new Variant.string (shared.get_string_member ("context"));
        result["source"] = new Variant.string (shared.get_string_member ("source"));
        result["private"] = new Variant.boolean (shared.get_boolean_member ("private"));
        result["instructions"] = new Variant.string (panel.system_prompt);
        return result;
    }

    private static string word (HashTable<string, Variant> options, string key) {
        var v = options[key];
        return v != null && v.is_of_type (VariantType.STRING) ? v.get_string () : "";
    }

    public async HashTable<string, Variant> call_tool (string name, string arguments, HashTable<string, Variant> options,
                                                       BusName sender) throws DBusError, IOError {
        yield check (sender);
        var panel = AskExport.open_panel ();
        if (panel == null) throw new IOError.NOT_FOUND ("The Ask panel is closed.");
        var sources = options["outside-sources"];
        var private_ = options["holds-private"];
        running = WeakRef (panel);
        running_id = word (options, "call-id");
        var said = parse (yield panel.call_for_orby (word (options, "turn"), name, arguments, word (options, "question"),
            sources != null && sources.is_of_type (VariantType.STRING_ARRAY) ? sources.get_strv () : new string[0],
            private_ != null && private_.is_of_type (VariantType.BOOLEAN) && private_.get_boolean (), ToolSupport.FULL));
        running_id = "";
        var result = dict ();
        result["text"] = new Variant.string (said.get_string_member ("text"));
        string[] from = {};
        foreach (var s in said.get_array_member ("sources").get_elements ()) from += s.get_string ();
        result["outside-sources"] = new Variant.strv (from);
        result["private"] = new Variant.boolean (said.get_boolean_member ("private"));
        return result;
    }

    // Suggestions and changes are taken back in the panel, on their cards
    public async void undo (string undo_token, BusName sender) throws DBusError, IOError {
        yield check (sender);
        throw new IOError.NOT_SUPPORTED ("Undo this in the app.");
    }

    public async void cancel (string call_id, BusName sender) throws DBusError, IOError {
        yield check (sender);
        var panel = (AskPanel?) running.get ();
        if (panel != null && call_id == running_id) panel.cancel_for_orby ();
    }
}

}
#endif
