package app.ytod.offline.dl

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import java.io.File
import java.util.concurrent.TimeUnit

/**
 * Looks for a newer build on the project's GitHub releases (tags look like build-12),
 * downloads it, and opens Android's installer. It's signed with the same key, so it
 * installs over this app and keeps your downloads.
 */
object Updater {
    sealed interface State {
        data object Idle : State
        data object Checking : State
        data object UpToDate : State
        data object Failed : State
        data class Available(val version: String, val url: String) : State
        data class Downloading(val version: String, val percent: Int) : State
        data class NeedsPermission(val version: String) : State
    }

    var state: State by mutableStateOf(State.Idle)
        private set

    private var lastCheck = 0L
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val http by lazy {
        OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build()
    }
    private const val API = "https://api.github.com/repos/Reccers-usesGit-hub/yt-offline-android./releases?per_page=30"

    val hasUpdate get() = state is State.Available || state is State.Downloading || state is State.NeedsPermission

    private fun installed(ctx: Context): Long =
        ctx.packageManager.getPackageInfo(ctx.packageName, 0).longVersionCode

    /** Quiet check when the app opens: at most once an hour. */
    fun checkIfDue(ctx: Context) {
        if (System.currentTimeMillis() - lastCheck < 3_600_000) return
        check(ctx)
    }

    fun check(ctx: Context) {
        if (state is State.Checking || state is State.Downloading) return
        state = State.Checking
        lastCheck = System.currentTimeMillis()
        val app = ctx.applicationContext
        scope.launch {
            state = try {
                val body = http.newCall(
                    Request.Builder().url(API).header("Accept", "application/vnd.github+json").build()
                ).execute().use { r ->
                    if (!r.isSuccessful) error("http ${r.code}")
                    r.body!!.string()
                }
                val list = JSONArray(body)
                var bestN = 0L
                var bestUrl: String? = null
                for (i in 0 until list.length()) {
                    val r = list.getJSONObject(i)
                    val tag = r.optString("tag_name")
                    if (!tag.startsWith("build-") || r.optBoolean("draft")) continue
                    val n = tag.removePrefix("build-").toLongOrNull() ?: continue
                    val assets = r.optJSONArray("assets") ?: continue
                    for (j in 0 until assets.length()) {
                        val a = assets.getJSONObject(j)
                        if (a.optString("name").endsWith(".apk") && n > bestN) {
                            bestN = n
                            bestUrl = a.optString("browser_download_url")
                        }
                    }
                }
                if (bestUrl != null && bestN > installed(app)) State.Available("1.0.$bestN", bestUrl)
                else State.UpToDate
            } catch (e: Exception) {
                State.Failed
            }
        }
    }

    /** Downloads the new version, then hands it to Android's installer. */
    fun install(ctx: Context) {
        val app = ctx.applicationContext
        val s = state
        val (version, url) = when (s) {
            is State.Available -> s.version to s.url
            is State.NeedsPermission -> s.version to (pendingUrl ?: return)
            else -> return
        }
        pendingUrl = url
        scope.launch {
            try {
                state = State.Downloading(version, 0)
                val dir = File(app.cacheDir, "update").apply { deleteRecursively(); mkdirs() }
                val out = File(dir, "OfflineDownloads.apk")
                http.newCall(Request.Builder().url(url).build()).execute().use { r ->
                    if (!r.isSuccessful) error("http ${r.code}")
                    val total = r.body!!.contentLength()
                    var done = 0L
                    r.body!!.byteStream().use { input ->
                        out.outputStream().use { o ->
                            val buf = ByteArray(64 * 1024)
                            while (true) {
                                val n = input.read(buf)
                                if (n < 0) break
                                o.write(buf, 0, n)
                                done += n
                                if (total > 0) state = State.Downloading(version, (done * 100 / total).toInt())
                            }
                        }
                    }
                }
                if (!app.packageManager.canRequestPackageInstalls()) {
                    state = State.NeedsPermission(version)
                    app.startActivity(
                        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${app.packageName}"))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                    return@launch
                }
                val uri = FileProvider.getUriForFile(app, "${app.packageName}.files", out)
                app.startActivity(
                    Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, "application/vnd.android.package-archive")
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                )
                state = State.Available(version, url)
            } catch (e: Exception) {
                state = State.Failed
            }
        }
    }

    private var pendingUrl: String? = null
}
