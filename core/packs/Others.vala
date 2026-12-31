/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

// ---- calendar and tasks (Evolution Data Server) ----

/** The person's events and tasks. Times are ISO 8601 text. */
public interface CalendarProvider : Object {
    /** The events between two times. */
    public abstract async string list_events (string from, string to) throws Error;
    /** Free time of at least the given length between two times. */
    public abstract async string find_free_time (int minutes, string from, string to) throws Error;
    /** The open tasks. */
    public abstract async string list_tasks () throws Error;
    /**
     * Adds an event.
     *
     * @return an identifier that {@link Marble.CalendarProvider.remove_item} accepts
     */
    public abstract async string add_event (string title, string start, string end, string calendar) throws Error;
    /**
     * Adds a task.
     *
     * @return an identifier that {@link Marble.CalendarProvider.remove_item} accepts
     */
    public abstract async string add_task (string title, string due) throws Error;
    /** Removes an event or task that was added. */
    public abstract async void remove_item (string id) throws Error;
}

/**
 * Tools on the calendar and tasks: calendar.list_events, calendar.find_free_time and tasks.list read;
 * calendar.add_event and tasks.add act and can be undone.
 */
public class CalendarPack : ToolPack {
    public override string id { get { return "calendar"; } }
    /** Names of tools this app cannot do; they are not registered. */
    public string[] exclude { get; set; default = {}; }

    private void add (ToolRegistry registry, Tool tool) throws ToolError {
        foreach (var e in exclude) {
            if (e == tool.name) return;
        }
        registry.add (tool);
    }

    public override void register_tools (ToolRegistry registry) throws ToolError {
        var range = "{\"type\":\"object\",\"properties\":{\"from\":{\"type\":\"string\"},\"to\":{\"type\":\"string\"}},\"required\":[\"from\",\"to\"]}";
        var events = new CalendarTool ("calendar.list_events", "List the person's calendar events between two times (ISO 8601).", range, ToolTier.READ, { "calendar.read" });
        events.taint_source = "the calendar";
        add (registry, events);
        add (registry, new CalendarTool ("calendar.find_free_time", "Find free time of a given length between two times.",
            "{\"type\":\"object\",\"properties\":{\"minutes\":{\"type\":\"integer\"},\"from\":{\"type\":\"string\"},\"to\":{\"type\":\"string\"}},\"required\":[\"minutes\",\"from\",\"to\"]}",
            ToolTier.READ, { "calendar.read" }));
        var tasks = new CalendarTool ("tasks.list", "List the person's open tasks.", "{\"type\":\"object\",\"properties\":{}}", ToolTier.READ, { "tasks.read" });
        tasks.taint_source = "the task list";
        add (registry, tasks);
        var add_event = new CalendarTool ("calendar.add_event", "Add an event to a calendar.",
            "{\"type\":\"object\",\"properties\":{\"title\":{\"type\":\"string\"},\"start\":{\"type\":\"string\"},\"end\":{\"type\":\"string\"},\"calendar\":{\"type\":\"string\"}},\"required\":[\"title\",\"start\",\"end\"]}",
            ToolTier.ACT, { "calendar.write" });
        add_event.watched = { "calendar" };
        add (registry, add_event);
        add (registry, new CalendarTool ("tasks.add", "Add a task.",
            "{\"type\":\"object\",\"properties\":{\"title\":{\"type\":\"string\"},\"due\":{\"type\":\"string\"}},\"required\":[\"title\"]}",
            ToolTier.ACT, { "tasks.write" }));
    }
}

class CalendarTool : Tool {
    public override bool undoable { get { return tier == ToolTier.ACT; } }

    public CalendarTool (string name, string description, string schema, ToolTier tier, string[] permissions) {
        Object (name: name, description: description, schema: schema, tier: tier, permissions: permissions);
    }

