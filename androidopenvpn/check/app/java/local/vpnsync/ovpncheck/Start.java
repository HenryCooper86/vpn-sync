package local.vpnsync.ovpncheck;

import android.app.Activity;
import android.content.Intent;
import android.net.VpnService;
import android.os.Bundle;
import android.util.Log;

/** am start -n local.vpnsync.ovpncheck/.Start --es do WHAT ...: handed on to the service. */
public final class Start extends Activity {
    @Override protected void onCreate(Bundle b) { super.onCreate(b); pass(getIntent()); }
    @Override protected void onNewIntent(Intent i) { super.onNewIntent(i); pass(i); }
    private void pass(Intent i) {
        String what = i.getStringExtra("do");
        if (what == null) return;
        if (VpnService.prepare(this) != null) { Log.i("ovpncheck", "BAD no consent"); Log.i("ovpncheck", "DONE " + what); return; }
        startService(new Intent(this, CheckService.class).putExtras(i));
    }
}
