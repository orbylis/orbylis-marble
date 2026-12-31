/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/**
 * Searches DuckDuckGo and reads the pages it found. One per conversation: only a link that one of its searches
 * returned can be read, so that outside text cannot have a model build a link that carries data out. A bot check is not
 * worked around.
 */
public class WebSearch : Object {
    private const string AGENT = "Orbylis-Marble/27.0";
    private const int QUERY_MAX = 200;
    private const int RESULTS_MAX = 6;
    private const int BODY_MAX = 1024 * 1024;
    private const int REDIRECTS_MAX = 5;

    public string endpoint { get; construct; }

    private Soup.Session session = new Soup.Session () { user_agent = AGENT, timeout = 20 };
    private GenericSet<string> found = new GenericSet<string> (str_hash, str_equal);

    public WebSearch (string endpoint = "https://html.duckduckgo.com/html/") {
        Object (endpoint: endpoint);
    }

    /** The words as they are sent */
    public static string query_of (string text) {
        var line = text.replace ("\n", " ").replace ("\r", " ").strip ();
        return line.char_count () > QUERY_MAX ? line.substring (0, line.index_of_nth_char (QUERY_MAX)) : line;
    }

    /** The results as "title\nlink\nsnippet" blocks; a sentence saying why there are none otherwise */
    public async string search (string text, Cancellable? cancel = null) {
        var query = query_of (text);
        if (query == "") {
            return "There is nothing to search for.";
        }

        try {
            var message = new Soup.Message.from_encoded_form ("POST", endpoint, Soup.Form.encode ("q", query));
            var body = yield fetch (message, cancel);
            // Anything but 200 is a refusal, a bot check among them
            if (message.status_code != 200) {
                return "Web search is not available just now. Carry on without it.";
            }

            return results (body);
        } catch (Error e) {
            debug ("Search: %s", e.message);
            return "Web search failed. Carry on without it.";
        }
    }

    /** The results in DuckDuckGo's page, remembering their links */
    public string results (string html) {
        var text = new StringBuilder ();
        var count = 0;
        try {
            var link = new Regex ("<a[^>]*class=\"result__a\"[^>]*href=\"([^\"]*)\"[^>]*>(.*?)</a>", RegexCompileFlags.DOTALL);
            var snippet = new Regex ("class=\"result__snippet\"[^>]*>(.*?)</a>", RegexCompileFlags.DOTALL);
            var blocks = html.split ("class=\"result__title\"");
            for (int i = 1; i < blocks.length && count < RESULTS_MAX; i++) {
                MatchInfo match;
                if (!link.match (blocks[i], 0, out match)) {
                    continue;
                }

                var url = target (decode (match.fetch (1)));
                if (url == "") {
                    continue;
                }
                var title = plain (match.fetch (2));
                MatchInfo said;
                var about = snippet.match (blocks[i], 0, out said) ? plain (said.fetch (1)) : "";

                found.add (url);
                count++;
                text.append ("%s\n%s\n%s\n\n".printf (title, url, about));
            }
        } catch (RegexError e) {
            critical ("%s", e.message);
        }

        return count > 0 ? text.str.strip () : "Nothing was found.";
    }

    // Where a result's link leads, "" for an advertisement
    private static string target (string href) {
        var url = href.has_prefix ("//") ? "https:" + href : href;
        try {
            var uri = Uri.parse (url, UriFlags.ENCODED);
            var host = uri.get_host () ?? "";
            if (host == "duckduckgo.com" || host.has_suffix (".duckduckgo.com")) {
                // Sometimes a result goes through DuckDuckGo, with the address in "uddg"
                if (uri.get_path () != "/l/") {
                    return "";
                }
                var real = Uri.parse_params (uri.get_query () ?? "").lookup ("uddg");
                return real != null ? real : "";
            }

            return url;
        } catch (Error e) {
            return "";
        }
    }