    private static string str (Json.Object a, string key, bool required = true) throws ToolError {
        if (!a.has_member (key)) {
            if (required) throw new ToolError.BAD_ARGUMENTS ("%s is missing".printf (key));
            return "";
        }
        return a.get_string_member (key);
    }

    public override async ToolResult execute (ToolContext ctx, Json.Object args) throws Error {
        var cal = (CalendarProvider) ctx.capability (permissions[0]);
        switch (name) {
            case "calendar.list_events":
                return new ToolResult (yield cal.list_events (str (args, "from"), str (args, "to")));
            case "calendar.find_free_time":
                if (!args.has_member ("minutes")) throw new ToolError.BAD_ARGUMENTS ("minutes is missing");
                return new ToolResult (yield cal.find_free_time ((int) args.get_int_member ("minutes"), str (args, "from"), str (args, "to")));
            case "tasks.list":
                return new ToolResult (yield cal.list_tasks ());
            case "calendar.add_event":
                var id = yield cal.add_event (str (args, "title"), str (args, "start"), str (args, "end"), str (args, "calendar", false));
                var r = new ToolResult ("Added.");
                r.undo_data = new Variant.string (id);
                return r;
            default:
                var tid = yield cal.add_task (str (args, "title"), str (args, "due", false));
                var rt = new ToolResult ("Added.");
                rt.undo_data = new Variant.string (tid);
                return rt;
        }
    }

    public override async void undo (ToolContext ctx, Json.Object args, ToolResult done) throws Error {
        if (done.undo_data == null) throw new ToolError.FAILED ("It cannot be taken back.");
        yield ((CalendarProvider) ctx.capability (permissions[0])).remove_item (done.undo_data.get_string ());
    }

    private static string word (Json.Object args, string key) {
        var node = args.get_member (key);
        return node != null && node.get_value_type () == typeof (string) ? node.get_string () : "";
    }

    // An ISO 8601 time as a person reads it; a date alone stays a date, and anything else is shown as given
    private static string moment (string text) {
        var day = text.length == 10;
        // GLib wants the seconds, which a model often leaves out
        var full = day ? text + "T00:00:00" : text;
        if (full.length >= 16 && (full.length == 16 || full[16] != ':')) full = full.substring (0, 16) + ":00" + full.substring (16);
        var time = new DateTime.from_iso8601 (full, new TimeZone.local ());
        return time == null ? text : time.to_local ().format (day ? "%a %-d %b %Y" : "%a %-d %b %Y %H:%M");
    }

    public override string describe (Json.Object args) {
        switch (name) {
            case "calendar.list_events": return _("Look at your calendar");
            case "calendar.find_free_time": return _("Look for free time");
            case "tasks.list": return _("Look at your tasks");
            case "calendar.add_event":
                // The person has to see when, not only what, before they allow it
                return _("Add \"%s\" to your calendar, %s to %s").printf (word (args, "title"), moment (word (args, "start")), moment (word (args, "end")));
            default:
                var due = word (args, "due");
                return due == "" ? _("Add the task \"%s\"").printf (word (args, "title"))
                    : _("Add the task \"%s\", due %s").printf (word (args, "title"), moment (due));
        }
    }
}

// ---- page (the WebKit wrapper) and terminal (the ghostty-gtk wrapper) ----

/** The web page that is open. */
public interface PageProvider : Object {
    /** The text of the page. */
    public abstract async string read_text () throws Error;
    /** The text selected on the page. */
    public abstract async string read_selection () throws Error;
    /** The links on the page. */
    public abstract async string find_links () throws Error;
    /** Shows a translation of the page that the person accepted. */
    public abstract async void show_translation (string text) throws Error;
}

/**
 * Tools on the open page: page.read_text, page.read_selection and page.find_links read; page.translate suggests a
 * translation. There are no browsing actions.
 */
public class PagePack : ToolPack {
    public override string id { get { return "page"; } }

