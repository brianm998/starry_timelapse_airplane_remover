package com.star.desktop.domain

import com.star.desktop.i18n.localized
import com.star.proto.DownloadVideoProgress
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * The state and rules of the "Load Video from URL…" dialog (the macOS `DownloadVideoModel`): the link, the folder, the progress and the
 * message of the last refusal. [downloader] is the daemon's `Session.DownloadVideo`; a test passes a fake flow. A finished download is
 * handed to [onDone] with its path; cancelling cancels the collecting coroutine, which cancels the call.
 */
class DownloadVideoModel(
    private val scope: CoroutineScope,
    initialFolder: String,
    private val downloader: (url: String, folder: String) -> Flow<DownloadVideoProgress>,
    private val onDone: (path: String) -> Unit,
) {
    private val _url = MutableStateFlow("")
    val url: StateFlow<String> = _url.asStateFlow()
    private val _folder = MutableStateFlow(initialFolder)
    val folder: StateFlow<String> = _folder.asStateFlow()
    private val _received = MutableStateFlow(0L)
    val received: StateFlow<Long> = _received.asStateFlow()
    /** The size the server announced, or null when it did not say. */
    private val _total = MutableStateFlow<Long?>(null)
    val total: StateFlow<Long?> = _total.asStateFlow()
    private val _downloading = MutableStateFlow(false)
    val downloading: StateFlow<Boolean> = _downloading.asStateFlow()
    /** The localized refusal or failure of the last try, shown inline; the dialog stays open so the link can be fixed. */
    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error.asStateFlow()

    var job: Job? = null
        private set

    fun setUrl(text: String) { _url.value = text }
    fun setFolder(path: String) { _folder.value = path }

    /** Download needs something that looks like a link and a folder to put it in (the daemon does the real check). */
    fun canDownload(): Boolean = !_downloading.value && _folder.value.isNotEmpty() && looksLikeUrl(_url.value.trim())

    fun start() {
        if (!canDownload()) return
        val link = _url.value.trim()
        val destination = _folder.value
        _error.value = null
        _received.value = 0
        _total.value = null
        _downloading.value = true
        job = scope.launch {
            try {
                downloader(link, destination).collect { p ->
                    when (p.kindCase) {
                        DownloadVideoProgress.KindCase.PROGRESS -> {
                            _received.value = p.progress.received
                            _total.value = if (p.progress.totalKnown) p.progress.total else null
                        }
                        DownloadVideoProgress.KindCase.DONE -> {
                            _downloading.value = false
                            onDone(p.done)
                        }
                        DownloadVideoProgress.KindCase.REFUSED -> {
                            _downloading.value = false
                            _error.value = p.refused
                        }
                        else -> {}
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _error.value = e.message ?: e.toString()
            } finally {
                _downloading.value = false
            }
        }
    }

    /** Stops the download. */
    fun cancel() {
        job?.cancel()
        _downloading.value = false
    }

    /** "Downloaded X of Y", or "Downloaded X" when the size is not known. */
    fun progressText(): String {
        val got = VideoImport.formatBytes(_received.value)
        val all = _total.value
        return if (all != null && all > 0) localized("ui.download_video_progress", got, VideoImport.formatBytes(all))
        else localized("ui.download_video_progress_unknown", got)
    }

    fun progressFraction(): Float? = _total.value?.takeIf { it > 0 }?.let { (_received.value.toFloat() / it).coerceIn(0f, 1f) }

    companion object {
        /** `~/Movies`, or the home folder where there is none (Windows, Linux). */
        fun defaultFolder(home: String): String = java.io.File(home, "Movies").takeIf { it.isDirectory }?.path ?: home

        /** The twin of StarCore's `VideoDownloadPolicy.looksLikeURL`: starts with http:// or https://, whatever the case. */
        fun looksLikeUrl(text: String): Boolean {
            val lower = text.take(8).lowercase()
            return lower.startsWith("http://") || lower == "https://"
        }
    }
}
