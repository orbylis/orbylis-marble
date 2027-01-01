/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

// Nothing the panel owns may hold a strong reference back to it, or a panel the app takes off screen is never freed. Vala
// gives one to a signal handler written as a lambda that uses a local variable, so such handlers are methods here, and what
// they need travels on the button.
internal class QuickAsk : Gtk.Button {
    public string question;
    public bool applies;
    public string? system;
    public bool? needs;

    public QuickAsk (string label) {
        Object (label: label);
    }
}

// What the panel puts in the app's registry in its own place: the panel's runner holds the registry, so the registry must not
// hold the panel. It is replaced when another panel takes the same registry.
internal class PanelProvider : Object, ContextProvider, AskUserProvider {
    private WeakRef panel;

    public PanelProvider (AskPanel panel) {
        this.panel = WeakRef (panel);
    }

    private AskPanel on_screen () throws ToolError {
        var p = (AskPanel?) panel.get ();
        if (p == null) throw new ToolError.FAILED ("The Ask panel is gone.");
        return p;
    }

    public async string read_context () throws Error {
        return on_screen ().context_text;
    }

    public async string read_selection () throws Error {
        return on_screen ().context_text;
    }

    public async string ask_user (string question, Cancellable? cancel) throws Error {
        return yield on_screen ().ask_user (question, cancel);
    }
}

/**
 * The Ask panel an Orbylis app uses for AI help: a question box, the answer as it arrives, and cards for what the model
 * wants to do.
 *
 * Neither the model nor the panel changes anything itself: every change goes through the tools the app registered in a
 * {@link Marble.ToolRegistry}, whose policy decides what runs. A suggestion's Accept button is the button of a Draft
 * tool's card and runs that tool's apply step.
 *
 * The model sees only the question and the text the app puts in {@link Marble.AskPanel.context_text}, and nothing is
 * sent until the person asks. The panel hides itself while AI is turned off.
 */
public class AskPanel : Gtk.Box, ContextProvider, AskUserProvider {
    /**
     * Hands the panel the text a question is about.
     *
     * @param text the context, or an empty string when there is none
     */
    public delegate void ContextDone (string text);
    /**
     * Reads the context at the moment a question is asked, so that nothing is read earlier.
     *
     * @param done to be called once with the text
     */
    public delegate void ContextFunc (ContextDone done);

    /** How the model should behave in this app, for example "You rewrite text. Reply with the new text only." */
    public string system_prompt { get; set; default = ""; }
    /** The text the question is about, for example the selection. Empty when there is none. */
    public string context_text { get; set; default = ""; }
    /**
     * The label of the button that takes a suggestion ("Replace", "Insert") when no tools are registered; "Use This"
     * when empty.
     *
     * Deprecated: apps should register tools with {@link Marble.AskPanel.use_tools}.
     */
    public string accept_label { get; set; default = ""; }
    /**
     * Set when {@link Marble.AskPanel.context_text} is outside text, such as a message or a web page: a turn that read
     * it gets no standing permissions and nothing in it vouches for an address. Null for text the person wrote or
     * selected.
     */
    public string? context_source { get; set; default = null; }
    /**
     * The addresses and names the app knows are in view with the context text, such as a message's sender and
     * recipients.
     */
    public string[] context_known { get; set; default = {}; }
    /** Shown in the question box while it is empty; "Ask…" when not set. */
    public string hint { get; set; default = ""; }
    /** When set, it supplies {@link Marble.AskPanel.context_text} at the moment of each question. */
    public ContextFunc? context_func { get; set; default = null; }
    /**
     * The panel only answers questions: its words are never turned into a draft, whatever {@link
     * Marble.AskPanel.draft_tool} says.
     */
    public bool read_only { get; set; default = false; }
    /** What runs the app's tools for this panel; null until {@link Marble.AskPanel.use_tools} is called. */
    public ToolRunner? tools { get; private set; default = null; }
    /**
     * The Draft tool that an answer given only in words becomes a suggestion for, for example
     * document.replace_selection, so that every model ends in the same Accept card. Null for none.
     */
    public string? draft_tool { get; set; default = null; }
    /** The argument of {@link Marble.AskPanel.draft_tool} that takes the answer's text. */
    public string draft_arg { get; set; default = "text"; }
    /**
     * Whether the question being asked is about a selection. An app's {@link Marble.AskPanel.context_func} reads it to
     * decide what to hand over: the selection, or something wider.
     */
    public bool needs_selection { get; private set; default = false; }
    /** The panel is about a selection: with none, it says so instead of asking. */
    public bool needs_context { get; set; default = false; }
    /** Said when a question needs a selection and there is none; "Select something first." when empty. */
    public string no_context_message { get; set; default = ""; }

