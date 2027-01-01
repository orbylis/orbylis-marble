/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/** Whether an app may use a model that runs somewhere else. */
public enum CloudPolicy {
    /** Each time one is picked, the person is shown what would leave the computer and agrees. */
    ASK,
    /** The app does not use models that leave the computer. */
    NEVER;

    /** The stored form: "ask" or "never". */
    public string to_string () {
        return this == NEVER ? "never" : "ask";
    }

    /** Reads the stored form; anything but "never" means {@link Marble.CloudPolicy.ASK}. */
    public static CloudPolicy from_string (string? text) {
        return text == "never" ? NEVER : ASK;
    }
}

/**
 * The person's choices about models for one app: which model it asks, how it treats models that leave the computer, and
 * which of those the person has agreed to for good.
 *
 * They are kept by the model service; failing that in org.orbylis.ai; failing that in a file in the app's own
 * configuration folder.
 *
 * A sandboxed app does not record the person's agreement: the model service asks them itself, when the first request for a
 * model outside the computer reaches it.
 */
public class ModelPrefs : Object {
    /** The app the choices are for. */
    public string app_id { get; construct; }

    /** The choices changed, here or in AI Settings. */
    public signal void changed ();

    private GLib.Settings? settings = null;
    private KeyFile file = new KeyFile ();
    private string? path = null;
    private string? socket = null;
    // What the service last said about this app
    private string svc_model = "";
    private string svc_policy = "ask";
    private string svc_consent = "";
    // The service asks the person itself (the app is sandboxed), so the app neither asks nor records an answer
    private bool svc_asks = false;

    /**
     * Loads an app's choices.
     *
     * @param app_id the app the choices are for
     * @param path a key file to use instead of the service and settings, for tests
     * @param socket the model service's socket, instead of the default one
     */
    public ModelPrefs (string app_id, string? path = null, string? socket = null) {
        Object (app_id: app_id);
        if (path == null) {
            var sock = socket ?? Environment.get_variable ("ORBYLIS_MODELS_SOCKET")
                ?? Path.build_filename (Environment.get_user_runtime_dir (), "orbylis-models", "api.sock");
            this.socket = sock;
            if (reload_from_service ()) return;
            this.socket = null;
            var source = SettingsSchemaSource.get_default ();
            if (source != null && source.lookup ("org.orbylis.ai", true) != null) {
                settings = new GLib.Settings ("org.orbylis.ai");
                foreach (var key in new string[] { "app-models", "cloud-policy", "cloud-consent" }) {
                    settings.changed[key].connect (() => changed ());
                }
                return;
            }
        }
        this.path = path ?? Path.build_filename (Environment.get_user_config_dir (), "marble", "model-prefs.ini");
        try {
            file.load_from_file (this.path, KeyFileFlags.NONE);
        } catch (Error e) {
            // Nothing saved yet
        }
    }

    /** Reads the choices again from the model service, when that is where they are kept. */
    public void reload () {
        if (socket != null) reload_from_service ();
    }

    // One request to the service over its Unix socket. The answer is small, and the socket is the user's own, so this
    // does not wait on anything slow. Returns the status, or 0 when the service is not there.
    private uint request (string method, string? body, out string reply) {
        reply = "";
        try {
            var client = new SocketClient ();
            var conn = client.connect (new UnixSocketAddress (socket));
            var data = body ?? "";
            var head = "%s /orbylis/v1/prefs?app=%s HTTP/1.0\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n"
                .printf (method, Uri.escape_string (app_id, null, false), data.length);
            conn.output_stream.write_all ((head + data).data, null);
            var input = new DataInputStream (conn.input_stream);
            var status_line = input.read_line (null);
            if (status_line == null) return 0;
            var parts = status_line.split (" ");
            uint status = parts.length > 1 ? (uint) int.parse (parts[1]) : 0;
            string? line;
            while ((line = input.read_line (null)) != null && line.strip () != "") {
                // Headers are not needed
            }
            var sb = new StringBuilder ();
            while ((line = input.read_line (null)) != null) sb.append (line);
            reply = sb.str;
            conn.close ();
            return status;
        } catch (Error e) {
            return 0;
        }
    }

    private bool apply_service_reply (string text) {
        try {
            var o = Json.from_string (text).get_object ();
            svc_model = o.get_string_member ("model");
            svc_policy = o.get_string_member ("policy");
            var all = new string[0];
            foreach (var n in o.get_array_member ("consent").get_elements ()) all += n.get_string ();
            svc_consent = string.joinv (",", all);
            svc_asks = o.has_member ("service_asks") && o.get_boolean_member ("service_asks");
            return true;
        } catch (Error e) {
            return false;
        }
    }

