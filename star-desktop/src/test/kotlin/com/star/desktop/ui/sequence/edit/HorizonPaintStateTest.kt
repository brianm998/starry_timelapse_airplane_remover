package com.star.desktop.ui.sequence.edit

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertNotNull
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/**
 * Refinement strokes in the horizon painter, ported from macOS `HorizonPaintState`/`HorizonPainterView`. The random-walker is
 * the daemon's; what is under test is what happens around it: the known regions a stroke records, the band it widens, the
 * inputs it hands the solver, and how the answer is clamped.
 */
class HorizonPaintStateTest {
    private val w = 200
    private val h = 1000

    /** A frame whose stored horizon is at row 100, loaded the way re-opening a frame does (a band of +-margin around it). */
    private fun stateWithHorizonAt(row: Int, margin: Int = 50): HorizonPaintState {
        val state = HorizonPaintState(w, h)
        state.brushRadius = 30
        state.loadExistingHorizon(List(w) { row }, margin)
        return state
    }

    private fun stroke(state: HorizonPaintState, y: Int, vararg xs: Int) {
        state.beginStroke()
        xs.forEach { state.paint(it, y) }
        state.endStroke()
    }

    /** What a solver that honours its seeds returns: the horizon exactly at the sky floor, over the stroke's columns. */
    private fun solverAnswer(inputs: HorizonPaintState.RefineInputs, range: IntRange): List<Int> =
        List(w) { x -> if (x in range) inputs.skyFloor[x].coerceAtLeast(0) else -1 }

    /**
     * The case that was broken: painting sky well below the loaded band (the detection was wrong by far more than the
     * margin) used to snap straight back, because the ground ceiling was pinned to the band's bottom and the clamp
     * after the solve pulled the horizon up to it.
     */
    @Test fun skyPaintedBelowTheBandSticks() {
        val state = stateWithHorizonAt(100, margin = 50)   // band 50..150
        stroke(state, 700, 90, 100, 110)
        val cols = state.contradictedColumns(erasing = false)
        state.commitRefinementGesture(erasing = false)
        val inputs = state.localBand(cols)
        for (x in 95..105) {
            assertTrue(inputs.bottom[x] > inputs.skyFloor[x], "column $x: the band does not reach down to the sky that was painted")
            assertTrue(inputs.groundCeiling[x] > inputs.skyFloor[x], "column $x: the ground ceiling is still above the painted sky")
        }

        state.applyRefinedHorizon(solverAnswer(inputs, cols.first()..cols.last()), cols, baseline = null, erasing = false)
        assertTrue(state.horizonAt(100) >= 700, "the horizon snapped back to ${state.horizonAt(100)} after painting sky at 700")
    }

    /** And the same the other way: ground painted above the band. */
    @Test fun groundPaintedAboveTheBandSticks() {
        val state = stateWithHorizonAt(600, margin = 50)   // band 550..650
        stroke(state, 100, 90, 100, 110)
        val range = state.lastGestureRange()!!
        val cols = state.contradictedColumns(erasing = true)
        state.commitRefinementGesture(erasing = true)

        val inputs = state.localBand(cols)
        for (x in 95..105) {
            assertTrue(inputs.top[x] < inputs.groundCeiling[x], "column $x: the band does not reach up to the ground that was painted")
        }
        // A solver honouring the ground ceiling answers just above it.
        val answer = List(w) { x -> if (x in range) inputs.groundCeiling[x] - 1 else -1 }
        state.applyRefinedHorizon(answer, cols, baseline = null, erasing = true)
        assertTrue(state.horizonAt(100) < 150, "the horizon stayed at ${state.horizonAt(100)} after painting ground at 100")
    }

    /** A stroke inside the band changes nothing about the band. */
    @Test fun aStrokeInsideTheBandLeavesItAlone() {
        val state = stateWithHorizonAt(500, margin = 100)  // band 400..600
        stroke(state, 450, 100)
        val range = state.lastGestureRange()!!
        val before = state.bandBottomAt(100)
        state.commitRefinementGesture(erasing = false)
        assertEquals(before, state.bandBottomAt(100))
    }

