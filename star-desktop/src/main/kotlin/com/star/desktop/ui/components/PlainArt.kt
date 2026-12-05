package com.star.desktop.ui.components

import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier

/** When `true`, art lays out at its normal size but draws no bitmap (the Windows gherkin runner, ticket #1607). Never set in shipping. */
const val PLAIN_ART_PROPERTY = "star.gherkin.plainArt"

fun plainArt(): Boolean = System.getProperty(PLAIN_ART_PROPERTY) == "true"

/** When `true`, frame pictures (main view, filmstrip cells, processing thumbnail) lay out as usual but draw no bitmap (ticket #1631). Never set in shipping. */
const val PLAIN_PICTURES_PROPERTY = "star.gherkin.plainPictures"

fun plainPictures(): Boolean = System.getProperty(PLAIN_PICTURES_PROPERTY) == "true"

/** Stands in for an art image: the same [modifier] (so the same size), nothing drawn. */
@Composable
internal fun PlainArtSpacer(modifier: Modifier) = Spacer(modifier)
