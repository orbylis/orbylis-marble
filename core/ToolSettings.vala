/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/**
 * The person's choices per app and permission (AI Settings, Tools): allow, ask or never.
 *
 * They are stored in org.orbylis.ai. A sandboxed app has no such schema, so choices are then kept only in memory and
 * the defaults apply until set.
 */
public class ToolSettings : Object {
    private GLib.Settings? settings = null;
    private HashTable<string, string> memory = new HashTable<string, string> (str_hash, str_equal);

    /** The choices changed. */
    public signal void changed ();

    /** Opens the stored choices where there are any. */
    public ToolSettings () {
        var source = SettingsSchemaSource.get_default ();
        if (source != null) {
            var schema = source.lookup ("org.orbylis.ai", true);
            if (schema != null && schema.has_key ("tool-permissions")) {
                settings = new GLib.Settings ("org.orbylis.ai");
                settings.changed["tool-permissions"].connect (() => changed ());
            }
        }
    }

    private static string key_of (string app_id, string permission) {
        return app_id + "|" + permission;
    }

    /** The person's choice for an app and permission, or null when they made none. */
    public Choice? get_choice (string app_id, string permission) {
        var key = key_of (app_id, permission);
        if (settings != null) {
            string? value = null;
            var map = settings.get_value ("tool-permissions");
            map.lookup (key, "s", out value);
            return value != null ? Choice.parse (value) : null;
        }
        var value = memory[key];
        return value != null ? Choice.parse (value) : null;
    }

    /**
     * Stores a choice for an app and permission.
     *
     * @param choice the choice, or null to clear it
     */
    public void set_choice (string app_id, string permission, Choice? choice) {
        var key = key_of (app_id, permission);
        if (settings != null) {
            var builder = new VariantBuilder (new VariantType ("a{ss}"));
            var map = settings.get_value ("tool-permissions");
            var iter = map.iterator ();
            string k, v;
            while (iter.next ("{ss}", out k, out v)) {
                if (k != key) builder.add ("{ss}", k, v);
            }
            if (choice != null) builder.add ("{ss}", key, choice.to_string ());
            settings.set_value ("tool-permissions", builder.end ());
            return;
        }
        if (choice == null) {
            memory.remove (key);
        } else {
            memory[key] = choice.to_string ();
        }
        changed ();
    }

    /**
     * What the person's choices say for a tool, combined over all the permissions it declares (see {@link
     * Marble.ToolPolicy.combine}).
     */
    public Choice choice_for (string app_id, Tool tool) {
        int[] chosen = {};
        foreach (var p in tool.permissions) {
            var c = get_choice (app_id, p);
            chosen += c != null ? (int) c : -1;
        }
        // Another app's tool asks until the person said otherwise, reading too
        if (tool.owner != null) return ToolPolicy.combine (ToolTier.ACT, chosen);
        return ToolPolicy.combine (tool.tier, chosen, tool.immediate);
    }
}

}
