package com.star.desktop.ui.app

import com.star.proto.Config
import com.star.proto.VideoEncodeSettings

/**
 * What a sequence's config keeps about rendering its video (macOS `recordRenderAnswer` and `recordRenderSettings`), so that a resumed
 * sequence need not ask again. Pure: [AppViewModel] reads the session's config, applies one of these, and sends it back.
 */
object RenderAnswer {
    /** The answer to "render the video after processing?" in [config], with the [settings] chosen for it when there are any. */
    fun answered(config: Config.Builder, render: Boolean, settings: VideoEncodeSettings?) {
        config.setRenderVideoAfterProcessing(render)
        if (render && settings != null) rendering(config, settings)
    }

    /** The settings a video is being rendered with. Not an answer to the question. */
    fun rendering(config: Config.Builder, settings: VideoEncodeSettings) {
        config.setVideo(settings)
    }
}