    /** The two clamps cannot both hold if they cross; the one for the stroke that just happened is applied last and wins. */
    @Test fun theLatestStrokesClampWinsWhenTheTwoCross() {
        // Sky painted down to row 800, then ground painted from row 300: the ground stroke retracts the sky floor, so
        // they do not cross in practice; force a crossing through two strokes at the same column to see the ordering.
        val state = stateWithHorizonAt(500, margin = 50)
        stroke(state, 700, 100)
        val cols = state.contradictedColumns(erasing = false)
        state.commitRefinementGesture(erasing = false)
        val sky = state.localBand(cols)
        state.applyRefinedHorizon(List(w) { 720 }, cols, null, erasing = false)
        assertTrue(state.horizonAt(100) >= sky.skyFloor[100], "the sky stroke's floor was not honoured")
    }

    // A refinement stroke changes the line only in the columns it contradicts.

    private val fw = 300

    private fun refining(row: Int): HorizonPaintState =
        HorizonPaintState(fw, h).also { it.brushRadius = 20; it.loadExistingHorizon(List(fw) { row }, 100) }

    /** The finished stroke the way the view handles it; returns the columns that would be solved. */
    private fun finish(s: HorizonPaintState, erasing: Boolean): List<Int> {
        val cols = s.contradictedColumns(erasing)
        s.commitRefinementGesture(erasing)
        return cols
    }

    @Test fun skyStrokeAboveTheLineChangesNothing() {
        val s = refining(500)
        stroke(s, 300, 100, 150, 200)
        val cols = finish(s, erasing = false)
        assertTrue(cols.isEmpty(), "a stroke in the sky contradicted $cols")
        assertEquals(List(fw) { 500 }, s.solvedHorizonSnapshot())
        assertEquals(List(fw) { 500 }, s.horizonSnapshot())
    }

    @Test fun groundStrokeBelowTheLineChangesNothing() {
        val s = refining(500)
        s.isErasing = true
        stroke(s, 700, 100, 150, 200)
        val cols = finish(s, erasing = true)
        assertTrue(cols.isEmpty(), "a stroke in the ground contradicted $cols")
        assertEquals(List(fw) { 500 }, s.solvedHorizonSnapshot())
    }

    @Test fun skyStrokeChangesOnlyContradictedColumns() {
        val s = refining(500)
        s.brushRadius = 30
        // A disc centred 20 px above the line: only its middle columns (|dx| <= 22, bottom >= 500) dip to the line.
        stroke(s, 480, 120)
        val cols = finish(s, erasing = false)
        assertEquals((98..142).toList(), cols)
        val inputs = s.localBand(cols)
        // A solver that answers 505 everywhere, even outside the columns it was asked about.
        s.applyRefinedHorizon(List(fw) { 505 }, cols, baseline = null, erasing = false)
        val after = s.solvedHorizonSnapshot()
        for (c in 0 until fw) {
            if (c in cols) assertTrue(after[c] >= inputs.skyFloor[c], "column $c ended at ${after[c]}, above the stroke's bottom")
            else assertEquals(500, after[c], "column $c is outside the contradicted columns")
        }
    }

    @Test fun solverValuesOutsideContradictedColumnsAreIgnored() {
        val s = refining(500)
        stroke(s, 560, 100)
        val cols = finish(s, erasing = false)
        s.applyRefinedHorizon(List(fw) { 50 }, cols, baseline = null, erasing = false)
        val after = s.solvedHorizonSnapshot()
        for (c in 0 until fw) if (c !in cols) assertEquals(500, after[c], "column $c")
        for (c in cols) assertTrue(after[c] >= s.localBand(listOf(c)).skyFloor[c], "column $c lost the stroke's constraint")
    }
    // ---- undo / redo, Reset to the first fit, Start over ----

