package com.star.desktop.domain

import com.star.desktop.data.LocalPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * "Help improve horizon detection" (macOS `HorizonSubmissionPreference`): whether star may ask to send a painted horizon to its developer.
 * The user opts in, and nothing here sends anything. Both clients are checked against `gherkin/ui/vectors/horizonSubmission.json`.
 */
enum class HorizonSubmissionPreference(
    /** What the preferences file holds: no key at all for [UNSET]. */
    val stored: String?,
) {
    /** The one-time question has not been answered. Nothing is asked or sent until it is. */
    UNSET(null),
    ASK("ask"),
    NEVER("never");

    companion object {
        /** Same key and same file as the macOS app's `UserPreferences.horizonSubmissionPreference`. */
        const val KEY = "horizonSubmissionPreference"

        /** Anything but the two answers, including a value a newer version wrote, is no answer. */
        fun fromStored(value: String?): HorizonSubmissionPreference = entries.firstOrNull { it.stored != null && it.stored == value } ?: UNSET
    }
}

/**
 * The one gate in front of the horizon submission prompt, and the one-time question that opens it. The prompt is offered through [offer]:
 * with no answer yet the question is shown first, and the prompt is held until it is answered.
 */
class HorizonSubmissionQuestion(private val prefs: LocalPreferences) {
    private var held: (() -> Unit)? = null

    private val _showing = MutableStateFlow(false)

    /** Whether the question is on screen. */
    val showing: StateFlow<Boolean> = _showing.asStateFlow()

    /**
     * Run [prompt] if the user wants to be asked, drop it if they do not, and ask which it is if they have not said. Offered again while
     * the question is up, the newer prompt replaces the held one.
     */
    fun offer(prompt: () -> Unit) {
        when (prefs.horizonSubmission) {
            HorizonSubmissionPreference.ASK -> prompt()
            HorizonSubmissionPreference.NEVER -> Unit
            HorizonSubmissionPreference.UNSET -> {
                held = prompt
                _showing.value = true
            }
        }
    }

    /** The question's answer: [ask] for "Ask each time", false for "Never". */
    fun answer(ask: Boolean) {
        if (!_showing.value) return
        val prompt = held
        held = null
        _showing.value = false
        prefs.horizonSubmission = if (ask) HorizonSubmissionPreference.ASK else HorizonSubmissionPreference.NEVER
        if (ask) prompt?.invoke()
    }
}
