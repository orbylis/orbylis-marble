/*
 * SPDX-License-Identifier: LGPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop Project
 */

// A caller that only asks, shows the sheet and listens for the answer keeps nothing of it
private Gtk.Window shown (int[] counts) {
    var paired = new Marble.ChatModel ("m", "Model", "chat") { origin = "paired:desk" };
    var sheet = new Marble.ConsentSheet (null, paired, "Example", { "Your question" });
    sheet.answered.connect ((agreed, remember) => { counts[agreed ? 0 : 1]++; });
    sheet.present ();
    return sheet.window;
}

private void test_answer_without_a_reference () {
    int[] counts = new int[2];
    var send = (Gtk.Dialog) shown (counts);
    send.response (Gtk.ResponseType.ACCEPT);
    assert_true (counts[0] == 1 && counts[1] == 0);
    var cancel = (Gtk.Dialog) shown (counts);
    cancel.response (Gtk.ResponseType.CANCEL);
    assert_true (counts[0] == 1 && counts[1] == 1);
}

public int main (string[] args) {
    if (!Gtk.init_check ()) {
        return 77;
    }

    Granite.init ();
    Test.init (ref args);
    Test.add_func ("/consent-sheet/answer-without-a-reference", test_answer_without_a_reference);
    return Test.run ();
}
