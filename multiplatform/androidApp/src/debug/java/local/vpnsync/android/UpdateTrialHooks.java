package local.vpnsync.android;

import java.util.List;
import local.vpnsync.cloud.Downloads;
import local.vpnsync.store.Store;

/**
 * Debug builds only (UpdateTrial.kt): what the store keeps for the tests alone (internal in Kotlin, which Java sees
 * under these names), set for a trial of the Update button on an emulator.
 */
final class UpdateTrialHooks {
    private UpdateTrialHooks() {}

    static void prepare(Store store, String key, String version, Downloads downloads) {
        store.setUpdateKeys$vpn_sync_shared(List.of(key));
        store.setDownloads$vpn_sync_shared(downloads);
        store.setNewestSeen$vpn_sync_shared(version);
    }
}
