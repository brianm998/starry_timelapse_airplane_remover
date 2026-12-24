package com.star.desktop.ui.app

import com.star.proto.Config
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ConfigEditsTest {
    /** A session config whose update throws while [failing], as a daemon that refuses it or is gone does. */
    private class FakeRepository {
        var config: Config = Config.getDefaultInstance()
        var failing = false

        suspend fun update(next: Config) {
            delay(1)
            check(!failing) { "nope" }
            config = next
        }
    }

    @Test
    fun aFailedUpdateShowsAnErrorAndStartsNothing() = runBlocking {
        val repository = FakeRepository().apply { failing = true }
        val errors = mutableListOf<String>()
        var processed = 0
        val edits = ConfigEdits(this, { repository.config }, repository::update) { errors += it }

        val answer = edits.edit { it.toBuilder().setTripodHeadWasMoving(true).build() }
        assertFalse(edits.startIfStored(answer) { processed++ })

        assertEquals(0, processed)
        assertEquals("nope", errors.last())
    }

    @Test
    fun aFailedReadIsReportedToo() = runBlocking {
        val errors = mutableListOf<String>()
        var processed = 0
        val edits = ConfigEdits(this, { error("gone") }, {}) { errors += it }

        assertFalse(edits.startIfStored(edits.edit { it }) { processed++ })
        assertEquals(0, processed)
        assertEquals("gone", errors.last())
    }

    @Test
    fun aStoredUpdateStartsProcessing() = runBlocking {
        val repository = FakeRepository()
        val errors = mutableListOf<String>()
        var processed = 0
        val edits = ConfigEdits(this, { repository.config }, repository::update) { errors += it }

        val answer = edits.edit { it.toBuilder().setTripodHeadWasMoving(true).build() }
        assertNull(answer.await())
        assertTrue(edits.startIfStored(answer, null) { processed++ })
        assertEquals(1, processed)
        assertTrue(errors.isEmpty())
    }

    @Test
    fun quickEditsDoNotOverwriteEachOther() = runBlocking {
        val repository = FakeRepository()
        val edits = ConfigEdits(this, { repository.config }, repository::update) {}

        edits.edit { it.toBuilder().setTripodHeadWasMoving(true).build() }
        edits.edit { it.toBuilder().setHorizonDetectionEnabled(true).build() }.await()

        assertTrue(repository.config.tripodHeadWasMoving)
        assertTrue(repository.config.horizonDetectionEnabled)
    }
}