    /**
     * Gives the panel the app's tools.
     *
     * The panel also answers for the core permissions the app has no provider for: reading the context text and the
     * selection, and the clarifying question the model may ask.
     *
     * @param registry the app's tools
     * @param app_id names the app in the person's tool settings and in Activity
     * @param draft_tool sets {@link Marble.AskPanel.draft_tool}
     * @param draft_arg sets {@link Marble.AskPanel.draft_arg}
     */
    public void use_tools (ToolRegistry registry, string app_id, string? draft_tool = null, string draft_arg = "text") {
        tools = new ToolRunner (client, registry, app_id);
        this.draft_tool = draft_tool;
        this.draft_arg = draft_arg;
        tools.card.connect (show_card);
        // The panel answers for the core pack where the app has nothing better: the text the person chose to share, and the
        // clarifying question the model may ask
        var provider = new PanelProvider (this);
        registry.provide ("ui.read", provider);
        // The app's own provider stays; an earlier panel's does not
        foreach (var permission in new string[] { "context.read", "selection.read" }) {
            var current = registry.provider_for (permission);
            if (current == null || current is PanelProvider) registry.provide (permission, provider);
        }
    }

    public async string read_context () throws Error {
        return context_text;
    }

    public async string read_selection () throws Error {
        return context_text;
    }

    private SourceFunc? answer_waiter = null;
    private string typed_answer = "";

    // The model asked the person something: the question shows, and what they type next is the answer (not a new question)
    public async string ask_user (string question, Cancellable? cancel) throws Error {
        status.label = question;
        status.visible = true;
        var before = entry.placeholder_text;
        entry.placeholder_text = _("Your answer…");
        entry.text = "";
        answer_waiter = ask_user.callback;
        ulong stop = 0;
        if (cancel != null) stop = cancel.connect (() => submit_answer (""));
        yield;
        if (cancel != null && stop != 0) cancel.disconnect (stop);
        entry.placeholder_text = before;
        status.visible = false;
        return typed_answer;
    }

    private void submit_answer (string text) {
        typed_answer = text;
        if (answer_waiter != null) {
            var w = (owned) answer_waiter;
            answer_waiter = null;
            Idle.add ((owned) w);
        }
    }

    /** The app's ID, under which the person's model choices are kept. Defaults to the application's own. */
    public string app_id { get; set; default = ""; }

    /**
     * Set while what is asked about is private, such as a private browser window or encrypted mail: the model service
     * then refuses every model outside this computer, whatever the person agreed to.
     */
    public bool private_content {
        get { return client.private_content; }
        set { client.private_content = value; }
    }

    private ModelPrefs prefs {
        get {
            if (prefs_cache == null) {
                var id = app_id;
                if (id == "") {
                    var app = GLib.Application.get_default ();
                    id = app != null && app.application_id != null ? app.application_id : "unknown";
                }
                prefs_cache = new ModelPrefs (id);
                prefs_cache.changed.connect (refresh_when_available);
            }
            return prefs_cache;
        }
    }


    // The few places GTK 3 (Granite 6) and GTK 4 (Granite 9) differ. The rest of this file is shared, so the two builds
    // cannot drift apart. GTK4 is defined by the GTK 4 build.
    internal static void put (Gtk.Box box, Gtk.Widget widget) {
#if GTK4
        box.append (widget);
#else
        box.pack_start (widget, false, true, 0);
#endif
    }

    internal static void css (Gtk.Widget widget, string name) {
#if GTK4
        widget.add_css_class (name);
#else
        widget.get_style_context ().add_class (name);
#endif
    }

    internal static void put_button (Gtk.Box box, Gtk.Widget widget) {
#if GTK4
        box.append (widget);
#else
        box.pack_start (widget, false, false, 0);
        widget.show ();
#endif
    }

    internal static void remove_all (Gtk.Box box) {
#if GTK4
        Gtk.Widget? c;
        while ((c = box.get_first_child ()) != null) box.remove (c);
#else
        foreach (var c in box.get_children ()) box.remove (c);
#endif
    }

    private static void put_chip (Gtk.FlowBox box, Gtk.Widget widget) {
#if GTK4
        box.append (widget);
#else
        box.insert (widget, -1);
#endif
    }

    private static void remove_chips (Gtk.FlowBox box) {
#if GTK4
        Gtk.Widget? c;
        while ((c = box.get_first_child ()) != null) box.remove (c);
#else
        foreach (var c in box.get_children ()) box.remove (c);
#endif
    }

    internal static Gtk.ScrolledWindow make_scroller (Gtk.Widget child) {
#if GTK4
        var scroll = new Gtk.ScrolledWindow () { child = child };
#else
        var scroll = new Gtk.ScrolledWindow (null, null);
        scroll.add (child);
#endif
        scroll.min_content_height = 72;
        scroll.max_content_height = 360;
        scroll.propagate_natural_height = true;
        scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
        return scroll;
    }

    // The stack takes the room that is left
    private static void put_filling (Gtk.Box box, Gtk.Widget widget) {
#if GTK4
        box.append (widget);
#else
        box.pack_start (widget, true, true, 0);
#endif
    }

    private static Gtk.Widget make_icon (string name) {
#if GTK4
        return new Gtk.Image.from_icon_name (name) { halign = Gtk.Align.START, pixel_size = 24 };
#else
        return new Gtk.Image.from_icon_name (name, Gtk.IconSize.DND) { halign = Gtk.Align.START, pixel_size = 24 };
#endif
    }

