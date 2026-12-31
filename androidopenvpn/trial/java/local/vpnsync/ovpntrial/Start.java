package local.vpnsync.ovpntrial;

import android.app.Activity;
import android.content.Intent;
import android.net.VpnService;
import android.os.Bundle;
import android.util.Log;

/** am start -n local.vpnsync.ovpntrial/.Start --es do WHAT ...: handed on to the service. */
public final class Start extends Activity {
    @Override protected void onCreate(Bundle b) { super.onCreate(b); pass(getIntent()); }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); pass(i); }
    private void pass(Intent i) {
        if (i.getStringExtra("do") == null) return;
        if (VpnService.prepare(this) != null) { Log.e("ovpntrial", "no consent"); return; }
        startService(new Intent(this, TrialService.class).putExtras(i));
    }
}
