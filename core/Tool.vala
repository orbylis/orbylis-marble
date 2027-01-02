/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/** What a tool gives back. */
public class ToolResult : Object {
    /** What the model is told. */
    public string text { get; set; default = ""; }
    /** For a draft tool: what the card shows for the person to accept or turn down. */
    public string preview { get; set; default = ""; }
    /**
     * Values the person can see, which may be used in later calls without being pointed out (the real sender of a
     * message).
     */
    public string[] visible { get; set; default = {}; }
    /** What the tool needs to take its action back. */
    public Variant? undo_data { get; set; default = null; }
    /** Set when the tool has not done it yet: it waits until the reply has been given. For apps' tools offered over D-Bus. */
    public string after_reply { get; set; default = ""; }
    /** What the card says after the tool ran, such as "Replaced 12 words". */
    public string summary { get; set; default = ""; }

    /** For a draft tool: a picture or a recording the card shows or plays before the person accepts it. */
    public File? media { get; set; default = null; }
    /** The content type of {@link Marble.ToolResult.media}, such as "image/png" or "audio/wav". */
    public string media_type { get; set; default = ""; }

    /**
     * For a draft tool that can't make its suggestion until a model is installed: the model's identifier. The card offers
     * to download it in place of Accept, and asks the tool again once it is there (the tool must offer {@link
     * Marble.Tool.retry}).
     */
    public string needed_model { get; set; default = ""; }
    /** What the person is told the needed model is, such as "FLUX.2 Klein 4B (6.5 GB)". */
    public string needed_model_name { get; set; default = ""; }

    /** Makes a result with the text the model is told. */
    public ToolResult (string text = "") {
        Object (text: text);
    }
}

/** The app a tool belongs to when it is not the one running it: a tool offered over org.orbylis.AssistantTools1. */
public class ToolOwner : Object {
    /** The app's ID. */
    public string id { get; construct; }
    /** What the person calls the app. */
    public string name { get; construct; }
    /** The app's icon, as {@link GLib.Icon.to_string} writes it; empty when it has none. */
    public string icon { get; construct; }

    /** A running call now waits for the person to do something in the app. */
    public signal void waiting (string title);

    /** Makes the owner of an app's tools. */
    public ToolOwner (string id, string name, string icon = "") {
        Object (id: id, name: name, icon: icon);
    }

    /** The name the person's choices about this app's tools are kept under. */
    public string choice_id { owned get { return "assistant:" + id; } }
}

/** A permission an app defines for its tools: what the person is asked to allow. */
public class PermissionInfo : Object {
    /** The permission's id. */
    public string id { get; construct; }
    /** A few words, as the consent dialog shows it. */
    public string label { get; construct; }
    /** What allowing it means. */
    public string description { get; construct; }
    /** Whether the person may allow it for good. */
    public bool remember { get; construct; }

    /** Makes a permission. */
    public PermissionInfo (string id, string label, string description, bool remember) {
        Object (id: id, label: label, description: description, remember: remember);
    }
}

/** What a tool's handler gets instead of direct access to mail, files or the network: only what the tool declared. */
public class ToolContext : Object {
    /** The app running the tool. */
    public string app_id { get; construct; }
    /** The tool being run. */
    public Tool tool { get; construct; }
    /** Cancelled when the person stops the question. */
    public Cancellable? cancel { get; construct; }
    /** What the question has read so far; null outside a question (accepting or undoing later). */
    public TurnState? turn { get; set; default = null; }
    /** Whether the tool may leave its work until the reply has been given. */
    public bool can_defer { get; set; default = false; }
    /** Whether the result stays on the person's own computers. */
    public bool local { get; set; default = false; }
    /** What the person asked. */
    public string question { get; set; default = ""; }
    private ToolRegistry registry;

    /** Makes the context for one call of a tool. */
    public ToolContext (ToolRegistry registry, string app_id, Tool tool, Cancellable? cancel = null) {
        Object (app_id: app_id, tool: tool, cancel: cancel);
        this.registry = registry;
    }

    /**
     * The object that stands for a permission, such as a message store for mail.read.
     *
     * Throws {@link Marble.ToolError.DENIED} when the tool did not declare the permission, and {@link
     * Marble.ToolError.FAILED} when the app provides nothing for it.
     */
    public Object capability (string permission) throws ToolError {
        if (!tool.declares (permission)) {
            throw new ToolError.DENIED ("%s did not declare %s.".printf (tool.name, permission));
        }
        var found = registry.provider_for (permission);
        if (found == null) {
            throw new ToolError.FAILED ("This app gives no %s to its tools.".printf (permission));
        }
        return found;
    }
}