    private ModelsClient client = new ModelsClient ();
    private ChatModel? model = null;
    private Cancellable? cancel = null;

    private Gtk.Stack stack;
    private Gtk.Entry entry;
    private ModelPicker picker;
    private GenericArray<ChatModel> models = new GenericArray<ChatModel> ();
    private ModelPrefs? prefs_cache = null;
    private Gtk.Box quick_groups;
    private Gtk.FlowBox quick;
    private Gtk.TextView answer;
    private Gtk.Box answer_box;
    private Gtk.Button done_button;
    private Gtk.Button accept_button;
    private Gtk.Button reject_button;
    private Gtk.Box cards;
    private int card_count = 0;
    private Gtk.Label status;
    private Gtk.Label placeholder_title;
    private Gtk.Label placeholder_text;
    private Gtk.Button placeholder_button;
    private Gtk.ProgressBar install_progress;
    private bool service_missing = false;
    private bool applies = true;
    private string? system_override = null;
    /**
     * The person took the suggestion. Emitted only when no tools are registered.
     *
     * Deprecated: with {@link Marble.AskPanel.use_tools} the tools' cards decide.
     *
     * @param text the answer, without a surrounding code fence
     */
    public signal void accepted (string text);
    /**
     * The person dismissed the suggestion. Emitted only when no tools are registered.
     *
     * Deprecated: with {@link Marble.AskPanel.use_tools} the tools' cards decide.
     */
    public signal void rejected ();

    private bool? needs_override = null;

    /** Creates a panel with no tools and no context. */
    public AskPanel () {
        Object (orientation: Gtk.Orientation.VERTICAL, spacing: 8);
        build ();
        notify["hint"].connect (() => entry.placeholder_text = hint != "" ? hint : _("Ask…"));
        notify["accept-label"].connect (() => accept_button.label = accept_label != "" ? accept_label : _("Use This"));
        accept_button.label = _("Use This");
        entry.placeholder_text = _("Ask…");
        // With AI turned off the panel is not there at all
        AiGate.get_default ().bind_property ("available", this, "visible", BindingFlags.SYNC_CREATE);
        // ... and it asks the service for nothing until the gate says AI is on (a Flatpak learns that a moment after start)
        AiGate.get_default ().notify["available"].connect (refresh_when_available);
        refresh_when_available ();
#if GTK4
        // Orby may work with this panel while it is open
        map.connect (() => AskExport.add (this));
#endif
    }

    /**
     * Replaces the one-click questions under the box, such as "Shorten" or "Fix grammar".
     *
     * @param labels each is both the button's label and the question asked
     */
    public void set_quick_asks (string[] labels) {
        clear_quick_asks ();
        foreach (var label in labels) add_quick_ask (label, label);
    }

    /** Removes all the one-click questions. */
    public void clear_quick_asks () {
        AskPanel.remove_all (quick_groups);
        quick = new_chip_box ();
        put (quick_groups, quick);
        quick.visible = true;
        quick_groups.visible = false;
    }

    /**
     * Starts a group of one-click questions under a heading; those added afterwards belong to it.
     *
     * @param heading what the group is about, such as "Whole presentation"
     */
    public void add_quick_group (string heading) {
        var label = new Gtk.Label (heading) { xalign = 0, margin_top = 4 };
        css (label, "marble-model");
        label.visible = true;
        put (quick_groups, label);
        quick = new_chip_box ();
        quick.visible = true;
        put (quick_groups, quick);
    }

    /**
     * Adds a one-click action that the app carries out itself: pressing it emits {@link Marble.AskPanel.quick_action}.
     *
     * @param label the button's text
     * @param id names the action
     */
    public void add_quick_action (string label, string id) {
        var b = new QuickAsk (label) { question = id };
        css (b, "marble-chip");
        b.clicked.connect (quick_acted);
        b.visible = true;
        put_chip (quick, b);
        quick_groups.visible = true;
    }

    /**
     * Adds a choice, off to begin with, to the group of quick actions being filled, such as "Make pictures for picture
     * slides". The app reads it when one of its actions is pressed.
     */
    public Gtk.CheckButton add_quick_option (string label) {
        var check = new Gtk.CheckButton.with_label (label);
        css (check, "marble-model");
        check.visible = true;
        put (quick_groups, check);
        quick_groups.visible = true;
        return check;
    }

    private void quick_acted (Gtk.Button button) {
        quick_action (((QuickAsk) button).question, entry.text.strip ());
    }

    /**
     * A one-click action was pressed.
     *
     * @param id the action's name
     * @param typed what is in the question box
     */
    public signal void quick_action (string id, string typed);

    /**
     * Adds a one-click question.
     *
     * @param label the button's text
     * @param question what is asked
     * @param applies false when the answer is only for reading, such as an explanation: it is not offered for accepting
     * or drafted
     * @param system a system prompt to use instead of {@link Marble.AskPanel.system_prompt}
     * @param needs whether the question needs a selection; null follows {@link Marble.AskPanel.needs_context}
     */
    public void add_quick_ask (string label, string question, bool applies = true, string? system = null, bool? needs = null) {
        var b = new QuickAsk (label) { question = question, applies = applies, system = system, needs = needs };
        css (b, "marble-chip");
        b.clicked.connect (quick_asked);
        b.visible = true;
        put_chip (quick, b);
        quick_groups.visible = true;
    }

