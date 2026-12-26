package com.star.desktop.ui.initial

import com.star.desktop.i18n.localized
import java.awt.FileDialog
import java.awt.Frame
import java.awt.datatransfer.DataFlavor
import java.awt.datatransfer.Transferable
import java.io.File
import java.io.IOException
import java.net.URI
import javax.swing.JFileChooser

/** How a chosen path should be opened. */
enum class OpenKind { SEQUENCE, VIDEO, CONFIG }

/** What a drop resolves to: an [OpenAction], or a [MissingFile] to report. */
sealed interface DropOutcome

/** A resolved drop/open: which action to take and the path it applies to. */
data class OpenAction(val kind: OpenKind, val path: String) : DropOutcome

/** A single dropped path that does not exist (the gui's `ui.file_does_not_exist`). */
data class MissingFile(val path: String) : DropOutcome

/** What some Linux file managers (and XWayland bridges) offer instead of Java's file list: CRLF-separated URIs. */
private val URI_LIST_FLAVOR = DataFlavor("text/uri-list;class=java.lang.String")

/** Whether [t] carries files: a Java file list or a `text/uri-list`. Anything else (selected text, a link) is not a file drag. */
fun isFileDrag(t: Transferable): Boolean =
    t.isDataFlavorSupported(DataFlavor.javaFileListFlavor) || t.isDataFlavorSupported(URI_LIST_FLAVOR)

/**
 * The files a drop carries: the Java file list when there is one, else the `file:` URIs of a `text/uri-list`
 * (blank lines, `#` comments, other schemes and malformed URIs are skipped). Empty when it carries none.
 */
fun droppedFiles(t: Transferable): List<File> = try {
    if (t.isDataFlavorSupported(DataFlavor.javaFileListFlavor)) {
        (t.getTransferData(DataFlavor.javaFileListFlavor) as? List<*>).orEmpty().filterIsInstance<File>()
    } else if (t.isDataFlavorSupported(URI_LIST_FLAVOR)) {
        (t.getTransferData(URI_LIST_FLAVOR) as? String).orEmpty().lineSequence()
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.startsWith("#") }
            .mapNotNull { line -> runCatching { URI(line).takeIf { it.scheme.equals("file", ignoreCase = true) }?.let { File(it) } }.getOrNull() }
            .toList()
    } else {
        emptyList()
    }
} catch (_: Exception) {
    emptyList()
}

private val VIDEO_EXTS = setOf("mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg")
private val IMAGE_EXTS = setOf("jpg", "jpeg", "tif", "tiff", "png")

/**
 * Infer how to open [path]: a `.json` is a session's config and resumes it; a video extension imports;
 * else a sequence dir. (Older recent entries are the folder or video itself, not its config.)
 */
fun inferOpenKind(path: String): OpenKind = when {
    path.endsWith(".json", ignoreCase = true) -> OpenKind.CONFIG
    path.substringAfterLast('.', "").lowercase() in VIDEO_EXTS -> OpenKind.VIDEO
    else -> OpenKind.SEQUENCE
}

/**
 * Decide how to open files dropped onto the start screen, mirroring macOS `InitialView.handleDrop`:
 * the first path decides. It does not exist → [MissingFile]; a folder → open it as a sequence; a `.json` → resume;
 * an existing image → open its containing folder as a sequence; anything else → import as a video.
 * With several files, an existing first image opens its folder; otherwise the first file is resolved alone,
 * so several videos or folders are not taken as an image sequence.
 * Returns null when there is nothing actionable (empty drop, or a loose file with no parent folder).
 */
fun resolveDrop(files: List<File>): DropOutcome? {
    val first = files.firstOrNull() ?: return null
    return when {
        !first.exists() -> MissingFile(first.absolutePath)
        first.isDirectory -> OpenAction(OpenKind.SEQUENCE, first.absolutePath)
        first.name.endsWith(".json", ignoreCase = true) -> OpenAction(OpenKind.CONFIG, first.absolutePath)
        // A single loose image is neither a video nor a sequence by itself: open its folder.
        first.extension.lowercase() in IMAGE_EXTS ->
            first.parentFile?.let { OpenAction(OpenKind.SEQUENCE, it.absolutePath) }
        else -> OpenAction(OpenKind.VIDEO, first.absolutePath)
    }
}

private const val DIRECTORIES_PROPERTY = "apple.awt.fileDialogForDirectories"

/**
 * Test seam: when this system property is set, [chooseDirectory] and [chooseFile] answer with its value instead of showing a dialog, which a UI
 * test cannot drive (the gui's `-StarUITestChoosePath`). Set only by the gherkin runner.
 */
const val CHOOSE_PATH_PROPERTY = "star.ui.choosePath"

