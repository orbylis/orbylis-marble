// What the mail pack says the person has seen: the senders a search lists, so that a later call to one of them is not
// pointed out as an address nobody mentioned.
class SearchMail : Object, Marble.MailProvider {
    public string[] senders = {};

    public async GenericArray<Marble.MailSummary> search (string query, int limit) throws Error {
        var found = new GenericArray<Marble.MailSummary> ();
        foreach (var from in senders) found.add (new Marble.MailSummary () { id = "1", from = from });
        return found;
    }
    public async Marble.MailMessage read_message (string id) throws Error {
        return new Marble.MailMessage ();
    }
    public async GenericArray<Marble.MailMessage> read_thread (string id) throws Error {
        return new GenericArray<Marble.MailMessage> ();
    }
    public async void open_compose (string to, string cc, string subject, string body, string? reply_to_id) throws Error {}
    public async void set_label (string id, string label, bool on) throws Error {}
    public async void set_read (string id, bool read) throws Error {}
    public async string move_to_folder (string id, string folder) throws Error {
        return "Inbox";
    }
}

// The addresses a search for these From headers records as seen
string[] seen_from (string[] senders) {
    var mail = new SearchMail () { senders = senders };
    var registry = new Marble.ToolRegistry ();
    registry.provide ("mail.read", mail);
    string[] visible = {};
    var loop = new MainLoop ();
    try {
        registry.add_pack (new Marble.MailPack ());
        var tool = registry.find ("mail.search");
        var args = new Json.Object ();
        args.set_string_member ("query", "plans");
        tool.execute.begin (new Marble.ToolContext (registry, "org.orbylis.Mail", tool), args, (obj, res) => {
            try {
                visible = tool.execute.end (res).visible;
            } catch (Error e) {
                Test.message ("%s", e.message);
                Test.fail ();
            }
            loop.quit ();
        });
        loop.run ();
    } catch (Error e) {
        Test.message ("%s", e.message);
        Test.fail ();
    }
    return visible;
}

void test_search_senders_seen () {
    var seen = seen_from ({ "Ann <ann@example.org>", "bo@example.org", "\"Cy, at work\" <cy@example.org>" });
    assert_cmpstr (string.joinv (" ", seen), CompareOperator.EQ, "ann@example.org bo@example.org cy@example.org");
}

// The sender chooses the name, so an address written there is not one the program vouches for
void test_search_names_not_seen () {
    var seen = seen_from ({ "boss@example.org <eve@evil.example>", "\"<boss@example.org>\" <eve@evil.example>",
                            "Pay boss@example.org", "Eve", "" });
    assert_cmpstr (string.joinv (" ", seen), CompareOperator.EQ, "eve@evil.example eve@evil.example");
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/mail-pack/search/senders-seen", test_search_senders_seen);
    Test.add_func ("/mail-pack/search/names-not-seen", test_search_names_not_seen);
    return Test.run ();
}
