/*
 * SPDX-License-Identifier: LGPL-3.0-or-later
 * SPDX-FileCopyrightText: 2027 Orbylis Desktop Project
 */

// Stained Glass: a window with the "glass" class is see-through, and the desktop's stylesheet paints its bars and
// sidebars. A widget whose own style sheet has opaque colours gives rules to lay over it here, each under "window.glass".
// They are loaded only while GTK's theme name ends in "-glass" and high contrast is not asked for.
namespace Marble.Glass {
    private ThemeSheets? sheets = null;

    internal void add_rules (string rules) {
        if (sheets == null) {
            sheets = new ThemeSheets ("-glass", true);
        }
        sheets.add_rules (rules);
    }
}
