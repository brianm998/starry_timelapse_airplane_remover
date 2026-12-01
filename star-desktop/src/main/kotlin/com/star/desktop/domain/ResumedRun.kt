package com.star.desktop.domain

import com.star.proto.Config

/**
 * What picking a run back up does about the questions around a run (the critical warning's Restart Now, the engine restart), as the gui's
 * `restartProcessing` does. A resume is the press of the button the user already made, so it asks nothing before it starts; it still ends
 * like any other run.
 */
object ResumedRun {
    /**
     * Whether the run ends with "render a video?": yes unless the user has turned the render prompts off. It is never answered in advance, so
     * nothing renders unasked (S3: the desktop cleared the question, and a resumed run ended without one).
     */
    fun asksAboutRenderingAtTheEnd(skipRenderPrompts: Boolean): Boolean = !skipRenderPrompts

    /** What the end of a run does about the video: [render] it unasked, or [ask]; neither is nothing at all. */
    data class RenderEnd(val render: Boolean, val ask: Boolean)

    /**
     * The end of a run started by the panel's Start/Finish Processing, from the [answer] its "Render video when processing finishes" checkbox
     * leaves in the config (macOS `ReopenedRunEnd`): ticked renders with the stored settings, a No asks nothing, and a sequence never
     * answered for asks at the end unless the render prompts are off. Nothing is asked before the run.
     */
    fun finishingEnd(answer: Boolean?, skipRenderPrompts: Boolean): RenderEnd =
        RenderEnd(render = answer == true, ask = answer == null && !skipRenderPrompts)

    /** Whether the "Render video when processing finishes" checkbox is ticked for [config]: only when the user said yes. */
    fun rendersWhenFinished(config: Config?): Boolean = storedAnswer(config) == true

    /** The answer to the render question kept in [config]; null when it was never answered. */
    fun storedAnswer(config: Config?): Boolean? =
        config?.takeIf { it.hasRenderVideoAfterProcessing() }?.renderVideoAfterProcessing

    /**
     * Whether the "where this sequence left off" panel goes up over the sequence as it opens. It is for a sequence opened to look at; one
     * opened to carry on is about to run, and the panel stayed over the run (S2).
     */
    fun showsProgressPanel(resuming: Boolean): Boolean = !resuming
}
