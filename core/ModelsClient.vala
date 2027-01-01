/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop
 */

namespace Marble {

/** Why a request to the model service did not succeed. */
public errordomain ModelsError {
    /** The model service is not running, or did not answer. */
    UNAVAILABLE,
    /** The service runs, but no model that could do this is installed. */
    NO_MODEL,
    /** AI is turned off in AI Settings: the service refuses requests. */
    DISABLED,
    /**
     * The model is being installed right now. Follow it with a {@link Marble.InstallWatch} instead of reporting it as
     * missing.
     */
    INSTALLING,
    /** Any other failure; the message says what went wrong. */
    FAILED
}

/** A picture, a song or a video made by the model service. */
public class MediaResult : Object {
    /** The file's contents. */
    public Bytes bytes { get; construct; }
    /** The file's MIME type as the service sent it, or application/octet-stream when it sent none. */
    public string content_type { get; construct; }

    /** Wraps the contents of a generated file and its MIME type. */
    public MediaResult (Bytes bytes, string content_type) {
        Object (bytes: bytes, content_type: content_type);
    }
}

/** A model that can be asked questions, as the model service describes it. */
public class ChatModel : Object {
    /** The service's identifier for the model, sent with each request. */
    public string id { get; construct; }
    /** The model's name, to show the person. */
    public string name { get; construct; }
    /** The catalog's kind of model, such as "chat" or "coding". */
    public string kind { get; construct; }
    /** A small model, from the catalog: quick, but easily misled by text it reads. */
    public bool small { get; set; default = false; }
    /** Whether the model can call tools. The helper on the neural processor answers in words only. */
    public bool tools { get; set; default = false; }
    /** Who serves the model; "orbylis" for the models on this computer. */
    public string provider { get; set; default = "orbylis"; }
    /**
     * Where the model runs: "local", "paired:<computer>" or "cloud:<provider>". Anything but "local" leaves this
     * computer.
     */
    public string origin { get; set; default = "local"; }
    /** Where it would run on this computer: "npu", "gpu", "gpu-offload" or "cpu"; empty when not known or not local. */
    public string device { get; set; default = ""; }
    /** The longest prompt and answer together, in tokens; 0 when not known. */
    public int context { get; set; default = 0; }
    /** The catalog's ordering of how capable a model is, higher is better; 0 when not ranked. */
    public int rank { get; set; default = 0; }

    /** Whether the model runs on this computer. */
    public bool is_local {
        get { return origin == "local"; }
    }

    /** Whether the model is served by a cloud provider. */
    public bool is_cloud {
        get { return origin.has_prefix ("cloud:"); }
    }

    /** Describes a model with its identifier, name and kind. */
    public ChatModel (string id, string name, string kind) {
        Object (id: id, name: name, kind: kind);
    }
}

/**
 * A model that completes code in the middle of a file.
 *
 * The prompt is built from the text before the cursor, the text after it and the model's own marker tokens.
 */
public class CompletionModel : Object {
    /** The service's identifier for the model. */
    public string id { get; construct; }
    /** The model's marker that goes before the text preceding the cursor. */
    public string fim_prefix { get; construct; }
    /** The model's marker that goes before the text following the cursor. */
    public string fim_suffix { get; construct; }
    /** The model's marker after which the model writes what goes between. */
    public string fim_middle { get; construct; }

    /** Describes a completion model and its fill-in-the-middle markers. */
    public CompletionModel (string id, string fim_prefix, string fim_suffix, string fim_middle) {
        Object (id: id, fim_prefix: fim_prefix, fim_suffix: fim_suffix, fim_middle: fim_middle);
    }
}

/** One tool call a model asked for. */
public class ToolCallRequest : Object {
    /** The call's identifier, which the answer to it must carry. */
    public string id { get; set; default = ""; }
    /** The name of the tool the model wants to use. */
    public string name { get; set; default = ""; }
    /** The arguments as the model wrote them, as JSON text. */
    public string arguments { get; set; default = "{}"; }
}

/** What one request to the model came back with: words, tool calls, or both. */
public class ChatReply : Object {
    /** The words of the answer. */
    public string content { get; set; default = ""; }
    /** What a reasoning model thought before answering. It must go back with the tool calls it led to. */
    public string reasoning { get; set; default = ""; }
    /** The tool calls the model asked for, in order. */
    public GenericArray<ToolCallRequest> calls { get; set; default = new GenericArray<ToolCallRequest> (); }
    /** Why the model stopped, as the service reports it, such as "length" when it ran out of tokens. */
    public string finish_reason { get; set; default = ""; }
}

/**
 * Talks to the desktop's model service over its Unix socket, which is private to the user.
 *
 * It finds a model to use, asks questions whose answers arrive in pieces, and follows installs.
 */
public class ModelsClient : Object {
    /** Receives each piece of an answer as it arrives. */
    public delegate void DeltaFunc (string text);

