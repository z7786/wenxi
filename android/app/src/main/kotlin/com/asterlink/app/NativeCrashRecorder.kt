package com.asterlink.app

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import xcrash.XCrash
import xcrash.TombstoneParser

/** Local NDK capture; raw registers/memory never enter the ordinary export. */
internal class NativeCrashRecorder(private val context: Context) {
    companion object {
        private fun moduleName(path: String) = path.substringAfterLast('/').substringAfterLast('!')
            .takeIf { it.matches(Regex("[A-Za-z0-9_.+-]{1,160}\\.(?:so|apk|oat|odex)")) } ?: "[unknown]"
        /** Preserve module offsets/build IDs while removing installation paths. */
        internal fun safeBacktrace(text: String): String = text.lineSequence().take(48).mapNotNull { line ->
            val frame = Regex("^\\s*(#[0-9]+\\s+pc\\s+[a-fA-F0-9]+)\\s+(\\S+)(.*)$").matchEntire(line) ?: return@mapNotNull null
            val module = moduleName(frame.groupValues[2])
            "${frame.groupValues[1]} $module${DiagnosticRecorder.redact(frame.groupValues[3], 400)}"
        }.joinToString("\n").take(24000)
        internal fun safeBuildIds(text: String): List<Map<String, String>> = text.lineSequence().take(64).mapNotNull { line ->
            val match = Regex("^\\s*(\\S+)\\s+\\(BuildId:\\s*([a-fA-F0-9]{1,128})\\)").find(line) ?: return@mapNotNull null
            mapOf("module" to moduleName(match.groupValues[1]), "buildId" to match.groupValues[2])
        }.toList()
    }
    private val pending = File(context.noBackupFilesDir, "diagnostics_ndk_pending")
    private val archive = File(context.noBackupFilesDir, "diagnostics_ndk")
    private val lock = Any()
    @Volatile private var initialized = false
    @Volatile var available = false
        private set
    private var enabled = false

    fun setEnabled(value: Boolean) = synchronized(lock) {
        enabled = value
        runCatching {
            if (value && !initialized) {
                val code = XCrash.init(context, XCrash.InitParameters()
                    .setLogDir(pending.absolutePath)
                    .disableJavaCrashHandler().disableAnrCrashHandler()
                    .setNativeRethrow(true).setNativeLogCountMax(4)
                    .setNativeLogcatMainLines(0).setNativeLogcatEventsLines(0).setNativeLogcatSystemLines(0)
                    .setNativeDumpMap(false).setNativeDumpFds(false).setNativeDumpNetwork(false)
                    .setNativeDumpAllThreads(false))
                initialized = true
                available = code == 0
            }
            XCrash.setRecordingEnabled(value && available)
        }.onFailure {
            available = false
            // Initialization can fail after registering some native handlers.
            // Disable their writes as well as reporting the unavailable state.
            runCatching { XCrash.setRecordingEnabled(false) }
        }
        if (!value) runCatching { clearPending() }
    }

    fun recover() = synchronized(lock) {
        if (!enabled) { clearPending(); return }
        archive.mkdirs()
        for (file in pendingFiles()) {
            runCatching {
                val stamp = file.lastModified()
                if (file.length() > 2 * 1024 * 1024 || System.currentTimeMillis() - stamp > DiagnosticRecorder.RETENTION_MS) {
                    file.delete(); return@runCatching
                }
                val parsed = TombstoneParser.parse(file)
                val output = File(archive, "ndk-$stamp-${file.name.hashCode().toUInt()}.json")
                if (!output.exists()) {
                    val report = JSONObject(mapOf(
                        "time" to stamp, "event" to "android.native_crash", "level" to "fatal",
                        "version" to DiagnosticRecorder.redact(parsed["App version"].orEmpty(), 100),
                        "signal" to DiagnosticRecorder.redact(parsed["signal"].orEmpty(), 100),
                        "code" to DiagnosticRecorder.redact(parsed["code"].orEmpty(), 100),
                        "trace" to safeBacktrace(parsed["backtrace"].orEmpty()),
                        "buildIds" to safeBuildIds(parsed["build id"].orEmpty()),
                        "source" to "xcrash-3.1.0-asterlink",
                    )).toString().toByteArray()
                    val temporary = File(archive, output.name + ".pending")
                    FileOutputStream(temporary).use { it.write(report); it.fd.sync() }
                    check(temporary.renameTo(output))
                    output.setLastModified(stamp)
                }
                file.delete()
            }
        }
        prune()
    }

    fun reports(): List<Map<String, String>> = synchronized(lock) {
        prune()
        files().takeLast(8).mapNotNull { file ->
            runCatching { mapOf("name" to file.name, "content" to file.readText()) }.getOrNull()
        }
    }

    fun clear() = synchronized(lock) { clearPending(); files().forEach { check(it.delete() || !it.exists()) } }
    private fun pendingFiles() = pending.listFiles()?.filter {
        it.isFile && it.name.startsWith("tombstone_") && it.name.endsWith(".native.xcrash") &&
            it.canonicalFile.parentFile == pending.canonicalFile
    }.orEmpty()
    private fun clearPending() { pendingFiles().forEach { it.delete() } }
    private fun files() = archive.listFiles()?.filter {
        it.isFile && it.name.matches(Regex("ndk-[0-9]+-[0-9]+\\.json")) && it.length() <= 128 * 1024 &&
            it.canonicalFile.parentFile == archive.canonicalFile
    }?.sortedBy { it.lastModified() }.orEmpty()
    private fun prune() {
        val files = files()
        files.forEachIndexed { index, file ->
            if (index < files.size - 8 || System.currentTimeMillis() - file.lastModified() > DiagnosticRecorder.RETENTION_MS) file.delete()
        }
    }
}
