package com.star.desktop.data

import com.star.desktop.domain.HorizonSubmissionEstimate
import com.star.desktop.engine.StarClient
import com.star.desktop.engine.StarRpcException
import com.star.desktop.i18n.localized
import com.star.proto.HorizonSubmissionOptions
import com.star.proto.HorizonSubmissionProgressEvent
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emitAll
import kotlinx.coroutines.flow.flow

/** The automatic horizon as the engine kept it (null when it kept none), and whether it has anywhere to send a submission. */
data class AutomaticHorizon(val columns: List<Int>?, val canSubmit: Boolean)

/** The engine's packager and uploader, as the horizon submission prompt uses them; tests stand in for it. */
interface HorizonSubmissionRepository {
    suspend fun automatic(sessionId: String, frameIndex: Int, width: Int, height: Int): AutomaticHorizon

    suspend fun estimate(sessionId: String, options: HorizonSubmissionOptions): HorizonSubmissionEstimate

    /** Package the session's submission and queue its upload; answers with the upload's id. */
    suspend fun start(sessionId: String, options: HorizonSubmissionOptions): String

    /** One upload's progress, or every upload's for an empty id; asking also resumes unfinished uploads. */
    fun progress(uploadId: String = ""): Flow<HorizonSubmissionProgressEvent>
}

class EngineHorizonSubmissionRepository(private val clientProvider: () -> StarClient?) : HorizonSubmissionRepository {

    private fun c(): StarClient = clientProvider() ?: throw StarRpcException(-1, localized("ui.engine_not_connected"))

    override suspend fun automatic(sessionId: String, frameIndex: Int, width: Int, height: Int): AutomaticHorizon {
        val answer = c().getAutomaticHorizon(sessionId, frameIndex, width, height)
        return AutomaticHorizon(if (answer.exists) answer.columns.horizonYList else null, answer.canSubmit)
    }

    override suspend fun estimate(sessionId: String, options: HorizonSubmissionOptions): HorizonSubmissionEstimate {
        val answer = c().estimateHorizonSubmission(sessionId, options)
        return HorizonSubmissionEstimate(
            answer.estimatedBytes, answer.maskedFramesCount + answer.extraFramesCount, answer.maskedFramesList.toList(),
        )
    }

    override suspend fun start(sessionId: String, options: HorizonSubmissionOptions): String =
        c().startHorizonSubmission(sessionId, options).uploadId

    override fun progress(uploadId: String): Flow<HorizonSubmissionProgressEvent> = flow { emitAll(c().horizonSubmissionProgress(uploadId)) }
}
