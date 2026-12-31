/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

[DBus (name = "org.orbylis.Pairing1")]
private interface PairingBus : Object {
    public abstract async string peers () throws Error;
    public abstract async string open_channel (string peer, string service) throws Error;
}

/** A paired computer's model service, reached through pairing's channel. */
public class PairedModels : Object {
    /** The computer's name. */
    public string computer { get; construct; }
    /** A client of its model service. */
    public ModelsClient client { get; construct; }
    /** Its models; each one's origin is "paired:<computer>". */
    public GenericArray<ChatModel> models { get; construct; }

    private PairedModels (string computer, ModelsClient client, GenericArray<ChatModel> models) {
        Object (computer: computer, client: client, models: models);
    }

    /**
     * The models of the person's computers that are reachable now. Empty when pairing is not installed or nothing is
     * online.
     */
    public static async GenericArray<PairedModels> discover () {
        var found = new GenericArray<PairedModels> ();
        try {
            PairingBus pairing = yield Bus.get_proxy (BusType.SESSION, "org.orbylis.Pairing1", "/org/orbylis/Pairing1");
            var parser = new Json.Parser ();
            parser.load_from_data (yield pairing.peers ());
            foreach (var element in parser.get_root ().get_array ().get_elements ()) {
                var peer = element.get_object ();
                if (!peer.get_boolean_member_with_default ("online", false)) continue;
                var name = peer.get_string_member ("name");
                try {
                    var client = new ModelsClient (yield pairing.open_channel (peer.get_string_member ("id"), "orbylis-models"));
                    var models = yield client.list_models ();
                    var own = new GenericArray<ChatModel> ();
                    foreach (var m in models.data) {
                        // Its list says "local" for its own models; from here they are on that computer. What it in turn
                        // reaches elsewhere (its cloud accounts) is not offered.
                        if (m.origin != "local") continue;
                        m.origin = "paired:" + name;
                        own.add (m);
                    }
                    if (own.length > 0) found.add (new PairedModels (name, client, own));
                } catch (Error e) {
                    debug ("%s: %s", name, e.message);
                }
            }
        } catch (Error e) {
            debug ("No paired computers: %s", e.message);
        }
        return found;
    }
}

}
