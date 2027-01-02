/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/** Why a tool could not be declared or run. */
public errordomain ToolError {
    /** A tool was declared in a way that is refused, such as a write permission on a read tool. */
    BAD_DECLARATION,
    /** The policy, the person's settings or the tool's declared permissions do not allow it. */
    DENIED,
    /** There is no such tool. */
    UNKNOWN_TOOL,
    /** The arguments are missing or wrong. */
    BAD_ARGUMENTS,
    /** The last step needs a real click or key press from the person. */
    NEEDS_HUMAN,
    /** Any other failure; the message says what went wrong. */
    FAILED
}

/** How much a tool can do. The platform decides what runs, never the model. */
public enum ToolTier {
    /** Runs on its own, limited to what the person pointed at, and is logged. */
    READ,
    /** Runs on its own, but its result changes nothing until the person accepts it on the card. */
    DRAFT,
    /**
     * Does something. The card asks first, unless the person allowed it and nothing in the turn came from outside. It
     * must be undoable.
     */
    ACT;

    /** The name used in declarations and manifests: "read", "draft" or "act". */
    public string to_string () {
        switch (this) {
            case READ: return "read";
            case DRAFT: return "draft";
            default: return "act";
        }
    }
}

/** The person's choice for an app and a permission (AI Settings, Tools). */
public enum Choice {
    /** Run without asking, where the policy permits. */
    ALLOW,
    /** Ask each time. */
    ASK,
    /** Never run. */
    NEVER;

    /** Reads "allow", "ask" or "never"; null for anything else. */
    public static Choice? parse (string text) {
        switch (text) {
            case "allow": return ALLOW;
            case "ask": return ASK;
            case "never": return NEVER;
            default: return null;
        }
    }

    /** The stored form: "allow", "ask" or "never". */
    public string to_string () {
        switch (this) {
            case ALLOW: return "allow";
            case ASK: return "ask";
            default: return "never";
        }
    }
}

/** What the model in use can do with tools. */
public enum ToolSupport {
    /** Answers in words only. */
    NONE,
    /** A small model: it may only read, because text it reads can mislead it. */
    READ_ONLY,
    /** May be offered every tool. */
    FULL
}

/** Whether a call runs. */
public enum Verdict {
    /** Run it. */
    RUN,
    /** Ask the person first. */
    ASK,
    /** Refuse it. */
    DENY
}

/** What the policy says about one call. */
public class Decision : Object {
    /** Whether the call runs, is asked about or is refused. */
    public Verdict verdict { get; construct; }
    /** Why a call was refused, translated; empty otherwise. */
    public string reason { get; construct; }
    /** Argument values the person cannot see anywhere in the turn: the card points them out. */
    public string[] flagged { get; construct; }
    /** Whether the card may offer "always allow". */
    public bool offer_always_allow { get; construct; }

    /** Makes a decision. */
    public Decision (Verdict verdict, string reason = "", string[] flagged = {}, bool offer_always_allow = false) {
        Object (verdict: verdict, reason: reason, flagged: flagged, offer_always_allow: offer_always_allow);
    }
}

/**
 * The state of one question and its answer: what has been read, what came from outside, and how many calls have been
 * made.
 *
 * What the person wrote or chose to share is what they can see; text from messages, pages and terminal output taints
 * the turn.
 */
public class TurnState : Object {
    /** How many times one question may ask the model, unless the app raises it. */
    public const int MAX_ROUNDS = 6;
    /** How many tool calls one question may make, unless the app raises it. */
    public const int MAX_CALLS = 12;
    /** How many changes one question may make. */
    public const int MAX_ACTS = 3;
    /** How many suggestions one question may make. */
    public const int MAX_DRAFTS = 5;

    /** How many times this turn may ask the model. */
    public int max_rounds { get; set; default = MAX_ROUNDS; }
    /** How many tool calls this turn may make. */
    public int max_calls { get; set; default = MAX_CALLS; }

    /** Whether outside text has come into the turn. */
    public bool tainted { get; private set; default = false; }
    private string[] _sources = {};
    /** Where the outside text came from. */
    public string[] sources { get { return _sources; } }
    /** Whether the person's own data (mail, files, the calendar, what an app shared) has come into the turn. */
    public bool holds_private { get; private set; default = false; }

    /** Records that the person's own data came into the turn. */
    public void hold_private () {
        holds_private = true;
    }