/**
 * One thing a model may ask an app to do.
 *
 * An app registers its own tool with a {@link Marble.FuncTool}, or a subclass when the work is asynchronous. {@link
 * Marble.ToolPolicy} decides whether a call runs.
 */
public abstract class Tool : Object {
    /** The tool's name, lowercase, such as "document.outline". */
    public string name { get; construct; }
    /** What the tool does, as the model is told. */
    public string description { get; construct; }
    /** The arguments as a JSON schema object, as text. */
    public string schema { get; construct; }
    /** How much the tool can do. */
    public ToolTier tier { get; construct; }
    /** The permissions the tool declares. */
    public string[] permissions { get; construct; }
    /** The label of the Accept button on a draft card, such as "Replace Selection"; empty means "Accept". */
    public string accept_label { get; set; default = ""; }
    /**
     * Names of arguments holding things the person must be able to see (recipients, a calendar): a value not seen in
     * the turn is pointed out on the card.
     */
    public string[] watched { get; construct set; default = {}; }
    /**
     * Set when the result is text from outside (a message, a page, terminal output); names where it comes from and
     * taints the turn.
     */
    public string? taint_source { get; construct set; default = null; }
    /**
     * Act tools that change no data and may run without a card: the volume, the player, opening an app, a web search.
     * It still asks when the person chose so, and where {@link Marble.ToolPolicy.decide} says.
     */
    public bool immediate { get; construct set; default = false; }
    /** Set when what the tool reads is public, such as a web search: it is outside text, but not the person's data. */
    public bool public_source { get; construct set; default = false; }
    /** Gives the card its own look and layout ("settings": what changes, from and to); empty for the ordinary card. */
    public string card_style { get; set; default = ""; }
    /** Cleared while the tool has nothing to work on: the model is then not told of it. */
    public bool offered { get; set; default = true; }
    /**
     * Draft tools only: the card offers Try Again, which runs {@link Marble.Tool.execute} once more, for suggestions
     * that come out differently each time, such as a generated picture.
     */
    public bool retry { get; set; default = false; }
    /** Set for a tool of another app, which the person is asked about under that app's name. */
    public ToolOwner? owner { get; construct set; default = null; }
    /** Another app's tools: the permissions as that app describes them. */
    public GenericArray<PermissionInfo> asks { get; set; default = new GenericArray<PermissionInfo> (); }
    /** Another app's tools: "read", "draft" (opens something the person finishes) or "change". */
    public string provided_kind { get; construct set; default = ""; }
    /** Another app's tools: the person is asked at every call, whatever they allowed before. */
    public bool always_consent { get; construct set; default = false; }
    /** Another app's tools: the app asks the person itself before it acts. */
    public bool confirmed_in_app { get; construct set; default = false; }
    /**
     * Another app's tools: a change that loses nothing and can be undone, such as starting a song. Always Allow holds for it
     * after outside text too.
     */
    public bool harmless { get; construct set; default = false; }

    /**
     * Whether every call has to be allowed: sending, paying, running a command, deleting for good and the like, by the
     * tool's words or because the app says so.
     */
    public bool sensitive () {
        if (always_consent || ToolPolicy.is_never (name)) return true;
        foreach (var p in permissions) {
            if (ToolPolicy.is_never (p)) return true;
        }
        return false;
    }

    /** Whether the person may allow this tool for good. */
    public bool can_remember () {
        if (sensitive () || asks.length < permissions.length) return false;
        foreach (var a in asks.data) {
            if (!a.remember) return false;
        }
        return true;
    }

    /** The name the person's choices about this tool are kept under: the app's own, unless it is another app's. */
    public string choice_app (string app_id) {
        return owner != null ? owner.choice_id : app_id;
    }

    /** Whether the action can be taken back. An app's own act tool must be undoable. */
    public virtual bool undoable { get { return false; } }

    /** Whether the tool declared a permission. A permission for a folder also covers what is below it. */
    public bool declares (string permission) {
        foreach (var p in permissions) {
            if (p == permission) return true;
            // files:/home/me declares everything below it
            var colon = p.index_of_char (':');
            if (colon > 0 && permission.has_prefix (p + "/") && permission.has_prefix (p.substring (0, colon + 1))) return true;
        }
        return false;
    }

    /**
     * Runs the tool. A read tool returns what was asked for, a draft tool prepares a suggestion and changes nothing,
     * and an act tool does the action.
     */
    public abstract async ToolResult execute (ToolContext ctx, Json.Object args) throws Error;

    /**
     * Draft tools only: does what accepting the suggestion means. Runs only when the person presses Accept.
     *
     * @param prepared what {@link Marble.Tool.execute} returned
     */
    public virtual async void apply (ToolContext ctx, Json.Object args, ToolResult prepared) throws Error {
        throw new ToolError.FAILED ("%s has nothing to apply.".printf (name));
    }

