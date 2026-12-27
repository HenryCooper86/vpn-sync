package local.vpnsync.tvapp;

import java.util.List;
import local.vpnsync.cloud.Downloads;
import local.vpnsync.tv.TvUpdate;

/** Debug builds only (UpdateTrial.kt): what the updater keeps for the tests alone, as the phone app's hooks do. */
final class UpdateTrialHooks {
    private UpdateTrialHooks() {}

    static void prepare(TvUpdate update, String key, String version, Downloads downloads) {
        update.setKeys$vpn_sync_shared(List.of(key));
        update.setDownloads$vpn_sync_shared(downloads);
        update.setNewest$vpn_sync_shared(version);
    }
}