    /** Whether an address is out on the internet, not this computer or one near it */
    public static bool is_public (InetAddress address) {
        if (address.is_any || address.is_loopback || address.is_link_local || address.is_site_local
            || address.is_multicast) {
            return false;
        }

        var bytes = (uint8*) address.to_bytes ();
        if (address.family == SocketFamily.IPV6) {
            // fc00::/7 is private, and an IPv4 address written as IPv6 could be any
            var mapped = address.to_string ().has_prefix ("::");
            return (bytes[0] & 0xfe) != 0xfc && !mapped;
        }

        // 100.64.0.0/10 is shared space, Tailscale's among it
        return !(bytes[0] == 100 && (bytes[1] & 0xc0) == 64) && bytes[0] != 0;
    }

    private async bool allowed (string url, Cancellable? cancel) {
        try {
            var uri = Uri.parse (url, UriFlags.ENCODED);
            var scheme = uri.get_scheme ();
            if ((scheme != "http" && scheme != "https") || uri.get_host () == null) {
                return false;
            }

            var addresses = yield Resolver.get_default ().lookup_by_name_async (uri.get_host (), cancel);
            foreach (var address in addresses) {
                if (!is_public (address)) {
                    return false;
                }
            }

            return true;
        } catch (Error e) {
            return false;
        }
    }

    /** The words of a page a search returned */
    public async string read (string url, int max, Cancellable? cancel = null) {
        if (!(url in found)) {
            return "Only a link that web.search returned can be read, exactly as it was given.";
        }

        try {
            var at = url;
            for (int i = 0; i <= REDIRECTS_MAX; i++) {
                if (!(yield allowed (at, cancel))) {
                    return "That address cannot be read.";
                }

                var message = new Soup.Message ("GET", at);
                if (message == null) {
                    break;
                }
                // Each place it leads to is checked first
                message.add_flags (Soup.MessageFlags.NO_REDIRECT);
                var body = yield fetch (message, cancel);
                var status = message.status_code;
                if (status >= 300 && status < 400) {
                    var next = message.response_headers.get_one ("Location");
                    if (next == null) {
                        break;
                    }
                    at = Uri.resolve_relative (at, next, UriFlags.ENCODED);
                    continue;
                }
                if (status != 200) {
                    return "The page could not be read (%u).".printf (status);
                }

                var type = message.response_headers.get_content_type (null) ?? "";
                if (!type.has_prefix ("text/") && !type.contains ("json") && !type.contains ("xml")) {
                    return "That is not a page of text.";
                }

                var text = type.contains ("html") ? page_text (body) : body;
                return text.length > max ? head (text, max) + "\n[the rest is left out]" : text;
            }
        } catch (Error e) {
            debug ("%s: %s", url, e.message);
        }

        return "The page could not be read.";
    }

    private async string fetch (Soup.Message message, Cancellable? cancel) throws Error {
        var stream = yield session.send_async (message, Priority.DEFAULT, cancel);
        var data = new ByteArray ();
        while (data.len < BODY_MAX) {
            var chunk = yield stream.read_bytes_async (16384, Priority.DEFAULT, cancel);
            if (chunk.get_size () == 0) {
                break;
            }
            data.append (chunk.get_data ());
        }
        yield stream.close_async (Priority.DEFAULT, cancel);

        data.append ({ 0 });
        return ((string) data.data).make_valid ();
    }

    private static string head (string text, int max) {
        var cut = max;
        while (cut > 0 && (text[cut] & 0xC0) == 0x80) {
            cut--;
        }

        return text.substring (0, cut);
    }

