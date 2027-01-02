// The Ask panel as Orby uses it (org.orbylis.Marble.AskPanel1): who may ask, what is told before anything is read, tools
// run through the panel with its cards, and a closed panel. It needs a display: ask-export-test.sh finds one, or skips.
void check (bool ok, string what) {
    if (!ok) Test.fail_printf ("%s", what);
}

async void settle (uint ms = 200) {
    Timeout.add (ms, settle.callback);
    yield;
}

static DBusConnection connect_to_bus () throws Error {
    return new DBusConnection.for_address_sync (Environment.get_variable ("DBUS_SESSION_BUS_ADDRESS"),
        DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
}

static async Json.Object ask (DBusConnection from, string method, Variant? args = null) throws Error {
    var reply = yield from.call ("org.orbylis.marble.AskExportTest", "/org/orbylis/Marble/AskPanel",
        "org.orbylis.Marble.AskPanel1", method, args, new VariantType ("(s)"), DBusCallFlags.NONE, 10000);
    unowned string json;
    reply.get ("(&s)", out json);
    return Json.from_string (json).get_object ();
}

// The same panel as org.orbylis.AssistantTools1
static async Variant tools (DBusConnection from, string method, Variant args) throws Error {
    return yield from.call ("org.orbylis.marble.AskExportTest", "/org/orbylis/AssistantTools/Active",
        "org.orbylis.AssistantTools1", method, args, null, DBusCallFlags.NONE, 10000);
}

static Variant no_options () {
    return new VariantDict ().end ();
}

static Variant call_args (string turn, string name, string arguments, uint support = 2) {
    return new Variant ("(ssss^asbu)", turn, name, arguments, "tidy this up", new string[] {}, false, support);
}

int reads = 0;

async void run (Gtk.Application app) throws Error {
    var panel = new Marble.AskPanel () { hint = "About your letter", system_prompt = "You edit letters." };
    panel.context_func = (done) => {
        reads++;
        done ("Dear Sam, thank you.");
    };
    var registry = new Marble.ToolRegistry ();
    registry.add (new Marble.FuncTool ("document.read_outline", "The headings", "{\"type\":\"object\"}", Marble.ToolTier.READ,
        { "document.read" }, (ctx, args) => new Marble.ToolResult ("1. Greeting")));
    registry.add (new Marble.FuncTool ("document.replace_selection", "Replace the selection", "{\"type\":\"object\"}",
        Marble.ToolTier.DRAFT, { "document.write" }, (ctx, args) => new Marble.ToolResult ("Dear Sam, thanks."),
        (ctx, args, prepared) => {}));
    panel.use_tools (registry, "org.orbylis.marble.AskExportTest");
    panel.tools.log_func = null;

    var revealer = new Gtk.Revealer () { child = panel, reveal_child = true, transition_duration = 0 };
    var window = new Gtk.ApplicationWindow (app) { child = revealer, default_width = 400, default_height = 500 };
    window.present ();
    yield settle (800);

    var orby = connect_to_bus ();
    yield orby.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
        new Variant ("(su)", "org.orbylis.orby", 0), null, DBusCallFlags.NONE, -1);

    // Anyone else is refused
    var stranger = connect_to_bus ();
    try {
        yield ask (stranger, "Describe");
        check (false, "a stranger was answered");
    } catch (Error e) {
        check ("Only Orby" in e.message, e.message);
    }

    Variant[] refused = {
        new Variant.tuple ({ no_options () }), new Variant.tuple ({ no_options () }),
        new Variant ("(ss@a{sv})", "document.read_outline", "{}", no_options ()), new Variant ("(s)", "c1")
    };
    string[] methods = { "Describe", "GetContext", "CallTool", "Cancel" };
    for (var i = 0; i < methods.length; i++) {
        try {
            yield tools (stranger, methods[i], refused[i]);
            check (false, "a stranger was answered: " + methods[i]);
        } catch (Error e) {
            check ("Only Orby" in e.message, e.message);
        }
    }
    check (reads == 0, "a stranger read the context");
    yield tools (orby, "Describe", new Variant.tuple ({ no_options () }));
    yield tools (orby, "Cancel", new Variant ("(s)", "c1"));

    var about = yield ask (orby, "Describe");
    check (about.get_boolean_member ("open"), "the panel is not seen as open");
    check (about.get_string_member ("hint") == "About your letter", "hint");
    check (about.get_array_member ("tools").get_length () == 2, "tools");
    check (reads == 0, "describing read the context");

    var context = yield ask (orby, "Read");
    check (context.get_string_member ("context") == "Dear Sam, thank you." && reads == 1, "context");

    var outline = yield ask (orby, "CallTool", call_args ("q1", "document.read_outline", "{}"));
    check ("1. Greeting" in outline.get_string_member ("text"), "read tool");

    var waited = "";
    orby.signal_subscribe (null, "org.orbylis.Marble.AskPanel1", "Waiting", "/org/orbylis/Marble/AskPanel", null,
        DBusSignalFlags.NONE, (c, s, p, i, n, parameters) => {
            parameters.get ("(s)", out waited);
        });
    var draft = yield ask (orby, "CallTool", call_args ("q1", "document.replace_selection", "{}"));
    yield settle ();
    check (draft.get_int_member ("drafts") == 1, "no draft was made");
    check ("Nothing has changed" in draft.get_string_member ("text") || "nothing has changed" in draft.get_string_member ("text"),
           draft.get_string_member ("text"));
    check (waited == "Replace the selection", "Orby was not told to wait: " + waited);

    // A model that may only read gets no suggestion out of the app
    var small = yield ask (orby, "CallTool", call_args ("q2", "document.replace_selection", "{}", 1));
    check ("may only read" in small.get_string_member ("text"), small.get_string_member ("text"));

    revealer.reveal_child = false;
    yield settle (600);
    var closed = yield ask (orby, "Describe");
    check (!closed.get_boolean_member ("open"), "a closed panel is seen as open");
    try {
        yield ask (orby, "Read");
        check (false, "a closed panel was read");
    } catch (Error e) {
        check (reads == 1, "a closed panel was read");
    }
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/ask-export", () => {
        var loop = new MainLoop ();
        var app = new Gtk.Application ("org.orbylis.marble.AskExportTest", ApplicationFlags.DEFAULT_FLAGS);
        try {
            app.register ();
        } catch (Error e) {
            error ("%s", e.message);
        }
        run.begin (app, (obj, res) => {
            try {
                run.end (res);
            } catch (Error e) {
                Test.fail_printf ("%s", e.message);
            }
            loop.quit ();
        });
        loop.run ();
    });
    return Test.run ();
}
