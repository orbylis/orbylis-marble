/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/**
 * Whether an app should show its AI features at all.
 *
 * The setting is global and per user (org.orbylis.ai, key "enabled", changed in AI Settings). When AI is off, {@link
 * Marble.AiGate.available} is false and the app keeps its AI buttons, menu items and panes out of sight.
 *
 * A parent can also lock AI off for a supervised account through a root-owned policy file, which wins over the setting.
 *
 * A native app reads the setting and follows a change at once. A sandboxed app asks the model service instead, and asks
 * again every 30 seconds; call {@link Marble.AiGate.refresh} when a window gets focus.
 * {{{
 * AiGate.get_default ().bind_property ("available", ask_button, "visible", BindingFlags.SYNC_CREATE);
 * }}}
 */
public class AiGate : Object {
    /** Whether AI features should be shown. False until the answer is known. */
    public bool available { get; private set; default = false; }

    private static AiGate? instance = null;

    /** The one gate shared by the whole app. */
    public static unowned AiGate get_default () {
        if (instance == null) {
            instance = new AiGate ();
        }
        return instance;
    }

    private ModelsClient client;
    private GLib.Settings? settings = null;
    private uint poll = 0;
    private bool checking = false;

    /**
     * Makes a gate and checks it for the first time.
     *
     * @param client a client to ask instead of reading the system's setting
     */
    public AiGate (ModelsClient? client = null) {
        this.client = client ?? new ModelsClient ();
        var source = SettingsSchemaSource.get_default ();
        if (client == null && Environment.get_variable ("ORBYLIS_MODELS_SOCKET") == null && source != null
            && source.lookup ("org.orbylis.ai", true) != null) {
            settings = new GLib.Settings ("org.orbylis.ai");
            settings.changed["enabled"].connect (refresh);
        }
        refresh ();
        // The policy file is not watched, so a native app looks again too
        poll = Timeout.add_seconds (30, () => {
            refresh ();
            return Source.CONTINUE;
        });
    }

    /** Whether a parent has left chat and Ask on for this account. True when no parent restricts it. */
    public static bool parent_allows_ask () {
        var dir = Environment.get_variable ("ORBYLIS_AI_POLICY_DIR") ?? "/var/lib/orbylis-family-ai";
        string text;
        try {
            FileUtils.get_contents (Path.build_filename (dir, ((uint) Posix.getuid ()).to_string ()), out text);
        } catch (FileError e) {
            return e.code == FileError.NOENT;
        }
        foreach (var line in text.split ("\n")) {
            if (line.strip () == "ask") {
                return true;
            }
        }
        return false;
    }

    ~AiGate () {
        if (poll != 0) Source.remove (poll);
    }

    /** Checks again whether AI is on. */
    public void refresh () {
        if (settings != null) {
            available = settings.get_boolean ("enabled") && parent_allows_ask ();
            return;
        }
        if (checking) return;
        checking = true;
        client.is_enabled.begin (null, (obj, res) => {
            available = client.is_enabled.end (res);
            checking = false;
        });
    }
}

}