    /**
     * Act tools and accepted drafts that can be undone: takes the action back.
     *
     * @param done what {@link Marble.Tool.execute} returned
     */
    public virtual async void undo (ToolContext ctx, Json.Object args, ToolResult done) throws Error {
        throw new ToolError.FAILED ("%s cannot be undone.".printf (name));
    }

    /**
     * Act tools only: what the card shows under the title before the person decides, such as a setting's value now and
     * after.
     *
     * Reads the current state and changes nothing; an error is shown on the card.
     */
    public virtual async string explain (ToolContext ctx, Json.Object args) throws Error {
        return "";
    }

    /** One line for the card: what the call is about to do. */
    public virtual string describe (Json.Object args) {
        return description;
    }
}

/** A tool made of plain functions. */
public class FuncTool : Tool {
    /** Runs the tool; see {@link Marble.Tool.execute}. */
    public delegate ToolResult Run (ToolContext ctx, Json.Object args) throws Error;
    /** Applies an accepted draft; see {@link Marble.Tool.apply}. */
    public delegate void Apply (ToolContext ctx, Json.Object args, ToolResult prepared) throws Error;
    /** Takes the action back; see {@link Marble.Tool.undo}. */
    public delegate void Undo (ToolContext ctx, Json.Object args, ToolResult done) throws Error;
    /** Words for the card; see {@link Marble.Tool.describe}. */
    public delegate string Describe (Json.Object args);

    private Run run_func;
    private Apply? apply_func;
    private Undo? undo_func;
    private Describe? describe_func;

    public override bool undoable { get { return undo_func != null; } }

    /**
     * Makes a tool from functions. The tool is undoable when an undo function is given.
     *
     * @param name the tool's name
     * @param description what the tool does, for the model
     * @param schema the arguments as a JSON schema, as text
     * @param tier how much the tool can do
     * @param permissions the permissions it declares
     * @param run runs the tool
     * @param apply applies an accepted draft
     * @param undo takes the action back
     * @param describe words for the card; the description is used without it
     */
    public FuncTool (string name, string description, string schema, ToolTier tier, string[] permissions, owned Run run,
                     owned Apply? apply = null, owned Undo? undo = null, owned Describe? describe = null) {
        Object (name: name, description: description, schema: schema, tier: tier, permissions: permissions);
        run_func = (owned) run;
        apply_func = (owned) apply;
        undo_func = (owned) undo;
        describe_func = (owned) describe;
    }

    public override async ToolResult execute (ToolContext ctx, Json.Object args) throws Error {
        return run_func (ctx, args);
    }

    public override async void apply (ToolContext ctx, Json.Object args, ToolResult prepared) throws Error {
        if (apply_func == null) throw new ToolError.FAILED ("%s has nothing to apply.".printf (name));
        apply_func (ctx, args, prepared);
    }

    public override async void undo (ToolContext ctx, Json.Object args, ToolResult done) throws Error {
        if (undo_func == null) throw new ToolError.FAILED ("%s cannot be undone.".printf (name));
        undo_func (ctx, args, done);
    }

    public override string describe (Json.Object args) {
        return describe_func != null ? describe_func (args) : description;
    }
}

/**
 * A set of tools many apps share (core, document, mail and so on). The app supplies the providers the pack's
 * permissions stand for.
 */
public abstract class ToolPack : Object {
    /** A short name for the pack. */
    public abstract string id { get; }
    /** Adds the pack's tools to a registry. */
    public abstract void register_tools (ToolRegistry registry) throws ToolError;
}

/** The tools of one app: the shared packs plus what the app registers itself. Every tool is checked as it comes in. */
public class ToolRegistry : Object {
    private HashTable<string, Tool> tools = new HashTable<string, Tool> (str_hash, str_equal);
    private HashTable<string, Object> providers = new HashTable<string, Object> (str_hash, str_equal);
    private GenericArray<string> order = new GenericArray<string> ();

    /** A tool was added. */
    public signal void changed ();

    /**
     * Adds a tool.
     *
     * Throws {@link Marble.ToolError.BAD_DECLARATION} when its declaration is refused or the name is taken.
     */
    public void add (Tool tool) throws ToolError {
        if (tool.owner == null) {
            ToolPolicy.validate (tool.name, tool.tier, tool.permissions, tool.undoable, tool.immediate);
        } else {
            ToolPolicy.validate_provided (tool.name, tool.permissions);
        }
        if (tools.contains (tool.name)) {
            throw new ToolError.BAD_DECLARATION ("A tool called %s is already registered.", tool.name);
        }
        tools[tool.name] = tool;
        order.add (tool.name);
        changed ();
    }

