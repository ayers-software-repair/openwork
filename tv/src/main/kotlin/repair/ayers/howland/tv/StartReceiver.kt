// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Connects again after the TV restarts or the app is updated. An unpaired TV starts nothing. */
class StartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val known = intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED
        if (known && Vault(context).isPaired) LinkService.start(context)
    }
}
