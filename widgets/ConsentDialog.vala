/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2027 Orbylis Desktop
 */

#if GTK4
namespace Marble {

/**
 * Asks the person to let the assistant use another app's tool: the app, what the permission means and, for anything but
 * reading, every argument of the call. Like a card, its buttons only count after a real click or key press.
 */
public class ConsentDialog : Object {
    private Granite.MessageDialog dialog;
    private PendingCall call;
    private HumanGate gate;
    private ToolSettings settings;
    private int64 last_input = 0;
    private ulong watching = 0;

    /**
     * Builds the dialog for a call that is {@link Marble.CallState.ASKING}; {@link Marble.ConsentDialog.present} shows it.
     *
     * @param parent the window it is modal for, if any
     */
    public ConsentDialog (Gtk.Window? parent, PendingCall call, HumanGate gate, ToolSettings settings) {
        this.call = call;
        this.gate = gate;
        this.settings = settings;
        var tool = call.tool;
        var owner = tool.owner;
        var sensitive = tool.sensitive ();

        var asked = new StringBuilder ();
        foreach (var p in tool.asks.data) {
            asked.append_printf ("%s%s%s", asked.len > 0 ? "\n" : "", p.label,
                                 p.description != "" ? ": " + p.description : "");
        }
        dialog = new Granite.MessageDialog.with_image_from_icon_name (
            _("Let Orby use %s?").printf (owner.name), asked.str, "dialog-password", Gtk.ButtonsType.NONE) {
            modal = true
        };
        try {
            if (owner.icon != "") dialog.image_icon = Icon.new_for_string (owner.icon);
        } catch (Error e) {
            debug ("%s", e.message);
        }
        if (parent != null) dialog.transient_for = parent;

        var details = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) { margin_top = 6 };
        details.append (new Gtk.Label (call.title) { xalign = 0, wrap = true, max_width_chars = 50 });
        // Whole, and scrolled when long: what is allowed is what is shown
        if (tool.provided_kind != "read" && call.detail != "") {
            var text = new Gtk.Label (call.detail) {
                xalign = 0, yalign = 0, wrap = true, wrap_mode = Pango.WrapMode.WORD_CHAR, selectable = true,
                max_width_chars = 50, natural_wrap_mode = Gtk.NaturalWrapMode.NONE
            };
            details.append (new Gtk.ScrolledWindow () {
                child = text, hscrollbar_policy = Gtk.PolicyType.NEVER, propagate_natural_height = true,
                propagate_natural_width = true,
                max_content_height = 240
            });
        }
        if (call.sources.length > 0) {
            details.append (new Gtk.Label (_("This follows text from: %s.").printf (string.joinv (", ", call.sources))) {
                xalign = 0, wrap = true, max_width_chars = 50
            });
        }
        if (call.flagged.length > 0) {
            var warning = new Gtk.Label (_("Check this: %s is new. It is not in what you asked or in what is on your screen.")
                .printf (string.joinv (", ", call.flagged))) { xalign = 0, wrap = true, max_width_chars = 50 };
            warning.add_css_class ("warning");
            details.append (warning);
        }
        dialog.custom_bin.append (details);

        var click = new Gtk.GestureClick () { propagation_phase = Gtk.PropagationPhase.CAPTURE };
        click.pressed.connect (() => last_input = get_monotonic_time ());
        click.released.connect (() => last_input = get_monotonic_time ());
        ((Gtk.Widget) dialog).add_controller (click);
        var keys = new Gtk.EventControllerKey () { propagation_phase = Gtk.PropagationPhase.CAPTURE };
        keys.key_pressed.connect (() => {
            last_input = get_monotonic_time ();
            return false;
        });
        ((Gtk.Widget) dialog).add_controller (keys);

        var no = dialog.add_button (_("Don't Allow"), Gtk.ResponseType.CANCEL);
        var once = dialog.add_button (sensitive ? _("Allow") : _("Allow Once"), Gtk.ResponseType.ACCEPT);
        if (sensitive) once.add_css_class ("destructive-action");
        if (call.offer_always_allow) {
            var always = dialog.add_button (_("Always Allow"), Gtk.ResponseType.APPLY);
            always.add_css_class ("suggested-action");
        }
        dialog.response.connect (answered);
        dialog.close_request.connect (() => {
            call.reject ();
            return false;
        });
        no.grab_focus ();
        // Decided some other way, such as by stopping the question
        watching = call.changed.connect (() => {
            if (call.state != CallState.ASKING) close ();
        });
    }

    private void answered (int response) {
        if (response == Gtk.ResponseType.CANCEL || response == Gtk.ResponseType.DELETE_EVENT) {
            call.reject ();
            return;
        }
        if (get_monotonic_time () - last_input > 600 * 1000) return;
        if (response == Gtk.ResponseType.APPLY && call.offer_always_allow) {
            foreach (var p in call.tool.permissions) settings.set_choice (call.tool.owner.choice_id, p, Choice.ALLOW);
        }
        call.accept.begin (gate.grant (call.id), (o, r) => {
            try {
                call.accept.end (r);
            } catch (Error e) {
                warning ("Accept: %s", e.message);
            }
        });
    }

    private void close () {
        if (watching != 0) call.disconnect (watching);
        watching = 0;
        dialog.destroy ();
    }

    /** The dialog's window. */
    public Gtk.Window window {
        get { return dialog; }
    }

    /** Shows the dialog. */
    public void present () {
        dialog.present ();
    }
}

}
#endif
