/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/**
 * A single-use permission for one tool call, given because a person clicked or pressed a key.
 *
 * Only {@link Marble.HumanGate} makes them.
 */
public class Ticket : Object {
    /** The call this ticket is for. */
    public string call_id { get; construct; }
    /** When the ticket stops being good, in microseconds of the gate's monotonic clock. */
    public int64 expires { get; construct; }
    /** Whether the ticket has been redeemed. */
    public bool used { get; set; default = false; }

    internal Ticket (string call_id, int64 expires) {
        Object (call_id: call_id, expires: expires);
    }
}

/**
 * Lets the final step of an action run only after a real click or key press.
 *
 * Widgets call {@link Marble.HumanGate.grant} from their input handlers and nowhere else; accepting a card needs the
 * ticket, so a model's output, a timer or a script cannot press it.
 */
public class HumanGate : Object {
    /** How long a ticket stays good, in microseconds. */
    public const int64 LIFETIME_US = 5 * TimeSpan.SECOND;

    private int64 clock_offset = 0;

    /** Moves this gate's clock forward, so tests need not wait. */
    public void advance (int64 us) {
        clock_offset += us;
    }

    private int64 now () {
        return get_monotonic_time () + clock_offset;
    }

    /** Makes a ticket for one call, in answer to the person's click or key press. */
    public Ticket grant (string call_id) {
        return new Ticket (call_id, now () + LIFETIME_US);
    }

    /**
     * Uses up a ticket.
     *
     * @return true, once, for an unused ticket that is for this call and has not run out
     */
    public bool redeem (Ticket? ticket, string call_id) {
        if (ticket == null || ticket.used || ticket.call_id != call_id || now () > ticket.expires) return false;
        ticket.used = true;
        return true;
    }
}

}
