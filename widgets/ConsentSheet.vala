/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/**
 * What the person sees before an app first uses a model that runs outside this computer: where the data goes, exactly
 * what is sent, and a box to stop asking for this app.
 *
 * The answer comes back through {@link Marble.ConsentSheet.answered}; the caller must send nothing until it says yes.
 */
public class ConsentSheet : Object {
    /**
     * The person decided.
     *
     * @param agreed whether they chose Send
     * @param remember whether they also ticked "Don't ask again for this app"; false unless they agreed
     */
    public signal void answered (bool agreed, bool remember);

    private Granite.MessageDialog dialog;
    private Gtk.CheckButton remember_box;

    /**
     * Builds the sheet; {@link Marble.ConsentSheet.present} shows it.
     *
     * @param parent the window it is modal for, if any
     * @param model the model the data would be sent to
     * @param app_name what the person calls the app
     * @param items the parts that would leave the computer, such as "Your question"
     */
    public ConsentSheet (Gtk.Window? parent, ChatModel model, string app_name, string[] items) {
        var where_to = destination (model);
        dialog = new Granite.MessageDialog.with_image_from_icon_name (
            _("Send this to %s?").printf (ModelPicker.group_title (model.origin) == "" ? model.name : target_name (model)),
            _("%s would send the following to %s.").printf (app_name, where_to),
            "network-transmit-symbolic", Gtk.ButtonsType.NONE);
        if (parent != null) {
            dialog.transient_for = parent;
        }
        dialog.modal = true;

        var details = new Gtk.Box (Gtk.Orientation.VERTICAL, 4) { margin_top = 6 };
        foreach (var item in items) {
            var l = new Gtk.Label ("• " + item) { xalign = 0, wrap = true };
            put (details, l);
        }
        var nothing = new Gtk.Label (_("Nothing else leaves this computer.")) { xalign = 0, margin_top = 6 };
#if GTK4
        nothing.add_css_class ("dim-label");
#else
        nothing.get_style_context ().add_class ("dim-label");
#endif
        put (details, nothing);
        remember_box = new Gtk.CheckButton.with_label (_("Don't ask again for this app")) { margin_top = 8 };
        put (details, remember_box);
#if GTK4
        dialog.custom_bin.append (details);
#else
        dialog.custom_bin.add (details);
        details.show_all ();
#endif

        dialog.add_button (_("Cancel"), Gtk.ResponseType.CANCEL);
        var send = dialog.add_button (_("Send"), Gtk.ResponseType.ACCEPT);
#if GTK4
        send.add_css_class ("suggested-action");
#else
        send.get_style_context ().add_class ("suggested-action");
#endif
        // The dialog keeps the sheet while it is open: a caller need not, and without this the buttons answer to nobody
        dialog.set_data<ConsentSheet> ("marble-consent-sheet", this);
        ((Gtk.Widget) dialog).destroy.connect (() => dialog.set_data<ConsentSheet?> ("marble-consent-sheet", null));
        dialog.response.connect ((id) => {
            var agreed = id == Gtk.ResponseType.ACCEPT;
            var remember = agreed && remember_box.active;
            dialog.destroy ();
            answered (agreed, remember);
        });
    }

    private static void put (Gtk.Box box, Gtk.Widget widget) {
#if GTK4
        box.append (widget);
#else
        box.pack_start (widget, false, true, 0);
#endif
    }

    // "Claude" for a cloud provider, the computer's name for a paired computer
    private static string target_name (ChatModel model) {
        if (model.is_cloud) return ModelPicker.provider_name (model.origin.substring (6));
        if (model.origin.has_prefix ("paired:")) return model.origin.substring (7);
        return model.name;
    }

    private static string destination (ChatModel model) {
        if (model.is_cloud) {
            return _("%s, a service run by another company. They handle it under their own terms").printf (target_name (model));
        }
        return _("%s, one of your own computers, over your Tailscale network").printf (target_name (model));
    }

    /** The sheet's dialog window. */
    public Gtk.Window window {
        get { return dialog; }
    }

    /** Shows the sheet. */
    public void present () {
#if GTK4
        dialog.present ();
#else
        dialog.show_all ();
        dialog.present ();
#endif
    }
}

}
