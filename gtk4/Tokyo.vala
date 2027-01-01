/*
 * SPDX-License-Identifier: LGPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop Project
 */

// The Tokyo desktop theme: flat, square corners, no shadows. A widget whose own style sheet has shadows, rounded
// corners, gradients or fixed colours gives rules to lay over it here. They are loaded only while the theme is Tokyo,
// which is what GTK's theme name says (as Granite tells it), so under Watson nothing is different. The colours are the
// Tokyo stylesheet's own, light and dark.
namespace Marble.Tokyo {
    private ThemeSheets? sheets = null;

    internal void add_rules (string rules) {
        if (sheets == null) {
            sheets = new ThemeSheets ("-tokyo", false);
        }
        sheets.add_rules (rules);
    }

    /** Whether the theme is Tokyo, for what is drawn in code */
    internal bool is_active () {
        return sheets != null && sheets.active;
    }
}

/** Style sheets that are loaded only while GTK's theme name ends in a theme's suffix */
internal class Marble.ThemeSheets : Object {
    private GenericArray<Gtk.CssProvider> sheets = new GenericArray<Gtk.CssProvider> ();
    private string suffix;
    private bool solid_in_high_contrast;
    private Gtk.Settings? settings = null;

    public bool active { get; private set; default = false; }

    public ThemeSheets (string suffix, bool solid_in_high_contrast) {
        this.suffix = suffix;
        this.solid_in_high_contrast = solid_in_high_contrast;
    }

    public void add_rules (string rules) {
        var display = Gdk.Display.get_default ();
        if (display == null) {
            return;
        }
        if (settings == null) {
            settings = Gtk.Settings.get_for_display (display);
            active = wanted ();
            settings.notify["gtk-theme-name"].connect (follow);
            if (solid_in_high_contrast) {
                settings.notify["gtk-interface-contrast"].connect (follow);
            }
        }
        var sheet = new Gtk.CssProvider ();
        sheet.load_from_string (rules);
        sheets.add (sheet);
        if (active) {
            load (display, sheet);
        }
    }

    private bool wanted () {
        if (solid_in_high_contrast && settings.gtk_interface_contrast == Gtk.InterfaceContrast.MORE) {
            return false;
        }
        var name = settings.gtk_theme_name;
        return name != null && name.has_suffix (suffix);
    }

    // Above every sheet of Marble's own
    private void load (Gdk.Display display, Gtk.CssProvider sheet) {
        Gtk.StyleContext.add_provider_for_display (display, sheet, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 2);
    }

    private void follow () {
        var now = wanted ();
        if (now == active) {
            return;
        }
        active = now;
        var display = Gdk.Display.get_default ();
        for (uint i = 0; i < sheets.length; i++) {
            if (now) {
                load (display, sheets[i]);
            } else {
                Gtk.StyleContext.remove_provider_for_display (display, sheets[i]);
            }
        }
    }
}