    private Soup.Session session;

    /**
     * Which app is asking, for the per-app choices the service keeps.
     *
     * A sandboxed app is recognized by the service itself; a native app is named here.
     */
    public string app_id { get; set; default = ""; }
    /**
     * Set when the question is about private content (a private browser window, encrypted mail): the service then never
     * sends it to a cloud provider.
     */
    public bool private_content { get; set; default = false; }
    /**
     * Set when the person has agreed to send a request to a model outside this computer. It is only sent with requests
     * to such models.
     *
     * The service takes a native app's word for this. It does not take a sandboxed app's: it asks the person itself and
     * holds the request until they answer, and a no comes back as {@link Marble.ModelsError.FAILED}.
     */
    public bool consent_given { get; set; default = false; }
    /**
     * For {@link Marble.ModelsClient.ask}: false tells a model that reasons before answering to answer straight away.
     */
    public bool thinking { get; set; default = true; }
    /**
     * For {@link Marble.ModelsClient.ask} and {@link Marble.ModelsClient.ask_json}: the longest answer to make, in
     * tokens; 0 leaves it to the model's server.
     */
    public int max_tokens { get; set; default = 0; }

    // Tells the service who is asking and what the person agreed to. Only requests for a model outside this computer
    // carry the agreement; it applies to one request.
    private void stamp (Soup.Message msg, ChatModel model) {
        var h = msg.get_request_headers ();
        if (app_id != "") h.append ("X-Orbylis-App", app_id);
        if (private_content) h.append ("X-Orbylis-Private", "1");
        if (!model.is_local && consent_given) h.append ("X-Orbylis-Consent", "yes");
    }

    // A refusal from the service comes with words that name the provider; use them. AI being off is its own case.
    private async void refuse (Soup.Message msg, InputStream input, Cancellable? cancel) throws Error {
        string? text = null;
        string? kind = null;
        try {
            var buf = new uint8[16384];
            var n = yield input.read_async (buf, Priority.DEFAULT, cancel);
            if (n > 0) {
                var parser = new Json.Parser ();
                parser.load_from_data ((string) buf[0:n]);
                var e = parser.get_root ().get_object ().get_object_member ("error");
                if (e.has_member ("message")) text = e.get_string_member ("message");
                if (e.has_member ("type")) kind = e.get_string_member ("type");
            }
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            // No readable body: the generic words below
        }
        if (msg.status_code == 403 && (kind == null || kind == "ai_disabled")) throw new ModelsError.DISABLED ("AI is turned off.");
        if (msg.status_code == 409 && kind == "model_installing") throw new ModelsError.INSTALLING ("%s", text ?? "The model is still being installed.");
        throw new ModelsError.FAILED ("%s", text ?? "The model could not answer (%u).".printf (msg.status_code));
    }

    /**
     * Makes a client for the service's socket.
     *
     * @param socket_path the socket to use; by default the one named by ORBYLIS_MODELS_SOCKET, else
     * orbylis-models/api.sock in the user's runtime folder
     */
    public ModelsClient (string? socket_path = null) {
        var path = socket_path ?? Environment.get_variable ("ORBYLIS_MODELS_SOCKET")
            ?? Path.build_filename (Environment.get_user_runtime_dir (), "orbylis-models", "api.sock");
        // An answer can take a while to start (the model loads the first time)
        session = (Soup.Session) Object.new (typeof (Soup.Session),
            "remote-connectable", new UnixSocketAddress (path),
            "timeout", 0u, "idle-timeout", 0u, null);
    }

    private async Json.Node get_json (string path, Cancellable? cancel) throws Error {
        var msg = new Soup.Message ("GET", "http://localhost" + path);
        Bytes reply;
        try {
            reply = yield session.send_and_read_async (msg, Priority.DEFAULT, cancel);
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            throw new ModelsError.UNAVAILABLE ("The model service is not running: %s", e.message);
        }
        if (msg.status_code == 403) throw new ModelsError.DISABLED ("AI is turned off.");
        if (msg.status_code != 200) throw new ModelsError.FAILED ("%s answered %u", path, msg.status_code);
        var parser = new Json.Parser ();
        parser.load_from_data ((string) reply.get_data (), (ssize_t) reply.get_size ());
        return parser.get_root ();
    }