/**
 * Folder chooser (image sequence by default, or a folder for [title]). Opens at [startAt] when that is a folder. Returns when the dialog closes;
 * called on the EDT, star's windows keep painting meanwhile and take no input. It is the platform's own: the Finder panel on a Mac, Explorer's folder picker on Windows, the desktop's chooser (zenity or kdialog) on
 * Linux, as the gui's `NSOpenPanel` is on a Mac. Swing's `JFileChooser` is the fallback where no native one is available.
 */
fun chooseDirectory(title: String = localized("ui.open_image_sequence").trimEnd('…', '.'), startAt: String? = null): String? {
    System.getProperty(CHOOSE_PATH_PROPERTY)?.takeIf { it.isNotEmpty() }?.let { return it }
    val os = System.getProperty("os.name").orEmpty()
    return chooseDirectory(
        os, title, startAt,
        FolderDialogs(
            mac = ::nativeFolderDialog,
            windows = { t, start -> windowsFolderDialog(t, start, starWindowHandle(os)) },
            linux = { t, start -> linuxFolderDialog(t, start, starWindowHandle(os)) },
            swing = ::swingFolderDialog,
        ),
    )
}

/** The platform choice behind [chooseDirectory], with the dialogs passed in so it can be tested without showing one. */
internal fun chooseDirectory(osName: String, title: String, startAt: String?, dialogs: FolderDialogs): String? {
    val start = startAt?.let { File(it) }?.takeIf { it.isDirectory }
    val chosen = when (folderPickerFor(osName)) {
        FolderPicker.MAC_PANEL -> withFolderDialogProperty { dialogs.mac(title, start) }
        FolderPicker.WINDOWS_EXPLORER -> orSwing(dialogs.windows, dialogs.swing, title, start)
        FolderPicker.LINUX_NATIVE -> orSwing(dialogs.linux, dialogs.swing, title, start)
        FolderPicker.SWING -> dialogs.swing(title, start)
    }
    return chosen?.absolutePath
}

/** Shows [native]; Swing's chooser takes over only when the native one is unavailable (not when the user cancelled it). */
private fun orSwing(native: (String, File?) -> FolderResult, swing: (String, File?) -> File?, title: String, start: File?): File? {
    val result = try { native(title, start) } catch (_: IOException) { FolderResult.Unavailable }
    return when (result) {
        is FolderResult.Chosen -> result.folder
        FolderResult.Cancelled -> null
        FolderResult.Unavailable -> swing(title, start)
    }
}

/**
 * Runs [block] with `apple.awt.fileDialogForDirectories` set, which is what makes a macOS `FileDialog` pick folders. The property is read
 * when the dialog is shown, so it is set around that call only and put back afterwards, whether the dialog is cancelled or throws.
 */
internal fun <T> withFolderDialogProperty(block: () -> T): T {
    val previous = System.getProperty(DIRECTORIES_PROPERTY)
    System.setProperty(DIRECTORIES_PROPERTY, "true")
    try {
        return block()
    } finally {
        if (previous == null) System.clearProperty(DIRECTORIES_PROPERTY) else System.setProperty(DIRECTORIES_PROPERTY, previous)
    }
}

/** The macOS `FileDialog`; only meaningful inside [withFolderDialogProperty]. */
private fun nativeFolderDialog(title: String, start: File?): File? {
    val dialog = FileDialog(null as Frame?, title, FileDialog.LOAD)
    start?.let { dialog.directory = it.absolutePath }
    dialog.isVisible = true
    val dir = dialog.directory ?: return null
    val file = dialog.file ?: return null
    return File(dir, file)
}

private fun swingFolderDialog(title: String, start: File?): File? {
    val chooser = JFileChooser().apply {
        fileSelectionMode = JFileChooser.DIRECTORIES_ONLY
        dialogTitle = title
        start?.let { currentDirectory = it }
    }
    return if (chooser.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) chooser.selectedFile else null
}

/** Whether [name] ends in one of [extensions] (given without the dot), whatever its case. */
internal fun hasExtension(name: String, extensions: Set<String>): Boolean =
    extensions.any { name.endsWith(".$it", ignoreCase = true) }

/**
 * Native file chooser. Blocks on the EDT. With [extensions] only files of those kinds are offered (macOS limits Resume from config.json to
 * `.json`); on Windows the box is also pre-filled with the pattern, which is how a native dialog there narrows what it lists.
 */
fun chooseFile(title: String, extensions: Set<String>? = null): String? {
    System.getProperty(CHOOSE_PATH_PROPERTY)?.takeIf { it.isNotEmpty() }?.let { return it }
    val dialog = FileDialog(null as Frame?, title, FileDialog.LOAD)
    if (extensions != null) {
        dialog.setFilenameFilter { dir, name -> File(dir, name).isDirectory || hasExtension(name, extensions) }
        if (System.getProperty("os.name").orEmpty().lowercase().contains("win")) dialog.file = extensions.joinToString(";") { "*.$it" }
    }
    dialog.isVisible = true
    val dir = dialog.directory ?: return null
    val file = dialog.file ?: return null
    return dir + file
}