    /** The words of an HTML page, without its menus and scripts */
    public static string page_text (string html) {
        try {
            var text = new Regex ("<(script|style|head|nav|header|footer|svg|noscript|form)\\b.*?</\\1\\s*>|<!--.*?-->",
                RegexCompileFlags.DOTALL | RegexCompileFlags.CASELESS).replace_literal (html, -1, 0, " ");
            // What the page says is its main part, when it names one
            MatchInfo match;
            if (new Regex ("<(main|article)\\b[^>]*>(.*)</\\1>", RegexCompileFlags.DOTALL | RegexCompileFlags.CASELESS).match (text, 0, out match)) {
                text = match.fetch (2);
            }
            text = new Regex ("</?(p|div|br|li|tr|h[1-6]|pre|blockquote|table|ul|ol|section)\\b[^>]*>", RegexCompileFlags.CASELESS)
                .replace_literal (text, -1, 0, "\n");
            text = new Regex ("<[^>]*>").replace_literal (text, -1, 0, "");
            text = decode (text);
            text = new Regex ("[ \\t\\r]+").replace_literal (text, -1, 0, " ");
            return new Regex ("( ?\\n ?)+").replace_literal (text, -1, 0, "\n").strip ();
        } catch (RegexError e) {
            critical ("%s", e.message);
            return "";
        }
    }

    // The text of a piece of HTML on one line
    private static string plain (string html) {
        return page_text (html).replace ("\n", " ");
    }

    private static string decode (string text) {
        var result = text;
        try {
            result = new Regex ("&#(x?)([0-9a-fA-F]{1,6});").replace_eval (text, -1, 0, 0, (match, out_text) => {
                uint64 code = 0;
                if (uint64.try_parse (match.fetch (2), out code, null, match.fetch (1) == "x" ? 16 : 10)
                    && ((unichar) code).validate () && code != 0) {
                    out_text.append_unichar ((unichar) code);
                }
                return false;
            });
        } catch (RegexError e) {
            critical ("%s", e.message);
        }

        return result.replace ("&nbsp;", " ").replace ("&lt;", "<").replace ("&gt;", ">").replace ("&quot;", "\"")
            .replace ("&amp;", "&");
    }
}

/** The tools on the web: web.search and web.read. */
public class WebPack : ToolPack {
    public override string id { get { return "web"; } }
    /** What searches and reads; an app may give one with its own search address. */
    public WebSearch search { get; construct; }

    public WebPack (WebSearch? search = null) {
        Object (search: search ?? new WebSearch ());
    }

    public override void register_tools (ToolRegistry registry) throws ToolError {
        registry.add (new WebTool ("web.search", "Search the web with DuckDuckGo. Gives titles, links and short extracts.",
            "{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\"}},\"required\":[\"query\"]}", search));
        registry.add (new WebTool ("web.read", "Read the words of a page that web.search returned.",
            "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"}},\"required\":[\"url\"]}", search));
    }
}

// Act, as anything that reaches the network must be, but immediate: it changes nothing
class WebTool : Tool {
    private const int PAGE_MAX = 8000;
    private WebSearch web;

    public WebTool (string name, string description, string schema, WebSearch web) {
        Object (name: name, description: description, schema: schema, tier: ToolTier.ACT, permissions: new string[] { "network" },
                immediate: true, public_source: true, taint_source: "the web");
        this.web = web;
    }

    public override async ToolResult execute (ToolContext ctx, Json.Object args) throws Error {
        var key = name == "web.search" ? "query" : "url";
        if (!args.has_member (key)) throw new ToolError.BAD_ARGUMENTS ("%s is missing".printf (key));
        var value = args.get_string_member (key);
        var result = new ToolResult (name == "web.search"
            ? yield web.search (value, ctx.cancel)
            : yield web.read (value, PAGE_MAX, ctx.cancel));
        result.summary = name == "web.search" ? _("Searched the web") : _("Read the page");
        return result;
    }

    public override string describe (Json.Object args) {
        return name == "web.search"
            ? _("Search the web for \"%s\"").printf (WebSearch.query_of (args.get_string_member_with_default ("query", "")))
            : _("Read %s").printf (args.get_string_member_with_default ("url", ""));
    }
}

}
