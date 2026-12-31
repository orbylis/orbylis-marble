/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/** One install as the model service reports it. */
public class InstallStatus : Object {
    /** The identifier of the model being installed. */
    public string id { get; set; default = ""; }
    /** The model's name. */
    public string name { get; set; default = ""; }
    /** "queued", "downloading", "verifying", "done" or "failed". */
    public string state { get; set; default = "queued"; }
    /** Bytes downloaded so far. */
    public int64 done { get; set; default = 0; }
    /** Bytes to download in all; 0 while not known. */
    public int64 total { get; set; default = 0; }
    /** Download speed in bytes per second. */
    public int64 speed { get; set; default = 0; }
    /** Why the install failed, when it did. */
    public string message { get; set; default = ""; }

    /** Whether the install is still under way. */
    public bool active {
        get { return state == "queued" || state == "downloading" || state == "verifying"; }
    }

    /** Progress from 0 to 1; 0 while the size is not known. */
    public double fraction {
        get { return total > 0 ? ((double) done / total).clamp (0, 1) : 0; }
    }

    /** Reads an install from the service's JSON; members that are missing keep their defaults. */
    public static InstallStatus from_json (Json.Object o) {
        var s = new InstallStatus ();
        if (o.has_member ("id")) s.id = o.get_string_member ("id");
        if (o.has_member ("name")) s.name = o.get_string_member ("name");
        if (o.has_member ("state")) s.state = o.get_string_member ("state");
        if (o.has_member ("done")) s.done = o.get_int_member ("done");
        if (o.has_member ("total")) s.total = o.get_int_member ("total");
        if (o.has_member ("speed")) s.speed = o.get_int_member ("speed");
        if (o.has_member ("message")) s.message = o.get_string_member ("message");
        return s;
    }

    /** A translated line saying how the install is going, such as "1.2 GB of 4.0 GB · 30% · 12 MB/s". */
    public string describe () {
        switch (state) {
            case "queued":
                return _("Starting…");
            case "verifying":
                return _("Checking the download…");
            case "done":
                return _("Installed");
            case "failed":
                return message != "" ? message : _("The install failed.");
        }
        var text = total > 0
            ? _("%s of %s · %d%%").printf (format_size (done), format_size (total), (int) (fraction * 100))
            : format_size (done);
        if (speed > 0) text += " · " + _("%s/s").printf (format_size (speed));
        return text;
    }
}

/**
 * Follows the install of one model.
 *
 * The install runs in the model service and never times out. An app starts one when it wants a model, or attaches to
 * one that is already running, and keeps the watch until the install is over.
 */
public class InstallWatch : Object {
    /** The client used to talk to the model service. */
    public ModelsClient client { get; construct; }
    /** The identifier of the model being watched. */
    public string model_id { get; construct; }
    /** What the person sees for the model before the service has named it. */
    public string model_name { get; set; default = ""; }
    /** The latest status of the install, null until there is one, and again after it is cancelled. */
    public InstallStatus? status { get; private set; default = null; }
    /** True while the service cannot be reached; the watch keeps asking. */
    public bool service_lost { get; private set; default = false; }
    /** True from attaching or starting until the install is over. */
    public bool watching { get; private set; default = false; }

    /** The status changed: progress, or a new state. */
    public signal void changed ();
    /**
     * The install is over.
     *
     * @param installed whether the model is now installed
     * @param error why not; empty when installed or when the person cancelled it
     */
    public signal void finished (bool installed, string error);

    uint source = 0;
    bool polling = false;
    bool cancelling = false;
    int misses = 0;
    // How long the service can fail to answer before it counts as lost, in polls
    const int LOST_AFTER = 3;

    /**
     * Makes a watch for one model. It does nothing until {@link Marble.InstallWatch.attach} or {@link
     * Marble.InstallWatch.start} is called.
     */
    public InstallWatch (ModelsClient client, string model_id) {
        Object (client: client, model_id: model_id);
    }

    ~InstallWatch () {
        stop ();
    }

    /**
     * Looks once for an install of this model that is already running, and follows it if there is one.
     *
     * A failed install is reported through {@link Marble.InstallWatch.finished}, so a retry can be offered.
     *
     * @return whether there is an install to follow
     */
    public async bool attach () {
        if (watching) return true;
        try {
            var found = yield client.find_install (model_id);
            if (found == null || found.state == "done") return false;
            if (found.state == "failed") {
                status = found;
                changed ();
                finished (false, found.message);
                return false;
            }
            begin (found);
            return true;
        } catch (Error e) {
            debug ("Could not look for an install: %s", e.message);
            return false;
        }
    }

    /** Asks the service to install the model, joining an install already running, and follows it. */
    public async void start () {
        if (watching && !cancelling) return;
        cancelling = false;
        try {
            yield client.start_install (model_id);
        } catch (Error e) {
            // "Already installed" is not a failure to show: the model is there
            if (e.message.contains ("already installed")) {
                finished (true, "");
                return;
            }
            var failed = new InstallStatus () { id = model_id, name = model_name, state = "failed", message = e.message };
            status = failed;
            changed ();
            finished (false, e.message);
            return;
        }
        var first = new InstallStatus () { id = model_id, name = model_name, state = "queued" };
        begin (first);
        yield poll ();
    }

    /** Asks the service to cancel the install being watched. */
    public async void cancel () {
        if (!watching) return;
        cancelling = true;
        try {
            yield client.cancel_install (model_id);
        } catch (Error e) {
            debug ("Could not cancel: %s", e.message);
            cancelling = false;
        }
        yield poll ();
    }

    /** Stops following. The install itself goes on in the service. */
    public void stop () {
        if (source != 0) {
            Source.remove (source);
            source = 0;
        }
        watching = false;
    }

    void begin (InstallStatus first) {
        status = first;
        if (status.name == "") status.name = model_name;
        watching = true;
        misses = 0;
        changed ();
        if (source == 0) {
            source = Timeout.add (1000, () => {
                poll.begin ();
                return Source.CONTINUE;
            });
        }
        if (first.state != "queued") poll.begin ();
    }

    async void poll () {
        if (!watching || polling) return;
        polling = true;
        try {
            var found = yield client.find_install (model_id);
            misses = 0;
            if (service_lost) {
                service_lost = false;
                changed ();
            }
            if (found == null) {
                // Gone from the list: cancelled, or the service started again. Installed means done either way.
                bool installed = false;
                try {
                    installed = yield client.is_installed (model_id);
                } catch (Error e) {
                    debug ("Could not read the installed models: %s", e.message);
                }
                var was_cancelled = cancelling;
                conclude ();
                if (!installed && !was_cancelled) {
                    status = new InstallStatus () { id = model_id, name = model_name, state = "failed", message = _("The install stopped.") };
                    changed ();
                } else if (was_cancelled) {
                    status = null;
                    changed ();
                }
                finished (installed, installed || was_cancelled ? "" : _("The install stopped."));
            } else {
                if (found.name == "") found.name = model_name;
                status = found;
                changed ();
                if (found.state == "done") {
                    conclude ();
                    finished (true, "");
                } else if (found.state == "failed") {
                    conclude ();
                    finished (false, found.message);
                }
            }
        } catch (Error e) {
            misses++;
            if (misses >= LOST_AFTER && !service_lost) {
                service_lost = true;
                changed ();
            }
        }
        polling = false;
    }

    void conclude () {
        stop ();
        cancelling = false;
    }
}

}