    /** Tool calls made so far. */
    public int calls { get; set; default = 0; }
    /** Changes made so far. */
    public int acts { get; set; default = 0; }
    /** Suggestions made so far. */
    public int drafts { get; set; default = 0; }

    private GenericArray<string> seen = new GenericArray<string> ();

    /** Records text the person can see: their question, what they shared, values a tool vouches for. */
    public void see (string text) {
        if (text != "") seen.add (text.down ());
    }

    /**
     * Records that outside text came into the turn.
     *
     * @param source where it came from
     */
    public void taint (string source) {
        tainted = true;
        foreach (var s in _sources) {
            if (s == source) return;
        }
        _sources += source;
    }

    /** Whether a value appears in anything the person can see, ignoring case. An empty value counts as seen. */
    public bool has_seen (string value) {
        var v = value.strip ().down ();
        if (v == "") return true;
        for (int i = 0; i < seen.length; i++) {
            if (seen[i].contains (v)) return true;
        }
        return false;
    }
}

/** The rules for tools: declarations are checked when a tool registers, and calls when the model asks for one. */
public class ToolPolicy : Object {
    // Whole words that make a tool one a model must never have: it would send, forward, delete for good, unsubscribe,
    // purchase or run a command. The pack may only open the place where a person does it.
    private const string[] NEVER_WORDS = { "send", "forward", "unsubscribe", "purchase", "buy", "pay", "execute", "exec", "run", "sudo" };
    private const string[] READ_VERBS = { "read", "list", "search", "find", "outline", "get" };
    private const string[] FOR_GOOD = { "permanent", "permanently", "forever", "shred", "wipe", "purge", "empty" };

    // What a permission is about when it is the person's own data
    private const string[] PRIVATE_DOMAINS = { "mail", "calendar", "tasks", "files", "document", "selection", "context",
                                               "terminal", "page" };

    private static string domain_of (string permission) {
        return permission.split (":", 2)[0].split (".", 2)[0];
    }

    /** Whether any of the permissions reaches the person's own data. */
    public static bool touches_private (string[] permissions) {
        foreach (var p in permissions) {
            if (has (PRIVATE_DOMAINS, domain_of (p))) return true;
        }
        return false;
    }

    private static string[] words (string text) {
        string[] result = {};
        var word = new StringBuilder ();
        var lower = text.down ();
        unichar c;
        for (var i = 0; lower.get_next_char (ref i, out c);) {
            if (c.isalnum ()) {
                word.append_unichar (c);
            } else {
                if (word.len > 0) result += word.str;
                word.truncate (0);
            }
        }
        if (word.len > 0) result += word.str;
        return result;
    }

    private static bool has (string[] list, string word) {
        foreach (var w in list) {
            if (w == word) return true;
        }
        return false;
    }

    /**
     * The verb of a permission: "write" for "document.write" or "files.write:/folder". A scoped permission without a
     * verb, such as "files:/folder", is a read.
     */
    public static string verb_of (string permission) {
        var head = permission.split (":", 2)[0];
        if (!head.contains (".") && permission.contains (":")) return "read";
        var parts = head.split (".");
        return parts[parts.length - 1];
    }

    /** Whether a permission only reads. */
    public static bool is_read_permission (string permission) {
        return has (READ_VERBS, verb_of (permission));
    }

    /**
     * True for a name that stands for something that is never a tool: sending, forwarding, paying, running a command,
     * deleting for good and the like.
     */
    public static bool is_never (string text) {
        var w = words (text);
        foreach (var n in NEVER_WORDS) {
            if (has (w, n)) return true;
        }
        if (has (w, "delete") || has (w, "remove") || has (w, "erase")) {
            foreach (var f in FOR_GOOD) {
                if (has (w, f)) return true;
            }
            if (has (w, "for") && has (w, "good")) return true;
        }
        return false;
    }

