// The per-app choices against one backend. usage: prefs-test gsettings | asks <socket> <never socket> | service <socket> first|second
// gsettings: no service is there, so the choices go through org.orbylis.ai (run with GSETTINGS_BACKEND=memory).
// asks: a stand-in answering as the service does to a sandboxed app, which it asks about itself; the second is set to Never.
// service: the real model service on <socket>; "first" picks and agrees, "second" (after a restart) finds them still there.
void check (bool ok, string what) {
    if (!ok) {
        printerr ("FAIL: %s\n", what);
        Process.exit (1);
    }
}

int main (string[] args) {
    var mode = args[1];
    var cloud = new Marble.ChatModel ("claude:model", "Claude", "chat") { origin = "cloud:anthropic", provider = "anthropic" };
    if (mode == "gsettings") {
        var prefs = new Marble.ModelPrefs ("org.example.App");
        var other = new Marble.ModelPrefs ("org.example.Other");
        check (prefs.chosen_model () == null, "a model was chosen before the person picked one");
        check (prefs.cloud_policy () == Marble.CloudPolicy.ASK, "the default policy is not Ask each time");
        int changes = 0;
        prefs.changed.connect (() => changes++);
        prefs.choose_model ("mid");
        check (new Marble.ModelPrefs ("org.example.App").chosen_model () == "mid", "the choice was not kept in GSettings");
        check (other.chosen_model () == null, "a choice leaked to another app");
        check (prefs.needs_consent (cloud), "a cloud model did not ask first");
        prefs.remember_consent ("cloud:anthropic");
        prefs.remember_consent ("cloud:anthropic");
        check (new Marble.ModelPrefs ("org.example.App").consented ("cloud:anthropic"), "the agreement was not kept");
        check (!new Marble.ModelPrefs ("org.example.Other").consented ("cloud:anthropic"), "an agreement leaked to another app");
        prefs.set_cloud_policy (Marble.CloudPolicy.NEVER);
        check (!new Marble.ModelPrefs ("org.example.App").allows (cloud), "Never was not kept");
        prefs.forget_consent ();
        check (!prefs.consented ("cloud:anthropic"), "the agreement was not forgotten");
        // GSettings tells the app when AI Settings (or anything else) changes a value
        var ctx = MainContext.default ();
        while (ctx.iteration (false)) {}
        check (changes >= 4, "the change signal did not fire (%d)".printf (changes));
        print ("gsettings prefs ok\n");
        return 0;
    }

    if (mode == "asks") {
        var prefs = new Marble.ModelPrefs ("org.example.App", null, args[2]);
        check (prefs.allows (cloud), "a cloud model is not offered");
        check (!prefs.needs_consent (cloud), "the app would ask as well as the service");
        int changes = 0;
        prefs.changed.connect (() => changes++);
        prefs.remember_consent ("cloud:anthropic");
        check (changes == 0, "the app tried to record an agreement");
        check (!new Marble.ModelPrefs ("org.example.App", null, args[3]).allows (cloud), "Never does not hold");
        print ("service asks ok\n");
        return 0;
    }

    var socket = args[2];
    var phase = args[3];
    var loop = new MainLoop ();
    int rc = 0;
    var client = new Marble.ModelsClient (socket);
    client.list_models.begin (null, (o, r) => {
        try {
            var models = client.list_models.end (r);
            var names = new string[0];
            foreach (var m in models.data) names += "%s/%s/%s".printf (m.id, m.device, m.tools ? "tools" : "words");
            print ("models: %s\n", string.joinv (", ", names));
            check (models.length >= 2, "the service listed %u models".printf (models.length));
            var prefs = new Marble.ModelPrefs ("org.example.App", null, socket);
            if (phase == "first") {
                check (prefs.chosen_model () == null, "a model was chosen at the start");
                prefs.choose_model (models[1].id);
                prefs.remember_consent ("cloud:anthropic");
                check (prefs.chosen_model () == models[1].id, "the choice was not read back");
            } else {
                check (prefs.chosen_model () == models[1].id, "the choice did not survive the restart: %s".printf (prefs.chosen_model () ?? "none"));
                check (prefs.consented ("cloud:anthropic"), "the agreement did not survive the restart");
                prefs.forget_consent ();
                check (!prefs.consented ("cloud:anthropic"), "the agreement was not forgotten");
            }
            print ("service prefs %s ok\n", phase);
        } catch (Error e) {
            printerr ("FAIL: %s\n", e.message);
            rc = 1;
        }
        loop.quit ();
    });
    loop.run ();
    return rc;
}