    /**
     * Lists every install the service knows of, as it reports them now.
     *
     * Gives up after five seconds.
     */
    public async GenericArray<InstallStatus> get_installs () throws Error {
        var cancel = new Cancellable ();
        var limit = Timeout.add_seconds (5, () => {
            cancel.cancel ();
            return Source.REMOVE;
        });
        Json.Node? root = null;
        try {
            root = yield get_json ("/orbylis/v1/installs", cancel);
        } catch (IOError.CANCELLED e) {
            throw new ModelsError.UNAVAILABLE ("The model service did not answer.");
        } finally {
            Source.remove (limit);
        }
        var all = new GenericArray<InstallStatus> ();
        foreach (var n in root.get_object ().get_array_member ("installs").get_elements ()) {
            all.add (InstallStatus.from_json (n.get_object ()));
        }
        return all;
    }

    /**
     * Finds the install of one model.
     *
     * @return the install, or null when none is listed
     */
    public async InstallStatus? find_install (string id) throws Error {
        // Held in a variable: Vala can free a passing array before its data is walked
        var installs = yield get_installs ();
        foreach (var i in installs.data) {
            if (i.id == id) return i;
        }
        return null;
    }

    /** Asks whether a model is in the service's list of installed models. */
    public async bool is_installed (string id) throws Error {
        foreach (var n in (yield get_json ("/v1/models", null)).get_object ().get_array_member ("data").get_elements ()) {
            if (n.get_object ().get_string_member ("id") == id) return true;
        }
        return false;
    }

    /**
     * Asks the service to install a model and returns at once; the download goes on in the service. An install that is
     * already running is joined.
     *
     * Needs the session bus (a sandboxed app: --talk-name=org.orbylis.Models1).
     */
    public async void start_install (string id) throws Error {
        try {
            var bus = yield Bus.get (BusType.SESSION);
            yield bus.call ("org.orbylis.Models1", "/org/orbylis/Models1", "org.orbylis.Models1",
                            "StartInstall", new Variant ("(s)", id), null, DBusCallFlags.NONE, 10000);
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            throw new ModelsError.FAILED ("%s", e.message);
        }
    }

    /** Asks the service to stop installing a model. */
    public async void cancel_install (string id) throws Error {
        try {
            var bus = yield Bus.get (BusType.SESSION);
            yield bus.call ("org.orbylis.Models1", "/org/orbylis/Models1", "org.orbylis.Models1",
                            "CancelInstall", new Variant ("(s)", id), null, DBusCallFlags.NONE, 10000);
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            throw new ModelsError.FAILED ("%s", e.message);
        }
    }

    /**
     * Picks an installed model to ask: the first chat or coding model in the catalog, else another installed one that
     * is not for music, pictures, video or completion.
     */
    public async ChatModel find_chat_model (Cancellable? cancel = null) throws Error {
        var installed = new GenericArray<string> ();
        foreach (var n in (yield get_json ("/v1/models", cancel)).get_object ().get_array_member ("data").get_elements ()) {
            installed.add (n.get_object ().get_string_member ("id"));
        }
        if (installed.length == 0) throw new ModelsError.NO_MODEL ("No model is installed.");

        ChatModel? fallback = null;
        try {
            foreach (var n in (yield get_json ("/orbylis/v1/catalog", cancel)).get_object ().get_array_member ("models").get_elements ()) {
                var o = n.get_object ();
                var id = o.get_string_member ("id");
                bool is_installed = false;
                foreach (var i in installed.data) {
                    if (i == id) is_installed = true;
                }
                if (!is_installed) continue;
                var kind = o.get_string_member ("kind");
                var model = new ChatModel (id, o.get_string_member ("name"), kind);
                model.small = o.has_member ("small") && o.get_boolean_member ("small");
                model.tools = o.has_member ("tools") && o.get_boolean_member ("tools");
                if (kind == "chat" || kind == "coding") return model;
                if (fallback == null && kind != "music" && kind != "image" && kind != "video" && kind != "completion") fallback = model;
            }
        } catch (ModelsError.UNAVAILABLE e) {
            throw e;
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            debug ("No catalog: %s", e.message);
        }
        if (fallback != null) return fallback;
        throw new ModelsError.NO_MODEL ("No chat model is installed.");
    }