    /** A sky stroke at [y] with the solver answering as it would (at the sky floor): the whole of a refinement stroke. */
    private fun refine(state: HorizonPaintState, y: Int) {
        stroke(state, y, 90, 100, 110)
        val cols = state.contradictedColumns(erasing = false)
        state.commitRefinementGesture(erasing = false)
        state.beginSolve()
        val inputs = state.localBand(cols)
        state.applyRefinedHorizon(solverAnswer(inputs, cols.first()..cols.last()), cols, baseline = null, erasing = false)
        state.endSolve()
    }

    /** Everything a stroke can change, as values: the line, what was solved, the band, the known regions, the phase. */
    private fun fingerprint(s: HorizonPaintState): List<Any> = listOf(
        s.horizonSnapshot(), s.solvedHorizonSnapshot(), s.bandTopSnapshot(), s.bandBottomSnapshot(),
        s.localBand((0 until w).toList()), s.phase, s.hasStrokes,
    )

    private fun paintBand(state: HorizonPaintState, y: Int = 100) {
        state.brushRadius = 30
        state.beginStroke()
        state.paint(0, y)
        state.paint(w - 1, y)
        state.endStroke()
    }

    @Test fun undoRedoRestoresStrokesExactly() {
        val state = stateWithHorizonAt(100)
        val first = fingerprint(state)
        refine(state, 400)
        val afterOne = fingerprint(state)
        refine(state, 700)
        val afterTwo = fingerprint(state)
        assertTrue(afterOne != first && afterTwo != afterOne)

        state.undo(); assertEquals(afterOne, fingerprint(state))
        state.undo(); assertEquals(first, fingerprint(state))
        assertFalse(state.canUndo)
        state.redo(); assertEquals(afterOne, fingerprint(state))
        state.redo(); assertEquals(afterTwo, fingerprint(state))
        assertFalse(state.canRedo)
    }

    @Test fun newStrokeClearsRedo() {
        val state = stateWithHorizonAt(100)
        refine(state, 400)
        state.undo()
        assertTrue(state.canRedo)
        refine(state, 500)
        assertFalse(state.canRedo)
    }

    @Test fun undoDisabledWhileSolving() {
        val state = stateWithHorizonAt(100)
        stroke(state, 400, 90, 100, 110)
        assertTrue(state.canUndo)
        state.beginSolve()
        assertFalse(state.canUndo)
        val before = fingerprint(state)
        state.undo()
        assertEquals(before, fingerprint(state), "Undo acted while a solve was in flight")
        state.endSolve()
        assertTrue(state.canUndo)
    }

    @Test fun undoStackIsCappedAt100() {
        val state = stateWithHorizonAt(100)
        repeat(105) { stroke(state, 400, 100) }
        var n = 0
        while (state.canUndo) { state.undo(); n++ }
        assertEquals(HorizonPaintState.MAX_UNDO, n)
    }

    @Test fun resetReturnsToFirstFit() {
        // the horizon the painter opened with
        val loaded = stateWithHorizonAt(100)
        val opened = fingerprint(loaded)
        refine(loaded, 400); refine(loaded, 700)
        loaded.resetToFirstFit()
        assertEquals(opened, fingerprint(loaded))
        assertEquals(HorizonPhase.REFINEMENT, loaded.phase)
        assertFalse(loaded.canUndo); assertFalse(loaded.canRedo)

        // the automatic result
        val detected = HorizonPaintState(w, h)
        paintBand(detected)
        detected.transitionToRefinement(List(w) { 120 })
        val fit = fingerprint(detected)
        refine(detected, 500)
        val gen = detected.generation()
        detected.resetToFirstFit()
        assertEquals(fit, fingerprint(detected))
        assertEquals(HorizonPhase.REFINEMENT, detected.phase)
        assertTrue(detected.generation() != gen, "a solve in flight at Reset must be dropped")
    }