    private void quick_asked (Gtk.Button button) {
        var b = (QuickAsk) button;
        ask (b.question, b.applies, b.system, b.needs);
    }

    /**
     * Asks a question about the current context, as when the app offers a ready question in a menu. Does nothing while
     * an answer is still coming.
     *
     * @param question what is asked
     * @param applies false when the answer is only for reading
     * @param system a system prompt to use instead of {@link Marble.AskPanel.system_prompt}
     * @param needs whether the question needs a selection; null follows {@link Marble.AskPanel.needs_context}
     */
    public void ask (string question, bool applies = true, string? system = null, bool? needs = null) {
        entry.text = question;
        this.applies = applies;
        this.system_override = system;
        this.needs_override = needs;
        run.begin (question);
    }

    /**
     * Tells the person something about the suggestion, for example that it was not taken because the text changed.
     *
     * @param text the message
     */
    public void notice (string text) {
        status.label = text;
        status.visible = true;
    }

    /** Removes the answer, the status line and the tool cards. */
    public void clear () {
        answer.buffer.text = "";
        answer_box.visible = false;
        status.visible = false;
        AskPanel.remove_all (cards);
        card_count = 0;
    }

    private void show_card (PendingCall call) {
        var card = new ToolCard (call, tools.gate, tools.settings, tools.app_id);
        AskPanel.put (cards, card);
        card_count++;
        card.visible = true;
#if GTK4
        if (orby_cancel != null) call.changed.connect (tell_orby);
#endif
    }

#if GTK4
    private string? orby_turn = null;
    private Cancellable? orby_cancel = null;

    private void tell_orby (PendingCall call) {
        if (call.state == CallState.ASKING || call.state == CallState.PREPARED) AskExport.tell_waiting (call.title);
    }

    internal unowned string[] permissions_of (string name) {
        return tools.registry.find (name).permissions;
    }

    // What Orby may know before anything is asked: no content
    internal void describe_for_orby (Json.Builder b) {
        b.set_member_name ("hint").add_string_value (hint);
        b.set_member_name ("system").add_string_value (system_prompt);
        b.set_member_name ("private").add_boolean_value (private_content);
        b.set_member_name ("tools").begin_array ();
        if (tools != null) {
            foreach (var name in tools.registry.names ()) {
                var tool = tools.registry.find (name);
                if (read_only && tool.tier != ToolTier.READ) continue;
                if (tools.settings.choice_for (tools.app_id, tool) == Choice.NEVER) continue;
                b.begin_object ();
                b.set_member_name ("name").add_string_value (tool.name);
                b.set_member_name ("description").add_string_value (tool.description);
                b.set_member_name ("schema").add_string_value (tool.schema);
                b.set_member_name ("tier").add_string_value (tool.tier.to_string ());
                b.end_object ();
            }
        }
        b.end_array ();
    }

    private async void read_context_now () {
        needs_selection = false;
        if (context_func == null) return;
        string got = "";
        SourceFunc resume = read_context_now.callback;
        context_func ((t) => {
            got = t;
            Idle.add ((owned) resume);
        });
        yield;
        context_text = got;
    }

    internal async void read_for_orby (Json.Builder b) {
        // A question in the panel itself has its context already
        if (cancel == null) yield read_context_now ();
        b.set_member_name ("context").add_string_value (context_text);
        b.set_member_name ("source").add_string_value (context_source ?? "");
        // Read after the context: an app marks what it just read as private
        b.set_member_name ("private").add_boolean_value (private_content);
    }

    internal async string call_for_orby (string turn, string name, string arguments, string question, string[] sources,
                                         bool holds_private, ToolSupport support) throws IOError {
        if (tools == null) throw new IOError.NOT_SUPPORTED ("This panel has no tools.");
        if (cancel != null || orby_cancel != null) throw new IOError.BUSY ("The Ask panel is busy with a question of its own.");
        var tool = tools.registry.find (name);
        if (tool != null && read_only && tool.tier != ToolTier.READ) {
            throw new IOError.PERMISSION_DENIED ("This panel only answers questions.");
        }
        var mine = new Cancellable ();
        orby_cancel = mine;
        if (turn != orby_turn) {
            orby_turn = turn;
            AskPanel.remove_all (cards);
            card_count = 0;
            answer_box.visible = false;
            status.visible = false;
            tools.visible_source = context_source;
            tools.known_values = context_known;
            tools.begin_turn (question, context_text);
        }
        // What Orby's question has read from outside counts here too
        foreach (var s in sources) tools.turn.taint (s);
        if (holds_private) tools.turn.hold_private ();
        var text = yield tools.call_tool (name, arguments, support, mine);
        orby_cancel = null;

        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("text").add_string_value (text);
        b.set_member_name ("drafts").add_int_value (tools.turn.drafts);
        b.set_member_name ("private").add_boolean_value (tools.turn.holds_private);
        b.set_member_name ("sources").begin_array ();
        foreach (var s in tools.turn.sources) b.add_string_value (s);
        b.end_array ();
        b.end_object ();
        return new Json.Generator () { root = b.get_root () }.to_data (null);
    }

