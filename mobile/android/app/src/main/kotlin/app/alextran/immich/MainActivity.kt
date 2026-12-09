package app.alextran.immich

import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.os.ext.SdkExtensions
import app.alextran.immich.background.BackgroundEngineLock
import app.alextran.immich.background.BackgroundWorkerApiImpl
import app.alextran.immich.background.BackgroundWorkerFgHostApi
import app.alextran.immich.background.BackgroundWorkerLockApi
import app.alextran.immich.background.SyncProgressNotification
import app.alextran.immich.connectivity.ConnectivityApi
import app.alextran.immich.connectivity.ConnectivityApiImpl
import app.alextran.immich.core.HttpClientManager
import app.alextran.immich.core.ImmichPlugin
import app.alextran.immich.core.NetworkApiPlugin
import me.albemala.native_video_player.NativeVideoPlayerPlugin
import app.alextran.immich.images.LocalImageApi
import app.alextran.immich.images.LocalImagesImpl
import app.alextran.immich.images.RemoteImageApi
import app.alextran.immich.images.RemoteImagesImpl
import app.alextran.immich.passkey.PasskeyPlugin
import app.alextran.immich.permission.PermissionApi
import app.alextran.immich.permission.PermissionApiImpl
import app.alextran.immich.sync.NativeSyncApi
import app.alextran.immich.sync.NativeSyncApiImpl26
import app.alextran.immich.sync.NativeSyncApiImpl30
import app.alextran.immich.viewintent.ViewIntentPlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
  private var albumFolder: AlbumFolderChannel? = null
  private val launchAppearance by lazy { getSharedPreferences("immich-launch-appearance", MODE_PRIVATE) }
  private val usingNightResources: Boolean
    get() = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    val surfaceKey = if (usingNightResources) "nightSurface" else "daySurface"
    if (launchAppearance.contains(surfaceKey)) {
      window.setBackgroundDrawable(ColorDrawable(launchAppearance.getInt(surfaceKey, 0)))
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      // Flutter's embedding delays the Activity draw until Flutter has a frame.
      // Remove the Android splash directly to avoid a second system fade.
      splashScreen.setOnExitAnimationListener { it.remove() }
    }
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    registerPlugins(this, flutterEngine)
    flutterEngine.plugins.add(PasskeyPlugin())
    albumFolder = AlbumFolderChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger, this)
    LanDiscoveryChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.immich/window_appearance")
      .setMethodCallHandler { call, result ->
        if (call.method != "setAppearance") {
          result.notImplemented()
          return@setMethodCallHandler
        }
        val light = call.argument<Number>("light")?.toInt()
        val dark = call.argument<Number>("dark")?.toInt()
        val mode = call.argument<String>("mode")
        if (light == null || dark == null || mode !in setOf("light", "dark", "system")) {
          result.error("appearance", "Invalid launch appearance", null)
          return@setMethodCallHandler
        }
        val nightMode = when (mode) {
          "light" -> UiModeManager.MODE_NIGHT_NO
          "dark" -> UiModeManager.MODE_NIGHT_YES
          else -> UiModeManager.MODE_NIGHT_AUTO
        }
        val previousMode = launchAppearance.getInt("themeMode", UiModeManager.MODE_NIGHT_AUTO)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && previousMode != nightMode) {
          getSystemService(UiModeManager::class.java).setApplicationNightMode(nightMode)
        }
        if (previousMode != nightMode || launchAppearance.getInt("daySurface", 0) != light ||
          launchAppearance.getInt("nightSurface", 0) != dark) {
          launchAppearance.edit()
            .putInt("themeMode", nightMode)
            .putInt("daySurface", light)
            .putInt("nightSurface", dark)
            .apply()
        }
        window.setBackgroundDrawable(ColorDrawable(if (mode == "dark" || mode == "system" && usingNightResources) dark else light))
        result.success(null)
      }
  }

  @Deprecated("Used by the Android document tree picker")
  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    if (albumFolder?.onActivityResult(requestCode, resultCode, data) == true) return
    super.onActivityResult(requestCode, resultCode, data)
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
  }

  companion object {
    fun registerPlugins(ctx: Context, flutterEngine: FlutterEngine) {
      HttpClientManager.initialize(ctx)
      NativeVideoPlayerPlugin.dataSourceFactory = HttpClientManager::createDataSourceFactory
      flutterEngine.plugins.add(NetworkApiPlugin())

      val messenger = flutterEngine.dartExecutor.binaryMessenger
      SyncProgressNotification.register(ctx, messenger)
      if (ctx !is MainActivity) AlbumFolderChannel(ctx.applicationContext, messenger)
      val backgroundEngineLockImpl = BackgroundEngineLock(ctx)
      BackgroundWorkerLockApi.setUp(messenger, backgroundEngineLockImpl)
      val nativeSyncApiImpl =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) < 1) {
          NativeSyncApiImpl26(ctx)
        } else {
          NativeSyncApiImpl30(ctx)
        }
      val permissionApiImpl = PermissionApiImpl(ctx)
      NativeSyncApi.setUp(messenger, nativeSyncApiImpl)
      PermissionApi.setUp(messenger, permissionApiImpl)
      LocalImageApi.setUp(messenger, LocalImagesImpl(ctx))
      RemoteImageApi.setUp(messenger, RemoteImagesImpl(ctx))

      BackgroundWorkerFgHostApi.setUp(messenger, BackgroundWorkerApiImpl(ctx))
      ConnectivityApi.setUp(messenger, ConnectivityApiImpl(ctx))

      flutterEngine.plugins.add(ViewIntentPlugin())
      flutterEngine.plugins.add(backgroundEngineLockImpl)
      flutterEngine.plugins.add(nativeSyncApiImpl)
      flutterEngine.plugins.add(permissionApiImpl)
    }

    fun cancelPlugins(flutterEngine: FlutterEngine) {
      val nativeApi =
        flutterEngine.plugins.get(NativeSyncApiImpl26::class.java) as ImmichPlugin?
          ?: flutterEngine.plugins.get(NativeSyncApiImpl30::class.java) as ImmichPlugin?
      nativeApi?.detachFromEngine()
      val permissionApi = flutterEngine.plugins.get(PermissionApiImpl::class.java) as ImmichPlugin?
      permissionApi?.detachFromEngine()
    }
  }
}