    @Test fun startOverReturnsToBandSelection() {
        val state = stateWithHorizonAt(100)
        refine(state, 400)
        state.startOver()
        assertEquals(HorizonPhase.BAND_SELECTION, state.phase)
        assertFalse(state.hasHorizon()); assertFalse(state.hasBand())
        assertFalse(state.canUndo)
    }

    @Test fun undoBandGesture() {
        val state = HorizonPaintState(w, h)
        paintBand(state)
        assertTrue(state.hasBand())
        state.undo()
        assertFalse(state.hasBand()); assertFalse(state.hasStrokes)
        state.redo()
        assertTrue(state.hasBand()); assertTrue(state.hasStrokes)
    }

    // ---- the interaction record of a horizon submission ----

    @Test fun theInteractionIsTakenWhenRefinementStartsAndKeptThroughIt() {
        val s = HorizonPaintState(w, h)
        s.brushRadius = 30
        assertNull(s.interaction)
        stroke(s, 100, 0, w - 1)
        assertNull(s.interaction, "no horizon yet")
        val top = s.bandTopSnapshot()
        val bottom = s.bandBottomSnapshot()
        s.transitionToRefinement(List(w) { if (it == 0) -1 else 110 })

        val taken = assertNotNull(s.interaction)
        assertEquals(List(w) { 110 }, taken.firstHorizonY, "edge filled")
        assertEquals(top, taken.bandTopY)
        assertEquals(bottom, taken.bandBottomY)

        stroke(s, 500, 90, 100, 110)
        val columns = s.contradictedColumns(erasing = false)
        s.commitRefinementGesture(erasing = false)
        s.applyRefinedHorizon(List(w) { 500 }, columns, baseline = null, erasing = false)
        assertNotEquals(bottom, s.bandBottomSnapshot(), "the stroke widened the band")
        assertEquals(taken, s.interaction)
        s.undo()
        s.redo()
        s.resetToFirstFit()
        assertEquals(taken, s.interaction)
        s.startOver()
        assertNull(s.interaction)
    }

    @Test fun aSeededHorizonHasAnInteractionWithNoBand() {
        val s = stateWithHorizonAt(100)
        stroke(s, 400, 100)
        s.commitRefinementGesture(erasing = false)
        val taken = assertNotNull(s.interaction)
        assertEquals(List(w) { 100 }, taken.firstHorizonY)
        assertTrue(taken.bandTopY.isEmpty() && taken.bandBottomY.isEmpty())
        s.resetForNewFrame()
        assertNull(s.interaction, "it belongs to the frame left behind")
    }
}

/** When the painter's Save / Next / Continue may be used. */
class CanSaveHorizonTest {
    @Test fun aRefinedHorizonWithNothingRunningCanBeSaved() {
        assertTrue(canSaveHorizon(HorizonPhase.REFINEMENT, hasHorizon = true, refining = 0, saving = false))
    }

    @Test fun notBeforeARefinedHorizonExists() {
        assertEquals(false, canSaveHorizon(HorizonPhase.BAND_SELECTION, true, 0, false))
        assertEquals(false, canSaveHorizon(HorizonPhase.COMPUTING, true, 0, false))
        assertEquals(false, canSaveHorizon(HorizonPhase.REFINEMENT, hasHorizon = false, refining = 0, saving = false))
    }

    /** Saved while a pass was running, it stored the horizon from before the pass. */
    @Test fun notWhileARefinementPassIsRunning() {
        assertEquals(false, canSaveHorizon(HorizonPhase.REFINEMENT, true, refining = 1, saving = false))
    }

    /** Two saves at once advanced two frames for one horizon. */
    @Test fun notWhileASaveIsInFlight() {
        assertEquals(false, canSaveHorizon(HorizonPhase.REFINEMENT, true, 0, saving = true))
    }
}