    /** Takes a tool out again, such as before it is added for other folders. */
    public void remove (string name) {
        if (!tools.remove (name)) return;
        for (var i = 0; i < order.length; i++) {
            if (order[i] == name) {
                order.remove_index (i);
                break;
            }
        }
        changed ();
    }

    /** Adds the tools of a pack. */
    public void add_pack (ToolPack pack) throws ToolError {
        pack.register_tools (this);
    }

    /** The tool of this name, or null. */
    public unowned Tool? find (string name) {
        return tools[name];
    }

    /** The names of all tools, in the order they were added. */
    public string[] names () {
        string[] result = {};
        foreach (var n in order.data) result += n;
        return result;
    }

    /** Sets the object a permission stands for in this app. */
    public void provide (string permission, Object provider) {
        providers[permission] = provider;
    }

    /** The object provided for a permission, or for the closest folder above it, or null. */
    public Object? provider_for (string permission) {
        var exact = providers[permission];
        if (exact != null) return exact;
        // files:/home/me/Docs is served by the provider of files:/home/me
        Object? best = null;
        int best_len = -1;
        var iter = HashTableIter<string, Object> (providers);
        string key;
        Object value;
        while (iter.next (out key, out value)) {
            if (key.contains (":") && permission.has_prefix (key + "/") && key.length > best_len) {
                best = value;
                best_len = key.length;
            }
        }
        return best;
    }

    /**
     * What this app offers, as the JSON that AI Settings reads: each tool's tier, permissions and whether it can be
     * undone.
     */
    public string declaration (string app_id, string app_name) {
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("app").add_string_value (app_id);
        b.set_member_name ("name").add_string_value (app_name);
        b.set_member_name ("tools").begin_array ();
        foreach (var name in order.data) {
            var t = tools[name];
            // Another app's tools are declared under that app
            if (t.owner != null) continue;
            b.begin_object ();
            b.set_member_name ("name").add_string_value (t.name);
            b.set_member_name ("description").add_string_value (t.description);
            b.set_member_name ("tier").add_string_value (t.tier.to_string ());
            b.set_member_name ("permissions").begin_array ();
            foreach (var p in t.permissions) b.add_string_value (p);
            b.end_array ();
            b.set_member_name ("watched").begin_array ();
            foreach (var w in t.watched) b.add_string_value (w);
            b.end_array ();
            b.set_member_name ("undoable").add_boolean_value (t.undoable);
            b.set_member_name ("immediate").add_boolean_value (t.immediate);
            b.end_object ();
        }
        b.end_array ().end_object ();
        var gen = new Json.Generator () { pretty = true };
        gen.root = b.get_root ();
        return gen.to_data (null);
    }

    /** Writes {@link Marble.ToolRegistry.declaration} where AI Settings looks for it. Failures are ignored. */
    public void publish_declaration (string app_id) {
        try {
            var dir = Path.build_filename (Environment.get_user_data_dir (), "orbylis-marble", "tools");
            DirUtils.create_with_parents (dir, 0755);
            var name = Environment.get_application_name () ?? app_id.substring (app_id.last_index_of_char ('.') + 1);
            FileUtils.set_contents (Path.build_filename (dir, app_id + ".json"), declaration (app_id, name));
        } catch (Error e) {
            debug ("Could not publish the tool declaration: %s", e.message);
        }
    }

    /**
     * The tools array of a chat request: those a model with this support may be offered, minus any the person turned
     * off.
     */
    public Json.Array specs (ToolSupport support, string app_id, ToolSettings settings) {
        var array = new Json.Array ();
        if (support == ToolSupport.NONE) return array;
        foreach (var name in order.data) {
            var tool = tools[name];
            if (!tool.offered) continue;
            if (support == ToolSupport.READ_ONLY && tool.tier != ToolTier.READ) continue;
            if (settings.choice_for (tool.choice_app (app_id), tool) == Choice.NEVER) continue;
            var fn = new Json.Object ();
            fn.set_string_member ("name", tool.name);
            fn.set_string_member ("description", tool.description);
            var parser = new Json.Parser ();
            try {
                parser.load_from_data (tool.schema);
                fn.set_member ("parameters", parser.steal_root ());
            } catch (Error e) {
                warning ("Tool %s has a schema that is not JSON: %s", tool.name, e.message);
                continue;
            }
            var spec = new Json.Object ();
            spec.set_string_member ("type", "function");
            spec.set_object_member ("function", fn);
            array.add_object_element (spec);
        }
        return array;
    }
}

}