    public override void register_tools (ToolRegistry registry) throws ToolError {
        var none = "{\"type\":\"object\",\"properties\":{}}";
        foreach (var t in new PageTool[] {
                new PageTool ("page.read_text", "Read the text of the page that is open.", none, ToolTier.READ, { "page.read" }),
                new PageTool ("page.read_selection", "Read the text selected on the page.", none, ToolTier.READ, { "page.read" }),
                new PageTool ("page.find_links", "List the links on the page.", none, ToolTier.READ, { "page.read" }) }) {
            t.taint_source = "the web page";
            registry.add (t);
        }
        var tr = new PageTool ("page.translate", "Translate text from the page and show it for the person to accept.",
            "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"language\":{\"type\":\"string\"}},\"required\":[\"text\"]}",
            ToolTier.DRAFT, { "page.write" });
        tr.accept_label = _("Show Translation");
        registry.add (tr);
    }
}

class PageTool : Tool {
    public PageTool (string name, string description, string schema, ToolTier tier, string[] permissions) {
        Object (name: name, description: description, schema: schema, tier: tier, permissions: permissions);
    }

    public override async ToolResult execute (ToolContext ctx, Json.Object args) throws Error {
        var page = (PageProvider) ctx.capability (permissions[0]);
        switch (name) {
            case "page.read_text": return new ToolResult (yield page.read_text ());
            case "page.read_selection":
                var s = yield page.read_selection ();
                return new ToolResult (s != "" ? s : "Nothing is selected.");
            case "page.find_links": return new ToolResult (yield page.find_links ());
            default:
                if (!args.has_member ("text")) throw new ToolError.BAD_ARGUMENTS ("text is missing");
                var r = new ToolResult ("Ready.");
                r.preview = args.get_string_member ("text");
                return r;
        }
    }

    public override async void apply (ToolContext ctx, Json.Object args, ToolResult prepared) throws Error {
        yield ((PageProvider) ctx.capability ("page.write")).show_translation (args.get_string_member ("text"));
    }

    public override string describe (Json.Object args) {
        switch (name) {
            case "page.read_text": return _("Read the page");
            case "page.read_selection": return _("Read the selection on the page");
            case "page.find_links": return _("Look at the links on the page");
            default: return _("Translate text from the page");
        }
    }
}

/** The text of the terminal. */
public interface TerminalProvider : Object {
    /** The output of the last command. */
    public abstract async string read_last_output () throws Error;
    /** The selected text. */
    public abstract async string read_selection () throws Error;
}

/** Tools on the terminal: terminal.read_last_output and terminal.read_selection. Nothing here runs a command. */
public class TerminalPack : ToolPack {
    public override string id { get { return "terminal"; } }

    public override void register_tools (ToolRegistry registry) throws ToolError {
        var none = "{\"type\":\"object\",\"properties\":{}}";
        var last = new TerminalTool ("terminal.read_last_output", "Read the output of the last command in the terminal.", none, ToolTier.READ, { "terminal.read" });
        last.taint_source = "the terminal";
        registry.add (last);
        var sel = new TerminalTool ("terminal.read_selection", "Read the text selected in the terminal.", none, ToolTier.READ, { "terminal.read" });
        sel.taint_source = "the terminal";
        registry.add (sel);
    }
}

class TerminalTool : Tool {
    public TerminalTool (string name, string description, string schema, ToolTier tier, string[] permissions) {
        Object (name: name, description: description, schema: schema, tier: tier, permissions: permissions);
    }

    public override async ToolResult execute (ToolContext ctx, Json.Object args) throws Error {
        var term = (TerminalProvider) ctx.capability ("terminal.read");
        if (name == "terminal.read_last_output") return new ToolResult (yield term.read_last_output ());
        var s = yield term.read_selection ();
        return new ToolResult (s != "" ? s : "Nothing is selected.");
    }

    public override string describe (Json.Object args) {
        return name == "terminal.read_last_output" ? _("Read the last command's output") : _("Read the selection in the terminal");
    }
}

}