    /**
     * Lists every installed chat and coding model this computer can run now, in the catalog's order, each with where it
     * would run.
     *
     * Models of paired computers and cloud providers are not listed.
     */
    public async GenericArray<ChatModel> list_local_chat_models (Cancellable? cancel = null) throws Error {
        var installed = new GenericSet<string> (str_hash, str_equal);
        foreach (var n in (yield get_json ("/v1/models", cancel)).get_object ().get_array_member ("data").get_elements ()) {
            installed.add (n.get_object ().get_string_member ("id"));
        }
        var models = new GenericArray<ChatModel> ();
        foreach (var n in (yield get_json ("/orbylis/v1/catalog", cancel)).get_object ().get_array_member ("models").get_elements ()) {
            var o = n.get_object ();
            var id = o.get_string_member ("id");
            var kind = o.get_string_member ("kind");
            if (!installed.contains (id) || (kind != "chat" && kind != "coding")) continue;
            var model = new ChatModel (id, o.get_string_member ("name"), kind);
            model.small = o.has_member ("small") && o.get_boolean_member ("small");
            model.tools = o.has_member ("tools") && o.get_boolean_member ("tools");
            if (o.has_member ("fit")) model.device = o.get_object_member ("fit").get_string_member ("placement");
            if (o.has_member ("context")) model.context = (int) o.get_int_member ("context");
            if (o.has_member ("debug_rank")) model.rank = (int) o.get_int_member ("debug_rank");
            if (model.device != "none") models.add (model);
        }
        return models;
    }

    /**
     * Picks a model for short work in the background: the preferred one if it is still here, else one on the neural
     * processor, else the first there is.
     *
     * @param preferred_id the identifier of the model to use if possible
     */
    public async ChatModel find_summary_model (string preferred_id = "", Cancellable? cancel = null) throws Error {
        var models = yield list_local_chat_models (cancel);
        if (models.length == 0) throw new ModelsError.NO_MODEL ("No chat model is installed.");
        foreach (var model in models.data) {
            if (model.id == preferred_id) return model;
        }
        foreach (var model in models.data) {
            if (model.device == "npu") return model;
        }
        return models[0];
    }

    /**
     * Picks the most capable model on this computer, for work whose quality matters more than speed: not a small one,
     * the highest ranked, and among equals the one with the longest context.
     */
    public async ChatModel find_best_chat_model (Cancellable? cancel = null) throws Error {
        ChatModel? best = null;
        var models = yield list_local_chat_models (cancel);
        foreach (var model in models.data) {
            if (model.small) continue;
            if (best == null || model.rank > best.rank || (model.rank == best.rank && model.context > best.context)) best = model;
        }
        if (best == null) throw new ModelsError.NO_MODEL ("No capable chat model is installed.");
        return best;
    }

    /**
     * Lists the installed chat and coding models the person can pick between, each saying who serves it and where it
     * runs.
     *
     * With a service too old to list them, gives one model, as {@link Marble.ModelsClient.find_chat_model} picks it.
     */
    public async GenericArray<ChatModel> list_models (Cancellable? cancel = null) throws Error {
        var models = new GenericArray<ChatModel> ();
        Json.Node? root = null;
        try {
            root = yield get_json ("/orbylis/v1/models", cancel);
        } catch (ModelsError.FAILED e) {
            models.add (yield find_chat_model (cancel));
            return models;
        }
        foreach (var n in root.get_object ().get_array_member ("models").get_elements ()) {
            var o = n.get_object ();
            var kind = o.get_string_member ("kind");
            if (kind != "chat" && kind != "coding") continue;
            var model = new ChatModel (o.get_string_member ("id"), o.get_string_member ("name"), kind);
            model.small = o.has_member ("small") && o.get_boolean_member ("small");
            model.tools = !o.has_member ("tools") || o.get_boolean_member ("tools");
            if (o.has_member ("provider")) model.provider = o.get_string_member ("provider");
            if (o.has_member ("where")) model.origin = o.get_string_member ("where");
            if (o.has_member ("device")) model.device = o.get_string_member ("device");
            models.add (model);
        }
        if (models.length == 0) throw new ModelsError.NO_MODEL ("No chat model is installed.");
        return models;
    }

