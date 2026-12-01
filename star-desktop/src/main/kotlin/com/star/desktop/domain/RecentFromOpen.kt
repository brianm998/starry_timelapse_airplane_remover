package com.star.desktop.domain

import com.star.desktop.data.LocalPreferences
import com.star.proto.OpenProgress

/**
 * When an open puts its sequence on Open Recent before it is over (macOS `ViewModel.recordRecent`): stard says where the session's
 * config.json is as soon as it is on disk, which is before the frames are loaded.
 */
object RecentFromOpen {
    /** Records the config [event] reports, if it reports one; true when it did. */
    fun apply(event: OpenProgress, prefs: LocalPreferences): Boolean {
        if (event.kindCase != OpenProgress.KindCase.CONFIG_WRITTEN || event.configWritten.isEmpty()) return false
        prefs.addRecentFile(event.configWritten)
        return true
    }
}
