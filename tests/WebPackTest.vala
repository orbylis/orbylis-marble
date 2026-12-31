// The web pack: what it declares, reading DuckDuckGo's page, and searching against a stand-in server.
const string PAGE = """<div><h2 class="result__title"><a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.org%2Fa&rut=x">First &amp; best</a></h2>
<a class="result__snippet" href="#">About <b>it</b></a></div>
<h2 class="result__title"><a class="result__a" href="https://duckduckgo.com/y.js?ad=1">An advertisement</a></h2>""";

async void searches (MainLoop loop) {
    try {
        var server = new Soup.Server (null);
        server.add_handler ("/", (s, message, path, query) => {
            message.set_status (200, null);
            message.set_response ("text/html", Soup.MemoryUse.COPY, PAGE.data);
        });
        server.listen_local (0, Soup.ServerListenOptions.IPV4_ONLY);
        var web = new Marble.WebSearch (server.get_uris ().data.to_string ());

        var found = yield web.search ("something");
        assert_cmpstr (found, CompareOperator.EQ, "First & best\nhttps://example.org/a\nAbout it");
        // A link no search returned is not read, and this computer is not the internet
        assert_true ((yield web.read ("https://example.org/other", 100)).has_prefix ("Only a link"));
        assert_false (Marble.WebSearch.is_public (new InetAddress.from_string ("127.0.0.1")));
        assert_false (Marble.WebSearch.is_public (new InetAddress.from_string ("192.168.1.2")));
        assert_false (Marble.WebSearch.is_public (new InetAddress.from_string ("100.100.1.1")));
        assert_true (Marble.WebSearch.is_public (new InetAddress.from_string ("93.184.216.34")));

        var registry = new Marble.ToolRegistry ();
        registry.add_pack (new Marble.WebPack (web));
        foreach (var name in new string[] { "web.search", "web.read" }) {
            var tool = registry.find (name);
            assert_true (tool.tier == Marble.ToolTier.ACT && tool.immediate && tool.public_source && !tool.undoable);
        }
    } catch (Error e) {
        Test.fail_printf ("%s", e.message);
    }
    loop.quit ();
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/web-pack", () => {
        var loop = new MainLoop ();
        searches.begin (loop);
        loop.run ();
    });
    return Test.run ();
}