    /**
     * Asks one question and streams the answer.
     *
     * @param model the model to ask
     * @param system an optional system message
     * @param user the question
     * @param on_delta called with each piece of the answer as it arrives
     * @return the whole answer
     */
    public async string ask (ChatModel model, string? system, string user, DeltaFunc? on_delta, Cancellable? cancel = null) throws Error {
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("model").add_string_value (model.id);
        b.set_member_name ("stream").add_boolean_value (true);
        if (!thinking) {
            b.set_member_name ("chat_template_kwargs").begin_object ();
            b.set_member_name ("enable_thinking").add_boolean_value (false).end_object ();
        }
        if (max_tokens > 0) b.set_member_name ("max_tokens").add_int_value (max_tokens);
        b.set_member_name ("messages").begin_array ();
        if (system != null && system != "") {
            b.begin_object ().set_member_name ("role").add_string_value ("system");
            b.set_member_name ("content").add_string_value (system).end_object ();
        }
        b.begin_object ().set_member_name ("role").add_string_value ("user");
        b.set_member_name ("content").add_string_value (user).end_object ();
        b.end_array ().end_object ();
        var gen = new Json.Generator ();
        gen.root = b.get_root ();

        var msg = new Soup.Message ("POST", "http://localhost/v1/chat/completions");
        msg.set_request_body_from_bytes ("application/json", new Bytes (gen.to_data (null).data));
        stamp (msg, model);
        InputStream input;
        try {
            input = yield session.send_async (msg, Priority.DEFAULT, cancel);
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            throw new ModelsError.UNAVAILABLE ("The model service is not running: %s", e.message);
        }
        if (msg.status_code != 200) yield refuse (msg, input, cancel);

        var lines = new DataInputStream (input);
        var whole = new StringBuilder ();
        string? line;
        while ((line = yield lines.read_line_async (Priority.DEFAULT, cancel)) != null) {
            if (!line.has_prefix ("data:")) continue;
            var data = line.substring (5).strip ();
            if (data == "[DONE]") break;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (data);
                var choices = parser.get_root ().get_object ().get_array_member ("choices");
                if (choices.get_length () == 0) continue;
                var delta = choices.get_object_element (0).get_object_member ("delta");
                if (delta.has_member ("content") && !delta.get_null_member ("content")) {
                    var piece = delta.get_string_member ("content");
                    whole.append (piece);
                    if (on_delta != null) on_delta (piece);
                }
            } catch (Json.ParserError e) {
                debug ("Skipping a piece: %s", e.message);
            }
        }
        return whole.str;
    }

    /**
     * Asks for an answer that is a JSON object of the given shape, in one piece and without reasoning first.
     *
     * A model on the neural processor does not follow the shape, so the caller still has to check what comes back.
     *
     * @param schema a JSON schema for the answer
     * @return the object the model answered with
     */
    public async Json.Object ask_json (ChatModel model, string? system, string user, Json.Object schema,
                                       Cancellable? cancel = null) throws Error {
        var messages = new Json.Array ();
        if (system != null && system != "") messages.add_object_element (text_message ("system", system));
        messages.add_object_element (text_message ("user", user));

        var named = new Json.Object ();
        named.set_string_member ("name", "answer");
        named.set_object_member ("schema", schema);
        var format = new Json.Object ();
        format.set_string_member ("type", "json_schema");
        format.set_object_member ("json_schema", named);
        var kwargs = new Json.Object ();
        kwargs.set_boolean_member ("enable_thinking", false);

        var root = new Json.Object ();
        root.set_string_member ("model", model.id);
        root.set_boolean_member ("stream", false);
        root.set_double_member ("temperature", 0.2);
        if (max_tokens > 0) root.set_int_member ("max_tokens", max_tokens);
        root.set_object_member ("chat_template_kwargs", kwargs);
        root.set_object_member ("response_format", format);
        root.set_array_member ("messages", messages);
        var gen = new Json.Generator ();
        var node = new Json.Node (Json.NodeType.OBJECT);
        node.set_object (root);
        gen.root = node;

        var msg = new Soup.Message ("POST", "http://localhost/v1/chat/completions");
        msg.set_request_body_from_bytes ("application/json", new Bytes (gen.to_data (null).data));
        stamp (msg, model);
        InputStream input;
        try {
            input = yield session.send_async (msg, Priority.DEFAULT, cancel);
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            throw new ModelsError.UNAVAILABLE ("The model service is not running: %s", e.message);
        }
        if (msg.status_code != 200) yield refuse (msg, input, cancel);
        var body = new MemoryOutputStream.resizable ();
        yield body.splice_async (input, OutputStreamSpliceFlags.CLOSE_SOURCE, Priority.DEFAULT, cancel);
        body.write ("\0".data[0:1]);
        body.close ();

        try {
            var parser = new Json.Parser ();
            parser.load_from_data ((string) body.get_data ());
            var choice = parser.get_root ().get_object ().get_array_member ("choices").get_object_element (0);
            if (choice.has_member ("finish_reason") && !choice.get_null_member ("finish_reason")
                && choice.get_string_member ("finish_reason") == "length") {
                throw new ModelsError.FAILED ("The answer was cut off.");
            }
            var answer = new Json.Parser ();
            answer.load_from_data (choice.get_object_member ("message").get_string_member ("content"));
            var result = answer.get_root ();
            if (result == null || result.get_node_type () != Json.NodeType.OBJECT) {
                throw new ModelsError.FAILED ("The model did not answer with an object.");
            }
            return result.dup_object ();
        } catch (ModelsError e) {
            throw e;
        } catch (Error e) {
            throw new ModelsError.FAILED ("The model's answer could not be read: %s", e.message);
        }
    }