    /**
     * Checks what a tool declares.
     *
     * Throws {@link Marble.ToolError.BAD_DECLARATION} with the reason.
     */
    public static void validate (string name, ToolTier tier, string[] permissions, bool undoable,
                                 bool immediate = false) throws ToolError {
        if (name == "" || !Regex.match_simple ("^[a-z][a-z0-9_.]*$", name)) {
            throw new ToolError.BAD_DECLARATION ("The tool name '%s' is not a lowercase name such as document.outline.", name);
        }
        if (is_never (name)) {
            throw new ToolError.BAD_DECLARATION ("%s would send, forward, delete for good, unsubscribe, purchase or run a command: that is never a tool. Open the place where the person does it instead.", name);
        }
        if (permissions.length == 0) {
            throw new ToolError.BAD_DECLARATION ("%s declares no permissions.", name);
        }
        foreach (var p in permissions) {
            // A folder's name may hold spaces; other scopes do not
            if (p == "" || !Regex.match_simple ("^(files(\\.write)?:/.*|[a-z][a-z0-9_.-]*(:[^\\s]+)?)$", p)) {
                throw new ToolError.BAD_DECLARATION ("%s declares the permission '%s', which is not a name such as mail.read or files:/folder.", name, p);
            }
            if (is_never (p.split (":", 2)[0])) {
                throw new ToolError.BAD_DECLARATION ("%s declares %s, which is never a tool's permission.", name, p);
            }
            // Reading is only reading: a tool that can change something cannot say it is Read
            if (tier == ToolTier.READ && !is_read_permission (p)) {
                throw new ToolError.BAD_DECLARATION ("%s declares %s, which changes things, so it cannot be a Read tool.", name, p);
            }
            // Reaching the network sends the person's text away: that is an action
            if (p == "network" && tier != ToolTier.ACT) {
                throw new ToolError.BAD_DECLARATION ("%s declares network, which only an Act tool may.", name);
            }
        }
        if (immediate) {
            if (tier != ToolTier.ACT) {
                throw new ToolError.BAD_DECLARATION ("%s is immediate, which only an Act tool may be.", name);
            }
            // Immediate is for the sound, the player, opening things: a change to data always asks
            foreach (var p in permissions) {
                if (!is_read_permission (p) && (touches_private ({ p }) || domain_of (p) == "settings")) {
                    throw new ToolError.BAD_DECLARATION ("%s declares %s, which changes data, so it cannot be immediate.", name, p);
                }
            }
        }
        // What is immediate and changes no data may have nothing to take back, such as locking the screen
        if (tier == ToolTier.ACT && !undoable && !immediate) {
            throw new ToolError.BAD_DECLARATION ("%s is an Act tool and has no way to undo it.", name);
        }
    }

    /**
     * Checks a tool another app offers. Its words may say it sends or deletes: such a tool is asked about at every call
     * (see {@link Marble.Tool.sensitive}) rather than refused.
     */
    public static void validate_provided (string name, string[] permissions) throws ToolError {
        if (!Regex.match_simple ("^[a-z][a-z0-9_.]*$", name)) {
            throw new ToolError.BAD_DECLARATION ("The tool name '%s' is not a lowercase name such as notes.search.", name);
        }
        if (permissions.length == 0) {
            throw new ToolError.BAD_DECLARATION ("%s declares no permissions.", name);
        }
    }

    /**
     * Decides one call of another app's tool. ASK means the person is asked to consent.
     *
     * @param tool the tool
     * @param choice the person's choice for its permissions
     * @param support what the model may do with tools
     * @param turn the state of the question so far
     * @param flagged argument values the person cannot see in the turn
     * @param child_needs_parent whether a parent has to allow changes for this account
     */
    public static Decision decide_provided (Tool tool, Choice choice, ToolSupport support, TurnState turn, string[] flagged,
                                            bool child_needs_parent = false) {
        var reads = tool.provided_kind == "read";
        // The limits and the person's "never" are the same as for any tool
        var limits = decide (reads ? ToolTier.READ : ToolTier.ACT, choice, support, turn, flagged,
                             child_needs_parent && tool.provided_kind == "change", tool.provided_kind == "draft");
        if (limits.verdict == Verdict.DENY) return limits;
        if (tool.provided_kind == "draft" && turn.drafts >= TurnState.MAX_DRAFTS) {
            return new Decision (Verdict.DENY, _("That is as many suggestions as one question may make."));
        }
        var sensitive = tool.sensitive ();
        var clean = !turn.tainted && flagged.length == 0;
        // Starting a song loses nothing, so what was allowed for it holds whatever the turn has read
        var light = tool.harmless && tool.undoable && tool.provided_kind == "change" && flagged.length == 0;
        // Allowed for good earlier. A change still asks when outside text is in the turn or it holds something new,
        // unless the app asks the person itself
        var allowed = choice == Choice.ALLOW && tool.can_remember ()
            && (tool.provided_kind != "change" || tool.confirmed_in_app || clean || light);
        // Something the person has not seen, such as a new recipient, is shown before a draft opens too
        if (tool.provided_kind == "draft" && flagged.length > 0) allowed = false;
        var offer = tool.can_remember () && (tool.provided_kind != "change" || clean || light);
        return new Decision (allowed && !sensitive ? Verdict.RUN : Verdict.ASK, "", flagged, offer);
    }