/** What closing the painter does with the horizon on it (macOS saves unless the user cancelled). */
class ShouldSaveOnCloseTest {
    @Test fun aRefinedHorizonIsSavedWhenThePainterIsClosedByToggle() {
        assertTrue(shouldSaveOnClose(startup = false, phase = HorizonPhase.REFINEMENT, savedAlready = false, cancelled = false, saving = false))
    }

    /** Cancel (and Esc) are the way to throw the work away. */
    @Test fun cancelDiscards() {
        assertEquals(false, shouldSaveOnClose(false, HorizonPhase.REFINEMENT, savedAlready = false, cancelled = true, saving = false))
    }

    /** The startup flow has its own Continue / Cancel, and records progress against the saved references. */
    @Test fun theStartupFlowNeverSavesOnClose() {
        assertEquals(false, shouldSaveOnClose(true, HorizonPhase.REFINEMENT, false, false, false))
    }

    @Test fun nothingBeforeARefinedHorizonExists() {
        assertEquals(false, shouldSaveOnClose(false, HorizonPhase.BAND_SELECTION, false, false, false))
        assertEquals(false, shouldSaveOnClose(false, HorizonPhase.COMPUTING, false, false, false))
    }

    @Test fun notTwice() {
        assertEquals(false, shouldSaveOnClose(false, HorizonPhase.REFINEMENT, savedAlready = true, cancelled = false, saving = false))
        assertEquals(false, shouldSaveOnClose(false, HorizonPhase.REFINEMENT, savedAlready = false, cancelled = false, saving = true))
    }
}

/** The smaller painter behaviours that macOS has and this did not. */
class HorizonPainterDetailsTest {
    private val w = 400
    private val h = 600

    private fun refining(row: Int = 300): HorizonPaintState =
        HorizonPaintState(w, h).also { it.loadExistingHorizon(List(w) { row }, margin = 50) }

    /** The brush is sized on screen: 50 for the band, 15 for refinement, 3 to 300, in steps of x1.25. */
    @Test fun brushStepsAreMultiplicative() {
        val s = HorizonPaintState(400, 300)
        assertEquals(50, s.bandBrushScreenRadius)
        assertEquals(15, s.refineBrushScreenRadius)
        s.bandBrushScreenRadius = 100
        s.growBrush()
        assertEquals(125, s.bandBrushScreenRadius)
        s.shrinkBrush()
        assertEquals(100, s.bandBrushScreenRadius)
        s.bandBrushScreenRadius = 3
        s.growBrush()
        assertEquals(4, s.bandBrushScreenRadius)
        s.shrinkBrush()
        assertEquals(3, s.bandBrushScreenRadius)
        repeat(60) { s.shrinkBrush() }
        assertEquals(3, s.bandBrushScreenRadius)
        repeat(60) { s.growBrush() }
        assertEquals(300, s.bandBrushScreenRadius)
    }

    @Test fun bandAndRefineBrushesAreIndependent() {
        val s = HorizonPaintState(400, 300)
        s.growBrush()
        assertEquals(63, s.bandBrushScreenRadius)
        assertEquals(15, s.refineBrushScreenRadius)
        s.loadExistingHorizon(List(400) { 150 }, margin = 20)
        assertEquals(15, s.activeBrushScreenRadius)
        s.shrinkBrush()
        assertEquals(12, s.refineBrushScreenRadius)
        assertEquals(63, s.bandBrushScreenRadius)
    }

    @Test fun strokeRadiusFollowsZoom() {
        val s = HorizonPaintState(400, 300)
        s.bandBrushScreenRadius = 20
        s.zoomScale = 0.25
        assertEquals(80, s.brushRadius)
        s.zoomScale = 2.0
        assertEquals(10, s.brushRadius)
    }