    private static Json.Object text_message (string role, string content) {
        var o = new Json.Object ();
        o.set_string_member ("role", role);
        o.set_string_member ("content", content);
        return o;
    }

    /**
     * Runs one round of a conversation.
     *
     * The words arrive through on_delta; tool calls are put together from their pieces and returned with the reply.
     *
     * @param messages the messages so far, in OpenAI chat form
     * @param tools the tools the model may call, or null for none
     */
    public async ChatReply chat (ChatModel model, Json.Array messages, Json.Array? tools, DeltaFunc? on_delta,
                                 Cancellable? cancel = null) throws Error {
        return yield chat_round (model, messages, tools, false, on_delta, cancel);
    }

    // With no_calls the model still sees the tools but is told to answer in words. Some models, not shown the tools they
    // have been calling, write one more call as text
    internal async ChatReply chat_round (ChatModel model, Json.Array messages, Json.Array? tools, bool no_calls,
                                         DeltaFunc? on_delta, Cancellable? cancel) throws Error {
        var root = new Json.Object ();
        root.set_string_member ("model", model.id);
        root.set_boolean_member ("stream", true);
        root.set_array_member ("messages", messages.ref ());
        if (tools != null && tools.get_length () > 0) {
            root.set_array_member ("tools", tools.ref ());
            if (no_calls) root.set_string_member ("tool_choice", "none");
        }
        var gen = new Json.Generator ();
        var node = new Json.Node (Json.NodeType.OBJECT);
        node.set_object (root);
        gen.root = node;

        var msg = new Soup.Message ("POST", "http://localhost/v1/chat/completions");
        msg.set_request_body_from_bytes ("application/json", new Bytes (gen.to_data (null).data));
        stamp (msg, model);
        InputStream input;
        try {
            input = yield session.send_async (msg, Priority.DEFAULT, cancel);
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            throw new ModelsError.UNAVAILABLE ("The model service is not running: %s", e.message);
        }
        if (msg.status_code != 200) yield refuse (msg, input, cancel);

        var reply = new ChatReply ();
        var whole = new StringBuilder ();
        var thought = new StringBuilder ();
        var names = new HashTable<int, string> (direct_hash, direct_equal);
        var ids = new HashTable<int, string> (direct_hash, direct_equal);
        var args = new HashTable<int, StringBuilder> (direct_hash, direct_equal);
        int highest = -1;
        var lines = new DataInputStream (input);
        string? line;
        while ((line = yield lines.read_line_async (Priority.DEFAULT, cancel)) != null) {
            if (!line.has_prefix ("data:")) continue;
            var data = line.substring (5).strip ();
            if (data == "[DONE]") break;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (data);
                var choices = parser.get_root ().get_object ().get_array_member ("choices");
                if (choices.get_length () == 0) continue;
                var choice = choices.get_object_element (0);
                if (choice.has_member ("finish_reason") && !choice.get_null_member ("finish_reason")) {
                    reply.finish_reason = choice.get_string_member ("finish_reason");
                }
                if (!choice.has_member ("delta")) continue;
                var delta = choice.get_object_member ("delta");
                if (delta.has_member ("content") && !delta.get_null_member ("content")) {
                    var piece = delta.get_string_member ("content");
                    whole.append (piece);
                    if (on_delta != null) on_delta (piece);
                }
                if (delta.has_member ("reasoning_content") && !delta.get_null_member ("reasoning_content")) {
                    thought.append (delta.get_string_member ("reasoning_content"));
                }
                if (delta.has_member ("tool_calls") && !delta.get_null_member ("tool_calls")) {
                    foreach (var element in delta.get_array_member ("tool_calls").get_elements ()) {
                        var call = element.get_object ();
                        int index = call.has_member ("index") ? (int) call.get_int_member ("index") : highest + 1;
                        if (index > highest) highest = index;
                        if (call.has_member ("id") && !call.get_null_member ("id")) ids[index] = call.get_string_member ("id");
                        if (!call.has_member ("function")) continue;
                        var fn = call.get_object_member ("function");
                        if (fn.has_member ("name") && !fn.get_null_member ("name")) names[index] = fn.get_string_member ("name");
                        if (fn.has_member ("arguments") && !fn.get_null_member ("arguments")) {
                            if (args[index] == null) args[index] = new StringBuilder ();
                            args[index].append (fn.get_string_member ("arguments"));
                        }
                    }
                }
            } catch (Json.ParserError e) {
                debug ("Skipping a piece: %s", e.message);
            }
        }
        reply.content = whole.str;
        reply.reasoning = thought.str;
        for (int i = 0; i <= highest; i++) {
            if (names[i] == null) continue;
            reply.calls.add (new ToolCallRequest () {
                id = ids[i] ?? "call_%d".printf (i),
                name = names[i],
                arguments = args[i] != null && args[i].str.strip () != "" ? args[i].str : "{}"
            });
        }
        return reply;
    }

    /**
     * Has the model service make a picture, a song or a video.
     *
     * @param route "images/generate", "videos/generate" or "music/generate"
     * @param request the JSON body that route takes
     * @return the file's contents and MIME type
     */
    public async MediaResult generate_media (string route, Json.Object request, Cancellable? cancel = null) throws Error {
        var gen = new Json.Generator ();
        var node = new Json.Node (Json.NodeType.OBJECT);
        node.set_object (request);
        gen.root = node;
        var msg = new Soup.Message ("POST", "http://localhost/orbylis/v1/" + route);
        msg.set_request_body_from_bytes ("application/json", new Bytes (gen.to_data (null).data));
        if (app_id != "") msg.get_request_headers ().append ("X-Orbylis-App", app_id);
        Bytes reply;
        try {
            reply = yield session.send_and_read_async (msg, Priority.DEFAULT, cancel);
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            throw new ModelsError.UNAVAILABLE ("The model service is not running: %s", e.message);
        }
        if (msg.status_code == 403) throw new ModelsError.DISABLED ("AI is turned off.");
        if (msg.status_code != 200) {
            string? text = null;
            try {
                var parser = new Json.Parser ();
                parser.load_from_data ((string) reply.get_data (), (ssize_t) reply.get_size ());
                var e = parser.get_root ().get_object ().get_object_member ("error");
                if (e.has_member ("message")) text = e.get_string_member ("message");
            } catch (Error e) {
            }
            if (msg.status_code == 409) throw new ModelsError.INSTALLING ("%s", text ?? "The model is still being installed.");
            if (msg.status_code == 404) throw new ModelsError.NO_MODEL ("%s", text ?? "No model for that is installed.");
            throw new ModelsError.FAILED ("%s", text ?? "The model could not make it (%u).".printf (msg.status_code));
        }
        return new MediaResult (reply, msg.get_response_headers ().get_content_type (null) ?? "application/octet-stream");
    }

    /** Picks an installed model that the catalog marks for completion and gives fill-in-the-middle markers. */
    public async CompletionModel find_completion_model (Cancellable? cancel = null) throws Error {
        var installed = new GenericArray<string> ();
        foreach (var n in (yield get_json ("/v1/models", cancel)).get_object ().get_array_member ("data").get_elements ()) {
            installed.add (n.get_object ().get_string_member ("id"));
        }
        foreach (var n in (yield get_json ("/orbylis/v1/catalog", cancel)).get_object ().get_array_member ("models").get_elements ()) {
            var o = n.get_object ();
            var id = o.get_string_member ("id");
            if (o.get_string_member ("kind") != "completion" || !o.has_member ("fim")) continue;
            bool is_installed = false;
            foreach (var i in installed.data) {
                if (i == id) is_installed = true;
            }
            if (!is_installed) continue;
            var fim = o.get_object_member ("fim");
            return new CompletionModel (id, fim.get_string_member ("prefix"), fim.get_string_member ("suffix"),
                                        fim.get_string_member ("middle"));
        }
        throw new ModelsError.NO_MODEL ("No completion model is installed.");
    }

    /**
     * Gets the text that goes between prefix and suffix, stopping at the model's own markers.
     *
     * Nothing is streamed. Cancelling stops the model.
     *
     * @param max_tokens the longest completion to make
     */
    public async string complete (CompletionModel model, string prefix, string suffix, int max_tokens = 64,
                                  Cancellable? cancel = null) throws Error {
        bool cut;
        return yield complete_marked (model, prefix, suffix, max_tokens, cancel, out cut);
    }

    /**
     * Like {@link Marble.ModelsClient.complete}, and also says whether the model ran out of tokens.
     *
     * @param cut set to true when the answer was cut off, so its last line may be half written
     */
    public async string complete_marked (CompletionModel model, string prefix, string suffix, int max_tokens,
                                         Cancellable? cancel, out bool cut) throws Error {
        cut = false;
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("model").add_string_value (model.id);
        b.set_member_name ("prompt").add_string_value (model.fim_prefix + prefix + model.fim_suffix + suffix + model.fim_middle);
        b.set_member_name ("max_tokens").add_int_value (max_tokens);
        b.set_member_name ("temperature").add_double_value (0);
        b.set_member_name ("stream").add_boolean_value (false);
        b.set_member_name ("stop").begin_array ();
        b.add_string_value (model.fim_prefix).add_string_value (model.fim_suffix).add_string_value (model.fim_middle);
        b.end_array ().end_object ();
        var gen = new Json.Generator ();
        gen.root = b.get_root ();

        var msg = new Soup.Message ("POST", "http://localhost/v1/completions");
        msg.set_request_body_from_bytes ("application/json", new Bytes (gen.to_data (null).data));
        Bytes reply;
        try {
            reply = yield session.send_and_read_async (msg, Priority.DEFAULT, cancel);
        } catch (IOError.CANCELLED e) {
            throw e;
        } catch (Error e) {
            throw new ModelsError.UNAVAILABLE ("The model service is not running: %s", e.message);
        }
        if (msg.status_code == 403) throw new ModelsError.DISABLED ("AI is turned off.");
        if (msg.status_code != 200) throw new ModelsError.FAILED ("The model could not complete (%u).", msg.status_code);
        var parser = new Json.Parser ();
        parser.load_from_data ((string) reply.get_data (), (ssize_t) reply.get_size ());
        var choices = parser.get_root ().get_object ().get_array_member ("choices");
        if (choices.get_length () == 0) return "";
        var choice = choices.get_object_element (0);
        cut = choice.has_member ("finish_reason") && !choice.get_member ("finish_reason").is_null ()
            && choice.get_string_member ("finish_reason") == "length";
        return choice.get_string_member ("text");
    }

    /**
     * True only when the service answers and says AI is turned off; an app hides its AI features then.
     *
     * A service that is not running, or one too old to know, does not count as off.
     */
    public async bool is_turned_off (Cancellable? cancel = null) {
        try {
            var status = (yield get_json ("/orbylis/v1/status", cancel)).get_object ();
            return status.has_member ("enabled") && !status.get_boolean_member ("enabled");
        } catch (Error e) {
            return false;
        }
    }

    /**
     * True when the service answers and AI is on.
     *
     * A service that is not running is started through D-Bus (a sandboxed app needs --talk-name=org.orbylis.Models1);
     * when it cannot be reached at all this is false. A service too old to report its status counts as on.
     */
    public async bool is_enabled (Cancellable? cancel = null) {
        for (int attempt = 0; attempt < 2; attempt++) {
            try {
                var status = (yield get_json ("/orbylis/v1/status", cancel)).get_object ();
                return !status.has_member ("enabled") || status.get_boolean_member ("enabled");
            } catch (ModelsError.UNAVAILABLE e) {
                if (attempt == 1 || !(yield start_service ())) return false;
            } catch (Error e) {
                // 403 cannot happen for the status route; any other answer means the service runs and knows no status
                return !(e is ModelsError.DISABLED);
            }
        }
        return false;
    }

    private async bool start_service () {
        try {
            var bus = yield Bus.get (BusType.SESSION);
            yield bus.call ("org.orbylis.Models1", "/org/orbylis/Models1", "org.freedesktop.DBus.Peer",
                            "Ping", null, null, DBusCallFlags.NONE, 5000);
            // the socket appears a moment after the name does
            yield nap (300);
            return true;
        } catch (Error e) {
            return false;
        }
    }

    private async void nap (uint ms) {
        Timeout.add (ms, () => {
            nap.callback ();
            return Source.REMOVE;
        });
        yield;
    }

    /**
     * Where the model that is loaded now runs.
     *
     * @return "gpu", "gpu-offload", "cpu" or "npu", or null when none is loaded
     */
    public async string? loaded_device () {
        try {
            var bus = yield Bus.get (BusType.SESSION);
            var reply = yield bus.call ("org.orbylis.Models1", "/org/orbylis/Models1", "org.orbylis.Models1",
                                        "GetLoaded", null, new VariantType ("(as)"), DBusCallFlags.NO_AUTO_START, 2000);
            string[] loaded;
            reply.get ("(^as)", out loaded);
            return loaded.length > 1 && loaded[1] != "" ? loaded[1] : null;
        } catch (Error e) {
            return null;
        }
    }

    /**
     * Words for a device name, such as "on the graphics card", translated.
     *
     * @param device "gpu", "gpu-offload", "npu", or anything else for the processor
     */
    public static string describe_device (string device) {
        switch (device) {
            case "gpu": return _("on the graphics card");
            case "gpu-offload": return _("on the graphics card and memory");
            case "npu": return _("on the neural processor");
            default: return _("on the processor");
        }
    }
}

}