    /**
     * Combines the person's choices on each permission of a tool. Where nothing is set, the tier's default applies:
     * read and draft run, act asks unless the tool is immediate.
     *
     * @param tier the tool's tier
     * @param chosen a {@link Marble.Choice} for each permission, or -1 where the person has not chosen
     */
    public static Choice combine (ToolTier tier, int[] chosen, bool immediate = false) {
        bool any_ask = false, all_allow = chosen.length > 0;
        bool any_set = false;
        foreach (var c in chosen) {
            if (c < 0) {
                all_allow = false;
                continue;
            }
            any_set = true;
            if (c == Choice.NEVER) return Choice.NEVER;
            if (c == Choice.ASK) any_ask = true;
            if (c != Choice.ALLOW) all_allow = false;
        }
        if (any_ask) return Choice.ASK;
        if (any_set && all_allow) return Choice.ALLOW;
        return tier == ToolTier.ACT && !immediate ? Choice.ASK : Choice.ALLOW;
    }

    /**
     * Decides one call.
     *
     * @param tier the tool's tier
     * @param choice the person's choice for the tool
     * @param support what the model may do with tools
     * @param turn the state of the question so far
     * @param flagged argument values the person cannot see in the turn
     * @param child_needs_parent whether a parent has to allow changes for this account
     * @param immediate whether the tool acts without a card (see {@link Marble.Tool.immediate})
     * @param network whether the call sends words away from this computer
     * @param undoable whether the call can be taken back
     */
    public static Decision decide (ToolTier tier, Choice choice, ToolSupport support, TurnState turn, string[] flagged,
                                   bool child_needs_parent = false, bool immediate = false, bool network = false,
                                   bool undoable = true) {
        if (support == ToolSupport.NONE) {
            return new Decision (Verdict.DENY, _("This model answers in words only."));
        }
        if (support == ToolSupport.READ_ONLY && tier != ToolTier.READ) {
            return new Decision (Verdict.DENY, _("A small model may only read: text it reads can mislead it."));
        }
        if (choice == Choice.NEVER) {
            return new Decision (Verdict.DENY, _("You turned this off in AI Settings."));
        }
        if (turn.calls >= turn.max_calls) {
            return new Decision (Verdict.DENY, _("That is as many steps as one question may take."));
        }
        if (tier == ToolTier.ACT && !immediate && turn.acts >= TurnState.MAX_ACTS) {
            return new Decision (Verdict.DENY, _("That is as many changes as one question may make."));
        }
        if (tier == ToolTier.DRAFT && turn.drafts >= TurnState.MAX_DRAFTS) {
            return new Decision (Verdict.DENY, _("That is as many suggestions as one question may make."));
        }
        if (tier == ToolTier.ACT && !immediate && child_needs_parent) {
            return new Decision (Verdict.DENY, _("A parent has to allow this."));
        }
        switch (tier) {
            case ToolTier.READ:
                return new Decision (choice == Choice.ASK ? Verdict.ASK : Verdict.RUN, "", flagged);
            case ToolTier.DRAFT:
                // A draft is inert, so it runs; the card says what is new in it
                return new Decision (Verdict.RUN, "", flagged);
            default:
                if (immediate) {
                    // It asks only when the person said to, when something in the call is new, when private data could
                    // leave with it, or when it cannot be taken back and outside text may have asked for it
                    var ask = choice == Choice.ASK || flagged.length > 0 || (network && turn.holds_private)
                        || (!undoable && turn.tainted);
                    return new Decision (ask ? Verdict.ASK : Verdict.RUN, "", flagged, !turn.tainted && flagged.length == 0);
                }
                // Allowed in AI Settings only counts when nothing in this turn came from outside and nothing in the call is new
                var pre = choice == Choice.ALLOW && !turn.tainted && flagged.length == 0;
                // "Always allow" is never offered where outside text steered the turn or the call holds something new: a standing
                // permission must not be given on the say-so of a message
                return new Decision (pre ? Verdict.RUN : Verdict.ASK, "", flagged, !turn.tainted && flagged.length == 0);
        }
    }
}

}