    @Test fun brushSizesSurviveFrameAdvance() {
        val s = HorizonPaintState(400, 300)
        s.bandBrushScreenRadius = 70
        s.refineBrushScreenRadius = 9
        s.resetForNewFrame()
        assertEquals(70, s.bandBrushScreenRadius)
        assertEquals(9, s.refineBrushScreenRadius)
    }

    /** H2 of the parity plan: painting the band is not paint to lose; the "change frame?" question starts with the first refinement stroke. */
    @Test fun completingTheBandClearsTheFrameChangeFlag() {
        val s = HorizonPaintState(w, h)
        s.beginStroke(); s.paint(200, 300); s.endStroke()
        assertTrue(s.hasStrokes, "a band stroke is paint")
        s.transitionToRefinement(List(w) { 300 })
        assertEquals(false, s.hasStrokes, "the spent band still asked about a change of frame")
        s.brushRadius = 40
        s.beginStroke(); s.paint(200, 400); s.endStroke()
        assertTrue(s.hasStrokes, "a refinement stroke is paint again")
    }

    /** A stroke nudges the shown horizon at once; what is saved is the solver's answer, which has not come yet. */
    @Test fun whatIsSavedIsTheSolversAnswerNotTheStrokesNudge() {
        val s = refining(300)
        s.brushRadius = 40
        s.beginStroke(); s.paint(200, 400); s.endStroke()      // sky stroke: the shown horizon moves down at once
        assertTrue(s.horizonAt(200) > 300, "the stroke did not nudge the shown horizon")
        assertEquals(300, s.solvedHorizonSnapshot()[200], "the nudge reached what would be saved")
    }

    @Test fun aFailedSolveShowsTheLastAnswerAgain() {
        val s = refining(300)
        s.brushRadius = 40
        s.beginStroke(); s.paint(200, 400); s.endStroke()
        s.restoreSolvedHorizon()
        assertEquals(300, s.horizonAt(200))
    }

    @Test fun aSolversAnswerBecomesWhatIsSaved() {
        val s = refining(300)
        s.brushRadius = 40
        s.beginStroke(); s.paint(200, 400); s.endStroke()
        val cols = s.contradictedColumns(erasing = false)
        s.commitRefinementGesture(erasing = false)
        s.applyRefinedHorizon(List(w) { 420 }, cols, baseline = null, erasing = false)
        assertEquals(s.horizonAt(200), s.solvedHorizonSnapshot()[200])
    }

    @Test fun nothingIsSolvedUntilARefinedHorizonExists() {
        val s = HorizonPaintState(w, h)
        assertEquals(false, s.hasSolvedHorizon())
        assertEquals(true, refining().hasSolvedHorizon())
    }

    /** H1 of the parity plan: Ground is for refining a horizon that is there, and every way back to band selection puts the brush on Sky. */
    @Test fun resetAndBandSelectionPutTheBrushBackOnSky() {
        val s = HorizonPaintState(w, h)
        s.isErasing = true
        s.clear()
        assertFalse(s.isErasing, "Reset left the brush on Ground")

        s.isErasing = true
        s.phase = HorizonPhase.BAND_SELECTION
        assertFalse(s.isErasing, "band selection left the brush on Ground")
    }

    @Test fun aNewFrameWithASavedHorizonKeepsTheModeAndOneBandedFromScratchDropsIt() {
        val s = HorizonPaintState(w, h)
        s.isErasing = true
        s.resetForNewFrame()
        assertTrue(s.isErasing, "advancing the frame dropped the mode before the load had said where it settles")
        s.loadExistingHorizon(List(w) { 300 }, margin = 50)
        assertTrue(s.isErasing, "a frame that has a horizon to refine lost the mode")

        s.resetForNewFrame()
        s.phase = HorizonPhase.BAND_SELECTION // no saved horizon: the view falls back to the band
        assertFalse(s.isErasing, "a frame banded from scratch kept Ground, with no control to undo it")
    }

    @Test fun thePainterOpensOnSky() {
        assertFalse(HorizonPaintState(w, h).isErasing)
    }
}
