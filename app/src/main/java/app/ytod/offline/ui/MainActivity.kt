package app.ytod.offline.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.ytod.offline.dl.Updater
import app.ytod.offline.data.Store
import kotlinx.coroutines.flow.MutableStateFlow

sealed interface Screen {
    data object Home : Screen
    data class Watch(val id: String, val list: String?) : Screen
}

class MainActivity : ComponentActivity() {
    private val askNotifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        handle(intent)
        Updater.checkIfDue(this)
        setContent { YtodTheme { Root() } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent?) {
        intent?.getStringExtra(EXTRA_OPEN)?.let { pendingOpen.value = it }
    }

    companion object {
        const val EXTRA_OPEN = "open_video"
        val pendingOpen = MutableStateFlow<String?>(null)
    }
}

@Composable
private fun Root() {
    var stack by remember { mutableStateOf(listOf<Screen>(Screen.Home)) }
    var settings by remember { mutableStateOf(false) }
    val open by MainActivity.pendingOpen.collectAsState()
    LaunchedEffect(open) {
        open?.let { id ->
            if (Store.has(id)) stack = listOf(Screen.Home, Screen.Watch(id, null))
            MainActivity.pendingOpen.value = null
        }
    }
    BackHandler(enabled = stack.size > 1) { stack = stack.dropLast(1) }

    when (val top = stack.last()) {
        Screen.Home -> DownloadsScreen(
            onOpen = { id, list -> stack = stack + Screen.Watch(id, list) },
            onSettings = { settings = true },
        )
        is Screen.Watch -> WatchScreen(
            id = top.id,
            listId = top.list,
            onBack = { stack = stack.dropLast(1) },
            onOpen = { id, list -> stack = stack.dropLast(1) + Screen.Watch(id, list) },
        )
    }
    if (settings) SettingsDialog { settings = false }
}

@Composable
private fun SettingsDialog(onClose: () -> Unit) {
    val c = LocalYc.current
    val ctx = LocalContext.current
    var quality by remember { mutableStateOf(Store.quality) }
    var dlSubs by remember { mutableStateOf(Store.downloadSubtitles) }
    var subsOn by remember { mutableStateOf(Store.subtitlesOn) }
    AlertDialog(
        onDismissRequest = onClose,
        containerColor = c.raised,
        title = { Text("Settings", color = c.text, fontSize = 20.sp) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("Download quality", color = c.text, fontWeight = FontWeight.Medium, fontSize = 15.sp)
                Text("Videos download at this quality or the closest lower one.", color = c.text2, fontSize = 13.sp)
                for (q in listOf(2160, 1440, 1080, 720, 480, 360)) {
                    Row(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable { quality = q; Store.quality = q },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(selected = quality == q, onClick = { quality = q; Store.quality = q },
                            colors = RadioButtonDefaults.colors(selectedColor = c.blue))
                        Text("${q}p" + if (q == 1080) " (recommended)" else "", color = c.text, fontSize = 14.sp)
                    }
                }
                Text("Subtitles", color = c.text, fontWeight = FontWeight.Medium, fontSize = 15.sp,
                    modifier = Modifier.padding(top = 16.dp))
                SettingSwitch("Download subtitles", "Saves the video's subtitles (and YouTube's auto-generated ones) with each new download.", dlSubs) {
                    dlSubs = it; Store.downloadSubtitles = it
                }
                SettingSwitch("Show subtitles", "Turn them on when a video has them. You can also use the CC button in the player.", subsOn) {
                    subsOn = it; Store.subtitlesOn = it
                }
                Text("Updates", color = c.text, fontWeight = FontWeight.Medium, fontSize = 15.sp,
                    modifier = Modifier.padding(top = 16.dp))
                val u = Updater.state
                val busy = u is Updater.State.Checking || u is Updater.State.Downloading
                TextButton(
                    onClick = {
                        if (u is Updater.State.Available || u is Updater.State.NeedsPermission) Updater.install(ctx)
                        else Updater.check(ctx)
                    },
                    enabled = !busy,
                ) {
                    Text(
                        when (u) {
                            is Updater.State.Available -> "Update to ${u.version}"
                            is Updater.State.NeedsPermission -> "Update to ${u.version} (tap after allowing installs)"
                            is Updater.State.Downloading -> "Downloading ${u.percent}%…"
                            is Updater.State.Checking -> "Checking…"
                            else -> "Check for updates"
                        },
                        color = c.blue, fontWeight = FontWeight.Medium,
                    )
                }
                Text(
                    when (u) {
                        is Updater.State.Available -> "Downloads the new version and opens Android's installer. Your downloads stay."
                        is Updater.State.NeedsPermission -> "Allow this app to install updates on the screen that opened, go back, and tap again."
                        is Updater.State.UpToDate -> "You have the newest version."
                        is Updater.State.Failed -> "Couldn't reach the update server. Check your internet and try again."
                        else -> "Looks for a newer version of this app."
                    },
                    color = c.text2, fontSize = 13.sp,
                )
                Text("Connect to RVX", color = c.text, fontWeight = FontWeight.Medium, fontSize = 15.sp,
                    modifier = Modifier.padding(top = 16.dp))
                Text(
                    "In RVX, open Settings and search for \"External downloader\". Turn it on, and set the package name to:",
                    color = c.text2, fontSize = 13.sp, modifier = Modifier.padding(top = 4.dp),
                )
                Text(
                    ctx.packageName, color = c.text, fontFamily = FontFamily.Monospace, fontSize = 14.sp,
                    modifier = Modifier.padding(vertical = 8.dp).clip(RoundedCornerShape(8.dp)).background(c.chip)
                        .clickable {
                            val cm = ctx.getSystemService(ClipboardManager::class.java)
                            cm.setPrimaryClip(ClipData.newPlainText("package", ctx.packageName))
                            Toast.makeText(ctx, "Copied", Toast.LENGTH_SHORT).show()
                        }.padding(horizontal = 10.dp, vertical = 6.dp),
                )
                Text(
                    "Tap it to copy. RVX's Download button will then send videos here. To download a whole playlist, " +
                        "open the playlist in RVX, tap Share, and choose \"Download offline\".",
                    color = c.text2, fontSize = 13.sp,
                )
            }
        },
        confirmButton = { TextButton(onClick = onClose) { Text("Done", color = c.blue) } },
    )
}

@Composable
private fun SettingSwitch(title: String, subtitle: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    val c = LocalYc.current
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable { onChange(!checked) }.padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, color = c.text, fontSize = 14.sp)
            Text(subtitle, color = c.text2, fontSize = 12.sp)
        }
        Spacer(Modifier.width(12.dp))
        Switch(
            checked = checked, onCheckedChange = onChange,
            colors = SwitchDefaults.colors(checkedTrackColor = c.blue),
        )
    }
}
