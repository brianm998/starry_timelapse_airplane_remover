package com.star.desktop.ui.components

import androidx.compose.runtime.compositionLocalOf

/**
 * True when the UI should draw no endless animation. Compose Desktop cannot read the OS Reduce Motion setting, so this is set only
 * by the test host (@ui Gherkin features); the app leaves it false.
 */
val LocalReduceMotion = compositionLocalOf { false }
