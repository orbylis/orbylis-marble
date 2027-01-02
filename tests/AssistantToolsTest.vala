/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2027 Orbylis Desktop
 */

// Another app's tools over org.orbylis.AssistantTools1: found, described and called, with the consent each needs.
// Run by assistant-tools-test.sh, on a private bus where fake-provider.py is installed as com.example.Notes.

using Marble;

private static bool check_failed = false;

private static void check (bool ok, string what) {
    print ("%s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) check_failed = true;
}

private enum Press { ONCE, ALWAYS, NO }

private class Harness : Object {
    public ToolRunner runner;
    public ToolSettings settings = new ToolSettings ();
    public Press press = Press.ONCE;
    public int asked = 0;
    public bool offered_always = false;
    public string shown = "";
    public PendingCall? last = null;

    public Harness (ToolRegistry registry) {
        runner = new ToolRunner (new ModelsClient (), registry, "org.example.assistant", settings);
        runner.log_func = null;
        runner.card.connect ((call) => {
            last = call;
            // Asking is told by a change, after the card
            call.changed.connect (() => {
                if (call.state != CallState.ASKING) return;
                asked++;
                offered_always = call.offer_always_allow;
                shown = call.detail;
                Idle.add (() => {
                    if (press == Press.NO) {
                        call.reject ();
                        return false;
                    }
                    if (press == Press.ALWAYS && call.offer_always_allow) {
                        foreach (var p in call.tool.permissions) settings.set_choice (call.tool.owner.choice_id, p, Choice.ALLOW);
                    }
                    call.accept.begin (runner.gate.grant (call.id));
                    return false;
                });
            });
        });
    }

    public async string call (string name, string arguments = "{}") {
        asked = 0;
        shown = "";
        return yield runner.call_tool (name, arguments);
    }
}

private static async void run () throws Error {
    var tools = new AssistantTools ();
    var apps = yield tools.load ();
    check (apps.length == 1, "the app is found by its desktop file and started to describe itself");
    if (apps.length != 1) return;
    var app = apps[0];
    check (app.owner.name == "Example Notes", "its name is its desktop file's");

    var registry = new ToolRegistry ();
    var found = app.tools (AssistantApp.short_name (app.owner.id));
    foreach (var tool in found.data) registry.add (tool);
    var names = string.joinv (" ", registry.names ());
    check (names == "notes.search notes.add notes.delete_forever notes.send_note notes.chime notes.post_message notes.publish",
           "bad declarations are left out: " + names);
    check (registry.find ("notes.search").description.length < 700, "a long description is cut");
    check (FileUtils.test (Path.build_filename (AssistantTools.declaration_dir (), "com.example.Notes.json"), FileTest.EXISTS),
           "what it offers is declared for Settings");

    var h = new Harness (registry);
    h.runner.begin_turn ("find my notes");
    h.press = Press.NO;
    var said = yield h.call ("notes.search");
    check (h.asked == 1 && said.contains ("said no"), "a first read asks, and no means no");
    h.press = Press.ALWAYS;
    said = yield h.call ("notes.search");
    check (h.asked == 1 && h.offered_always && said.contains ("ran search"), "Always Allow is offered and runs it");
    check (said.has_prefix ("<outside-text source=\"Example Notes\">"), "what an app returns is outside text");
    check (h.runner.turn.holds_private, "and the person's own data");
    said = yield h.call ("notes.search");
    check (h.asked == 0 && said.contains ("ran search"), "then reading runs silently");
    said = yield h.call ("notes.search", "{\"text\":\"fail\"}");
    check (said.contains ("The notes are locked."), "an app's error reaches the model");

    // Outside text is in the turn now
    h.press = Press.ONCE;
    h.settings.set_choice ("assistant:com.example.Notes", "notes.write", Choice.ALLOW);
    yield h.call ("notes.add", "{\"text\":\"milk\"}");
    check (h.asked == 1 && !h.offered_always, "a change after outside text asks even when allowed");
    check (h.shown == "text: milk", "and shows what it would do: " + h.shown);

    // One that loses nothing stays allowed, and may wait until the reply is given
    h.runner.defers = true;
    yield h.call ("notes.chime");
    check (h.asked == 0, "a harmless change stays allowed after outside text");
    check (h.runner.has_deferred, "and waits for the reply");
    string log_before, log_after;
    FileUtils.get_contents (Environment.get_variable ("PROVIDER_LOG"), out log_before);
    yield h.runner.start_deferred ();
    FileUtils.get_contents (Environment.get_variable ("PROVIDER_LOG"), out log_after);
    check (!log_before.contains ("after later-1") && log_after.contains ("after later-1"), "then the app is told");
    h.runner.defers = false;
    yield h.call ("notes.chime");
    check (!h.runner.has_deferred, "nothing waits for a host that does not ask for it");

    h.runner.forget ();
    h.runner.begin_turn ("add milk");
    said = yield h.call ("notes.add", "{\"text\":\"milk\"}");
    check (h.asked == 0 && said.contains ("ran add"), "an allowed change in a clean turn runs");
    check (h.runner.last_action_title () == "Example Notes: Title of add", "and can be undone");
    yield h.runner.undo_last_action ();
    check (h.last.state == CallState.UNDONE, "undo reaches the app");

    foreach (var name in new string[] { "notes.delete_forever", "notes.send_note", "notes.post_message" }) {
        h.runner.begin_turn ("do it");
        h.press = Press.ALWAYS;
        yield h.call (name, "{\"text\":\"to bob\"}");
        var first = h.asked == 1 && !h.offered_always && h.shown == "text: to bob";
        yield h.call (name);
        check (first && h.asked == 1, name + " asks at every call, whatever was allowed");
    }

    h.runner.begin_turn ("publish");
    h.settings.set_choice ("assistant:com.example.Notes", "notes.share", Choice.ALLOW);
    yield h.call ("notes.publish");
    check (h.asked == 1 && !h.offered_always, "a permission that cannot be remembered asks every time");

    h.settings.set_choice ("assistant:com.example.Notes", "notes.read", Choice.NEVER);
    said = yield h.call ("notes.search");
    check (h.asked == 0 && said.has_prefix ("Not allowed"), "never is never");

    check (h.runner.tool_rules ().contains ("they decide"), "the model is not told it cannot send");

    // A small model only reads
    h.settings.set_choice ("assistant:com.example.Notes", "notes.read", Choice.ALLOW);
    h.runner.begin_turn ("add");
    said = yield h.runner.call_tool ("notes.add", "{}", ToolSupport.READ_ONLY);
    check (said.has_prefix ("Not allowed"), "a small model may not change");

    // The second time, what it offers is remembered and the app is not asked
    var log = Environment.get_variable ("PROVIDER_LOG");
    string before, after;
    FileUtils.get_contents (log, out before);
    var again = yield new AssistantTools ().load ();
    FileUtils.get_contents (log, out after);
    check (again.length == 1 && before == after, "the description is cached");
}

// The rules for tools the app itself registers are as they were
private static void in_app_rules () {
    var registry = new ToolRegistry ();
    var refused = false;
    try {
        registry.add (new FuncTool ("mail.send", "Send.", "{}", ToolTier.ACT, { "mail.write" },
                                    (ctx, args) => new ToolResult (), null, (ctx, args, done) => {}));
    } catch (Marble.ToolError e) {
        refused = true;
    } catch (Error e) {
    }
    check (refused, "an app's own Ask panel still has no send tool");
}

int main () {
    in_app_rules ();
    var loop = new MainLoop ();
    run.begin ((o, r) => {
        try {
            run.end (r);
        } catch (Error e) {
            check (false, e.message);
        }
        loop.quit ();
    });
    loop.run ();
    return check_failed ? 1 : 0;
}
