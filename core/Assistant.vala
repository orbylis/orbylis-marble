/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2027 Orbylis Desktop
 */

namespace Marble {

/**
 * Refuses a D-Bus caller that is not Orby, the desktop's assistant: whoever owns org.orbylis.orby, a name a sandboxed
 * app cannot own. Call it before answering on an interface that reads or changes what is the person's.
 *
 * A sandboxed app needs --talk-name=org.orbylis.orby to see who owns the name: without it every caller is refused.
 *
 * @param connection the bus the call came in on
 * @param sender the caller's unique name
 * @param refusal what a refused caller is told
 */
public async void require_assistant (DBusConnection connection, string sender, string refusal) throws DBusError {
    try {
        var reply = yield connection.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
            "GetNameOwner", new Variant ("(s)", "org.orbylis.orby"), new VariantType ("(s)"), DBusCallFlags.NONE, 2000);
        unowned string owner;
        reply.get ("(&s)", out owner);
        if (owner == sender) return;
    } catch (Error e) {
        debug ("%s", e.message);
    }
    throw new DBusError.ACCESS_DENIED (refusal);
}

}
