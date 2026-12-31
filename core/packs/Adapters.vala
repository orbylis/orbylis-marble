/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

// Read adapters for the page and terminal packs. They are toolkit-free: the web and terminal wrappers (Orbylis Web's WebKit
// wrapper, the ghostty-gtk wrapper) supply the one thing that needs the toolkit, and these classes do the rest, so every app
// that shows a page or a terminal gives the model the same, capped text.

/**
 * The most characters the web and terminal adapters give a model. The start of a page and the end of terminal output
 * are kept.
 */
public const int ADAPTER_MAX_CHARS = 20000;

/** Runs a script in a web page; supplied by the toolkit's web view wrapper. */
public abstract class ScriptRunner : Object {
    /** Runs a script in the page and returns its result as text. */
    public abstract async string run_script (string script) throws Error;
}

/**
 * A {@link Marble.PageProvider} over a {@link Marble.ScriptRunner}. Its scripts only read: they never click, type,
 * navigate or submit.
 */
public class WebPageProvider : Object, PageProvider {
    /** What runs the scripts. */
    public ScriptRunner runner { get; construct; }

    /** The script that reads the page's rendered text. */
    public const string TEXT_SCRIPT = "(function(){var b=document.body;return b?String(b.innerText||''):'';})()";
    /** The script that reads the selected text. */
    public const string SELECTION_SCRIPT = "(function(){var s=window.getSelection();return s?String(s):'';})()";
    /** The script that lists up to 200 distinct web links, one per line with their text. */
    public const string LINKS_SCRIPT = "(function(){var seen={},out=[];var as=document.querySelectorAll('a[href]');"
        + "for(var i=0;i<as.length&&out.length<200;i++){var h=as[i].href;if(!/^https?:/i.test(h)||seen[h])continue;seen[h]=1;"
        + "var t=(as[i].innerText||as[i].getAttribute('aria-label')||'').replace(/\\s+/g,' ').trim();out.push((t||h)+' - '+h);}"
        + "return out.join('\\n');})()";

    /** Makes a provider over a script runner. */
    public WebPageProvider (ScriptRunner runner) {
        Object (runner: runner);
    }

    public async string read_text () throws Error {
        return TerminalText.limit (tidy (yield runner.run_script (TEXT_SCRIPT)), ADAPTER_MAX_CHARS, false);
    }

    public async string read_selection () throws Error {
        return TerminalText.limit (tidy (yield runner.run_script (SELECTION_SCRIPT)), ADAPTER_MAX_CHARS, false);
    }

    public async string find_links () throws Error {
        var links = (yield runner.run_script (LINKS_SCRIPT)).strip ();
        return links != "" ? TerminalText.limit (links, ADAPTER_MAX_CHARS, false) : "There are no links on this page.";
    }

    /** Shows a translation on the page. Fails unless a subclass implements it. */
    public virtual async void show_translation (string text) throws Error {
        throw new ToolError.FAILED ("This page cannot show a translation.");
    }

    // Runs of blank lines are one blank line
    private static string tidy (string text) {
        try {
            return new Regex ("\\n{3,}").replace (text.strip (), -1, 0, "\n\n");
        } catch (RegexError e) {
            return text.strip ();
        }
    }
}

/** The raw text of a terminal; supplied by the toolkit's terminal wrapper. */
public abstract class TerminalSource : Object {
    /** The output of the last command. */
    public abstract async string last_output () throws Error;
    /** The selected text. */
    public abstract async string selection () throws Error;
}

/**
 * A {@link Marble.TerminalProvider} over a {@link Marble.TerminalSource}: control codes are removed and the end of long
 * output is kept.
 */
public class CleanTerminalProvider : Object, TerminalProvider {
    /** Where the text comes from. */
    public TerminalSource source { get; construct; }

    /** Makes a provider over a terminal source. */
    public CleanTerminalProvider (TerminalSource source) {
        Object (source: source);
    }

    public async string read_last_output () throws Error {
        return TerminalText.limit (TerminalText.clean (yield source.last_output ()), ADAPTER_MAX_CHARS, true);
    }

    public async string read_selection () throws Error {
        return TerminalText.limit (TerminalText.clean (yield source.selection ()), ADAPTER_MAX_CHARS, true);
    }
}

/** Helpers for text given to a model. */
public class TerminalText : Object {
    /**
     * Removes escape sequences and control characters, keeps tabs and newlines, and lets a carriage return overwrite
     * its line as a terminal does.
     */
    public static string clean (string raw) {
        var out_text = new StringBuilder ();
        var line = new StringBuilder ();
        unowned uint8[] d = raw.data;
        int i = 0;
        var n = d.length;
        while (i < n) {
            uint8 c = d[i];
            if (c == 0x1b) {
                i++;
                if (i >= n) break;
                if (d[i] == 0x5b) {
                    // CSI: parameters, then a final byte 0x40 to 0x7e
                    i++;
                    while (i < n && !(d[i] >= 0x40 && d[i] <= 0x7e)) i++;
                    i++;
                } else if (d[i] == 0x5d) {
                    // OSC: up to BEL or ESC \
                    i++;
                    while (i < n && d[i] != 0x07 && !(d[i] == 0x1b && i + 1 < n && d[i + 1] == 0x5c)) i++;
                    i += (i < n && d[i] == 0x1b) ? 2 : 1;
                } else {
                    i++;
                }
                continue;
            }
            if (c == 0x0d) {
                if (i + 1 < n && d[i + 1] == 0x0a) {
                    i++;
                    continue;
                }
                line.truncate (0);
                i++;
                continue;
            }
            if (c == 0x0a) {
                out_text.append (line.str);
                out_text.append_c ('\n');
                line.truncate (0);
            } else if (c == 0x09 || c >= 0x20 && c != 0x7f) {
                line.append_c ((char) c);
            }
            i++;
        }
        out_text.append (line.str);
        return out_text.str.make_valid ().strip ();
    }

    /**
     * Cuts text to at most max characters, with a note where it was cut.
     *
     * @param keep_end true to keep the end of the text, false to keep the start
     */
    public static string limit (string text, int max, bool keep_end) {
        if (text.char_count () <= max) return text;
        if (keep_end) {
            var from = text.index_of_nth_char (text.char_count () - max);
            return "[earlier output left out]\n" + text.substring (from);
        }
        var to = text.index_of_nth_char (max);
        return text.substring (0, to) + "\n[the rest left out]";
    }
}

}