    private bool reload_from_service () {
        string reply;
        return request ("GET", null, out reply) == 200 && apply_service_reply (reply);
    }

    /** The identifier of the model the person picked for this app, or null when they never did. */
    public string? chosen_model () {
        var m = read ("app-models", "model");
        return m == "" ? null : m;
    }

    /** Remembers the model the person picked for this app. */
    public void choose_model (string model_id) {
        write ("app-models", "model", model_id);
    }

    /** How this app treats models that leave the computer. */
    public CloudPolicy cloud_policy () {
        return CloudPolicy.from_string (read ("cloud-policy", "policy"));
    }

    /**
     * Sets how this app treats models that leave the computer. The model service may refuse the change from a sandboxed
     * app.
     */
    public void set_cloud_policy (CloudPolicy policy) {
        write ("cloud-policy", "policy", policy.to_string ());
    }

    /** Whether the person has agreed for good to this app using models of this origin, such as "cloud:anthropic". */
    public bool consented (string origin) {
        return origin in (read ("cloud-consent", "origins") ?? "").split (",");
    }

    /**
     * Remembers that the person agreed for good to models of this origin. It does nothing in a sandboxed app, whose word
     * the model service does not take.
     */
    public void remember_consent (string origin) {
        if (socket != null) {
            if (svc_asks) return;
            send ("{\"consent_add\":%s}".printf (Json.to_string (new Json.Node.alloc ().init_string (origin), false)));
            return;
        }
        var text = (read ("cloud-consent", "origins") ?? "");
        if (origin in text.split (",")) return;
        write ("cloud-consent", "origins", text == "" ? origin : text + "," + origin);
    }

    /** Forgets every agreement remembered for this app. */
    public void forget_consent () {
        if (socket != null) {
            send ("{\"consent_clear\":true}");
            return;
        }
        write ("cloud-consent", "origins", "");
    }

    /**
     * Whether this app may use this model. A model on this computer is always allowed; one that leaves it is not when
     * the policy is {@link Marble.CloudPolicy.NEVER}.
     */
    public bool allows (ChatModel model) {
        return model.is_local || cloud_policy () != CloudPolicy.NEVER;
    }

    /**
     * Whether the consent sheet must be shown before using this model: it is allowed, leaves this computer and has not
     * been agreed to for good. Never in a sandboxed app, where the model service shows its own question.
     */
    public bool needs_consent (ChatModel model) {
        return !svc_asks && allows (model) && !model.is_local && !consented (model.origin);
    }

    private void send (string json) {
        string reply;
        var status = request ("POST", json, out reply);
        if (status == 200) {
            apply_service_reply (reply);
            changed ();
        } else {
            warning ("Marble: the model service did not take the change (%u)", status);
        }
    }

    // One dictionary of the schema holds every app's value, keyed by the app's ID
    private string? read (string group, string key) {
        if (socket != null) {
            switch (group) {
                case "app-models": return svc_model;
                case "cloud-policy": return svc_policy;
                default: return svc_consent;
            }
        }
        if (settings != null) {
            var map = settings.get_value (group);
            string? value;
            return map.lookup (app_id, "s", out value) ? value : null;
        }
        try {
            return file.get_string (group, app_id + "." + key);
        } catch (Error e) {
            return null;
        }
    }

    private void write (string group, string key, string value) {
        if (socket != null) {
            if (group == "app-models") send ("{\"model\":%s}".printf (quote (value)));
            else if (group == "cloud-policy") send ("{\"policy\":%s}".printf (quote (value)));
            return;
        }
        if (settings != null) {
            var builder = new VariantBuilder (new VariantType ("a{ss}"));
            var map = settings.get_value (group);
            var iter = map.iterator ();
            string k, v;
            while (iter.next ("{ss}", out k, out v)) {
                if (k != app_id) builder.add ("{ss}", k, v);
            }
            if (value != "") builder.add ("{ss}", app_id, value);
            settings.set_value (group, builder.end ());
            return;
        }
        file.set_string (group, app_id + "." + key, value);
        try {
            DirUtils.create_with_parents (Path.get_dirname (path), 0700);
            file.save_to_file (path);
        } catch (Error e) {
            warning ("Marble: could not save %s: %s", path, e.message);
        }
        changed ();
    }

    private static string quote (string text) {
        return Json.to_string (new Json.Node.alloc ().init_string (text), false);
    }
}

}