    internal void cancel_for_orby () {
        if (orby_cancel != null) orby_cancel.cancel ();
    }
#endif

    private static bool styled = false;

    // Colours come from the theme (currentColor with some transparency), so one sheet serves light and dark
    internal static void load_style () {
        if (styled) return;
        styled = true;
        var provider = new Gtk.CssProvider ();
        var sheet = """
            .marble-ask { padding: 14px 14px 12px 14px; }
            .marble-ask .marble-title { font-weight: 700; font-size: 1.15em; }
            .marble-ask .marble-model { font-size: 0.85em; opacity: 0.65; }
            .marble-ask entry { min-height: 34px; border-radius: 8px; }
            .marble-ask flowboxchild { padding: 0; }
            .marble-ask button.marble-chip {
                min-height: 0; padding: 4px 12px; border-radius: 999px; border: none; box-shadow: none;
                background: alpha(currentColor, 0.08); font-size: 0.92em;
            }
            .marble-ask button.marble-chip:hover { background: alpha(currentColor, 0.15); }
            .marble-ask button.marble-chip:active { background: alpha(currentColor, 0.22); }
            .marble-ask .marble-answer {
                background: alpha(currentColor, 0.05); border: 1px solid alpha(currentColor, 0.12); border-radius: 10px;
            }
            .marble-ask .marble-answer textview, .marble-ask .marble-answer textview text { background: transparent; color: inherit; }
            .marble-ask .marble-status { opacity: 0.75; }
            .marble-ask .marble-card {
                background: alpha(currentColor, 0.05); border: 1px solid alpha(currentColor, 0.12); border-radius: 10px;
                padding: 10px 12px;
            }
            .marble-ask .marble-card-read { background: transparent; border-color: transparent; padding: 2px 4px; opacity: 0.8; }
            .marble-ask .marble-card-title { font-weight: 600; }
            .marble-ask .marble-card-note { opacity: 0.8; font-size: 0.92em; }
            .marble-ask .marble-card-change {
                background: alpha(currentColor, 0.06); border-radius: 8px; padding: 8px 10px; font-weight: 600;
            }
            .marble-ask .marble-card-warning { font-weight: bold; font-size: 0.95em; color: @warning_color; }
            .marble-ask .marble-note {
                background: alpha(currentColor, 0.05); border: 1px solid alpha(currentColor, 0.12); border-radius: 10px;
                padding: 14px;
            }
            .marble-ask .marble-note-title { font-weight: 700; }
            .marble-ask .marble-note-text { opacity: 0.8; }
        """;
#if GTK4
        provider.load_from_string (sheet);
        Gtk.StyleContext.add_provider_for_display (Gdk.Display.get_default (), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
#else
        // GTK 3's CSS has no currentColor in alpha (); the theme's text colour does the same job
        try {
            provider.load_from_data (sheet.replace ("currentColor", "@theme_fg_color"), -1);
        } catch (Error e) {
            warning ("Marble style: %s", e.message);
        }
        Gtk.StyleContext.add_provider_for_screen (Gdk.Screen.get_default (), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
#endif
    }

    private void build () {
        load_style ();
        css (this, "marble-ask");
        spacing = 12;
        // The entry below wants all the width there is. Without this the panel says so to its parents, and a closed
        // Gtk.Revealer around it takes that width from the window (the strip found in Terminal, Lectern, Cellmere).
        hexpand = false;

        var title = new Gtk.Label (_("Ask")) { xalign = 0 };
        css (title, "marble-title");
        picker = new ModelPicker () { halign = Gtk.Align.START };
        picker.picked.connect (on_model_picked);
        var heading = new Gtk.Box (VERTICAL, 2);
        put (heading, title);
        put (heading, picker);

        // The send button lives inside the box, and becomes Stop while an answer is coming
        entry = new Gtk.Entry () { hexpand = true, secondary_icon_name = "go-next-symbolic", secondary_icon_activatable = true };
        entry.activate.connect (submit);
#if GTK4
        entry.icon_press.connect ((pos) => submit ());
#else
        entry.icon_press.connect ((pos, event) => submit ());
#endif
        entry.changed.connect (update_buttons);

        quick_groups = new Gtk.Box (VERTICAL, 6) { visible = false };
        quick = new_chip_box ();
        put (quick_groups, quick);

        status = new Gtk.Label ("") { xalign = 0, wrap = true, visible = false };
        css (status, "marble-status");

        answer = new Gtk.TextView () {
            editable = false,
            cursor_visible = false,
            wrap_mode = WORD_CHAR,
            top_margin = 10,
            bottom_margin = 10,
            left_margin = 12,
            right_margin = 12
        };
        // Grows with the answer up to a limit, then scrolls
        var scroll = make_scroller (answer);
        var card = new Gtk.Box (VERTICAL, 0);
        css (card, "marble-answer");
        put (card, scroll);

        // Words only (an explanation, or a model with no tools): the answer is read, then done
        done_button = new Gtk.Button.with_label (_("Done"));
        css (done_button, "flat");
        done_button.clicked.connect (() => clear ());
        // The old flow (no tools registered): Use This / Dismiss around the answer
        accept_button = new Gtk.Button.with_label ("");
        css (accept_button, "suggested-action");
        accept_button.clicked.connect (() => {
            accepted (get_answer ());
            clear ();
        });
        reject_button = new Gtk.Button.with_label (_("Dismiss"));
        css (reject_button, "flat");
        reject_button.clicked.connect (() => {
            rejected ();
            clear ();
        });
        var decide = new Gtk.Box (HORIZONTAL, 6) { halign = END };
        put (decide, reject_button);
        put (decide, accept_button);
        put (decide, done_button);
        answer_box = new Gtk.Box (VERTICAL, 10) { visible = false };
        put (answer_box, card);
        put (answer_box, decide);
        // What the model wants to do, one card for each call
        cards = new Gtk.Box (VERTICAL, 8);

        var ask_page = new Gtk.Box (VERTICAL, 12);
        put (ask_page, entry);
        put (ask_page, quick_groups);
        put (ask_page, status);
        put (ask_page, answer_box);
        put (ask_page, cards);

        // Nothing to ask yet: a short note and one button, sized for a narrow pane
        placeholder_title = new Gtk.Label ("") { xalign = 0, wrap = true };
        css (placeholder_title, "marble-note-title");
        placeholder_text = new Gtk.Label ("") { xalign = 0, wrap = true };
        css (placeholder_text, "marble-note-text");
        placeholder_button = new Gtk.Button.with_label (_("Open AI Settings")) { halign = START, margin_top = 4 };
        placeholder_button.clicked.connect (on_placeholder_button);
        install_progress = new Gtk.ProgressBar () { visible = false, margin_top = 12 };
        var note = new Gtk.Box (VERTICAL, 6);
        css (note, "marble-note");
        put (note, make_icon ("dialog-information-symbolic"));
        put (note, placeholder_title);
        put (note, placeholder_text);
        put (note, placeholder_button);
        var placeholder_box = new Gtk.Box (VERTICAL, 0);
        put (placeholder_box, note);
        put (placeholder_box, install_progress);

        stack = new Gtk.Stack () { vexpand = true, vhomogeneous = false };
        stack.add_named (ask_page, "ask");
        stack.add_named (placeholder_box, "placeholder");
        put (this, heading);
        put_filling (this, stack);
#if !GTK4
        // GTK 3 widgets start hidden: show them all, then hide again what starts hidden
        // The answer box's own children must be shown before it is marked: show_all () does not go into a no_show_all widget,
        // and without this the answer and its Done button never appear when the box is shown later
        answer_box.show_all ();
        quick_groups.no_show_all = true;
        status.no_show_all = true;
        answer_box.no_show_all = true;
        install_progress.no_show_all = true;
        show_all ();
        quick.show ();
        quick_groups.visible = false;
        status.visible = false;
        answer_box.visible = false;
        install_progress.visible = false;
#endif
        update_buttons ();
    }

    private static Gtk.FlowBox new_chip_box () {
        return new Gtk.FlowBox () {
            selection_mode = NONE,
            max_children_per_line = 4,
            homogeneous = false,
            column_spacing = 6,
            row_spacing = 6
        };
    }

    private void submit () {
        if (answer_waiter != null) {
            var text = entry.text.strip ();
            entry.text = "";
            submit_answer (text);
            return;
        }
        if (cancel != null) {
            cancel.cancel ();
        } else {
            ask_typed ();
        }
    }

    private void ask_typed () {
        applies = true;
        system_override = null;
        needs_override = null;
        run.begin (entry.text);
    }

    private string get_answer () {
        Gtk.TextIter start, end;
        answer.buffer.get_bounds (out start, out end);
        return strip_fence (answer.buffer.get_text (start, end, false));
    }

    /**
     * Removes the code fence around a model's answer, with its language line, and the surrounding white space.
     *
     * @param text the answer
     * @return the text inside the fence, or the trimmed text when there is no fence
     */
    public static string strip_fence (string text) {
        var t = text.strip ();
        if (t.has_prefix ("```") && t.has_suffix ("```") && t.length > 6) {
            var inner = t.substring (3, t.length - 6);
            var nl = inner.index_of_char ('\n');
            // The first line is the language tag, if any
            if (nl >= 0 && !inner.substring (0, nl).contains (" ")) inner = inner.substring (nl + 1);
            return inner.strip ();
        }
        return t;
    }

    private void update_buttons () {
        var busy = cancel != null;
        entry.secondary_icon_name = busy ? "process-stop-symbolic" : "go-next-symbolic";
        entry.secondary_icon_tooltip_text = busy ? _("Stop") : _("Ask");
        entry.secondary_icon_sensitive = busy || entry.text.strip () != "";
    }

    // The refreshes the panel starts on its own wait for the gate; one the person asks for (a question) goes ahead
    private void refresh_when_available () {
        if (AiGate.get_default ().available) refresh_model.begin ();
    }

    // Finds the models to offer and the one to ask, and says so when there is none
    private async void refresh_model () {
        try {
            prefs.reload ();
            models = yield client.list_models ();
            // The person's choice for this app, when it is still installed and the app may use it; otherwise the first
            // model that stays on this computer
            ChatModel? pick = null;
            var chosen = prefs.chosen_model ();
            foreach (var m in models.data) {
                if (chosen != null && m.id == chosen && prefs.allows (m)) pick = m;
            }
            if (pick == null) {
                foreach (var m in models.data) {
                    if (pick == null && m.is_local) pick = m;
                }
            }
            model = pick ?? models[0];
            service_missing = false;
            var device = model.is_local ? yield client.loaded_device () : null;
            // A model that is not in memory yet still says where it will run
            if (device != null && model.device == "") model.device = device;
            picker.set_models (models, model, prefs);
            // A small model says so: it can be wrong, and text inside what it reads can mislead it
            picker.tooltip_text = model.small
                ? _("A small model. It can be wrong, and text inside what it reads can mislead it. It only answers in words.")
                : null;
            stack.visible_child_name = "ask";
        } catch (ModelsError.DISABLED e) {
            // AI was turned off while the panel was open
            model = null;
            AiGate.get_default ().refresh ();
        } catch (ModelsError.NO_MODEL e) {
            model = null;
            service_missing = false;
            placeholder_title.label = _("Get a Model");
            placeholder_text.label = _("Ask runs on a model that lives on this computer. Install one in AI Settings.");
            stack.visible_child_name = "placeholder";
        } catch (Error e) {
            model = null;
            service_missing = true;
            placeholder_title.label = _("Turn on AI");
            placeholder_text.label = _("The model service is not running. Open AI Settings to check it.");
            stack.visible_child_name = "placeholder";
        }
    }

    /** Opens the list of models. */
    public void show_model_list () {
        picker.open ();
    }

    /** The popover that lists the models. */
    public Gtk.Popover model_popover {
        get { return picker.list_popover; }
    }

    private void on_model_picked (ChatModel picked) {
        prefs.choose_model (picked.id);
        model = picked;
        picker.set_models (models, model, prefs);
    }

    // A model that runs outside this computer needs the person's agreement before anything is sent to it, unless they said
    // not to ask again for this app. The sheet says exactly what would leave.
    private async bool agreed_to_send (string context) {
        if (!prefs.allows (model)) {
            status.label = _("This app is set not to use models that leave this computer.");
            status.visible = true;
            return false;
        }
        if (!prefs.needs_consent (model)) return true;
        string[] items = { _("Your question") };
        if (context.strip () != "") {
            items += ngettext ("The text you chose: %d character", "The text you chose: %d characters",
                               (ulong) context.char_count ()).printf (context.char_count ());
        }
        var name = Environment.get_application_name () ?? prefs.app_id;
        var asked = model;
        bool yes = false;
        SourceFunc resume = agreed_to_send.callback;
        var sheet = new ConsentSheet (root_window (), asked, name, items);
        sheet.answered.connect ((agreed, remember) => {
            yes = agreed;
            if (remember) prefs.remember_consent (asked.origin);
            Idle.add ((owned) resume);
        });
        sheet.present ();
        yield;
        return yes;
    }

    private Gtk.Window? root_window () {
#if GTK4
        return get_root () as Gtk.Window;
#else
        return get_toplevel () as Gtk.Window;
#endif
    }

    private void on_placeholder_button () {
        try {
            AppInfo.launch_default_for_uri ("settings://system/ai", null);
        } catch (Error e) {
            warning ("Could not open the AI settings: %s", e.message);
        }
        // Come back to look again once they return
        Timeout.add_seconds (3, () => {
            refresh_model.begin ();
            return Source.REMOVE;
        });
    }

    /** Whether a question is being answered or a job is running. */
    public bool busy { get { return cancel != null; } }

    /**
     * Starts work the app does itself by asking the model, perhaps many times: the question box's button becomes Stop,
     * and the person is asked first if the model is not on this computer.
     *
     * Every job that starts is ended with {@link Marble.AskPanel.end_job}.
     *
     * @param context all that will be sent to the model, as the consent sheet counts it
     * @return cancelled when the person presses Stop, or null when the job cannot start
     */
    public async Cancellable? begin_job (string context) {
        if (cancel != null) return null;
        if (model == null) {
            yield refresh_model ();
            if (model == null) return null;
        }
        cancel = new Cancellable ();
        update_buttons ();
        client.app_id = prefs.app_id;
        if (!model.is_local && !(yield agreed_to_send (context))) {
            cancel = null;
            update_buttons ();
            return null;
        }
        client.consent_given = !model.is_local;
        clear ();
        if (tools != null) {
            tools.visible_source = context_source;
            tools.known_values = context_known;
            tools.begin_turn ("", context);
        }
        return cancel;
    }

    /** Says how far a job or a tool has got. */
    public void progress (string text) {
        notice (text);
    }

    /**
     * Asks the model the person chose, during a job or from a tool that is running for a question.
     *
     * @param system how the model should behave
     * @param user what is asked
     * @param schema the shape the answer must have; the caller still checks what comes back
     */
    public async Json.Object ask_model_json (string? system, string user, Json.Object schema) throws Error {
        if (model == null || cancel == null) throw new ToolError.FAILED ("No question is being answered.");
        cancel.set_error_if_cancelled ();
        return yield client.ask_json (model, system, user, schema, cancel);
    }

    /** Like {@link Marble.AskPanel.ask_model_json}, for an answer in words. */
    public async string ask_model (string? system, string user) throws Error {
        if (model == null || cancel == null) throw new ToolError.FAILED ("No question is being answered.");
        cancel.set_error_if_cancelled ();
        return yield client.ask (model, system, user, null, cancel);
    }

    /**
     * Shows the card of a draft tool for what a job worked out.
     *
     * @param tool_name the draft tool
     * @param args its arguments
     */
    public async void draft (string tool_name, Json.Object args) throws Error {
        if (tools == null) throw new ToolError.FAILED ("This panel has no tools.");
        status.visible = false;
        yield tools.draft_call (tool_name, args, cancel);
    }

    /** Shows words a job made that are only for reading. */
    public void show_answer (string text) {
        status.visible = false;
        answer.buffer.text = text;
        answer_box.visible = true;
        accept_button.visible = false;
        reject_button.visible = false;
        done_button.visible = true;
    }

    /**
     * Ends a job.
     *
     * @param message said in the status line, such as why it failed; null to leave it clear
     */
    public void end_job (string? message = null) {
        cancel = null;
        update_buttons ();
        if (message != null) {
            notice (message);
        } else {
            status.visible = false;
        }
    }

    private async void run (string question) {
        var q = question.strip ();
        if (q == "" || cancel != null) return;
        if (model == null) {
            yield refresh_model ();
            if (model == null) return;
        }
        cancel = new Cancellable ();
        update_buttons ();
        needs_selection = needs_override ?? needs_context;
        if (context_func != null) {
            // The app answers when it has read the context; the Idle keeps the answer from racing the yield
            string got = "";
            SourceFunc resume = run.callback;
            context_func ((t) => {
                got = t;
                Idle.add ((owned) resume);
            });
            yield;
            context_text = got;
        }
        if (needs_selection && context_text.strip () == "") {
            status.label = no_context_message != "" ? no_context_message : _("Select something first.");
            status.visible = true;
            answer_box.visible = false;
            cancel = null;
            update_buttons ();
            return;
        }
        answer.buffer.text = "";
        AskPanel.remove_all (cards);
        card_count = 0;
        answer_box.visible = true;
        var legacy = tools == null;
        var takeable = legacy && applies && !read_only;
        accept_button.sensitive = false;
        accept_button.visible = takeable;
        reject_button.visible = takeable;
        done_button.visible = !takeable;
        status.label = _("Thinking…");
        status.visible = true;

        client.app_id = prefs.app_id;
        var prompt = context_text != "" ? "%s\n\n---\n%s".printf (q, context_text) : q;
        if (!model.is_local && !(yield agreed_to_send (context_text))) {
            answer_box.visible = false;
            cancel = null;
            update_buttons ();
            return;
        }
        // What the person just agreed to (or agreed to for good) rides along on this one request
        client.consent_given = !model.is_local;
        try {
            ModelsClient.DeltaFunc show_piece = (piece) => {
                status.visible = false;
                Gtk.TextIter end;
                answer.buffer.get_end_iter (out end);
                answer.buffer.insert (ref end, piece, -1);
            };
            string text;
            if (tools != null) {
                tools.visible_source = context_source;
                tools.known_values = context_known;
                text = yield tools.run (model, system_override ?? system_prompt, q, context_text, show_piece, cancel);
            } else {
                text = yield client.ask (model, system_override ?? system_prompt, prompt, show_piece, cancel);
            }
            status.visible = false;
            accept_button.sensitive = text.strip () != "";
            if (text.strip () == "" && card_count == 0) {
                status.label = _("The model gave no answer.");
                status.visible = true;
            }
            // An answer in words that is meant to go into the document becomes a suggestion through the app's draft tool, so it
            // ends in the same card (with the same Accept) whichever model answered. A model that already drafted needs no help.
            if (tools != null && draft_tool != null && applies && !read_only && text.strip () != ""
                && tools.turn.drafts == 0 && tools.turn.acts == 0) {
                var made = yield tools.draft_from_text (draft_tool, draft_arg, strip_fence (text));
                // The card shows the text, so the answer box is not shown twice
                if (made != null) answer_box.visible = false;
            }
        } catch (IOError.CANCELLED e) {
            status.label = _("Stopped.");
            status.visible = true;
            accept_button.sensitive = get_answer ().strip () != "";
        } catch (ModelsError.UNAVAILABLE e) {
            answer_box.visible = false;
            yield refresh_model ();
        } catch (Error e) {
            answer_box.visible = false;
            status.label = e.message;
            status.visible = true;
        }
        cancel = null;
        update_buttons ();
    }
}

}
