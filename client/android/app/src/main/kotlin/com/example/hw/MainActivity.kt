package com.example.hw

import android.Manifest
import android.app.PictureInPictureParams
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.util.Log

class MainActivity : FlutterActivity() {
    private var callChannel: MethodChannel? = null
    private var pushChannel: MethodChannel? = null
    private var isVideoCallActive = false
    private var pendingCallAction: Map<String, String>? = null
    private var pendingChatNotification: Map<String, String>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingChatNotification = chatNotificationFromIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        callChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "groupim/call_background"
        )
        callChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "startCallService" -> {
                    try {
                        val video = call.argument<Boolean>("video") ?: false
                        isVideoCallActive = video
                        val intent = Intent(this, CallForegroundService::class.java)
                            .putExtra(CallForegroundService.EXTRA_VIDEO, video)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(null)
                    } catch (error: Exception) {
                        result.error(
                            "CALL_SERVICE_START_FAILED",
                            error.message ?: "Unable to start call foreground service",
                            null
                        )
                    }
                }
                "stopCallService" -> {
                    isVideoCallActive = false
                    stopService(Intent(this, CallForegroundService::class.java))
                    result.success(null)
                }
                "enterPictureInPicture" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try {
                            val params = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(9, 16))
                                .build()
                            result.success(enterPictureInPictureMode(params))
                        } catch (error: Exception) {
                            result.error(
                                "PIP_ENTER_FAILED",
                                error.message ?: "Unable to enter picture-in-picture",
                                null
                            )
                        }
                    } else {
                        result.error("PIP_UNSUPPORTED", "Android 8.0 or later is required", null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        pushChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "groupim/push_connection"
        )
        pushChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    try {
                        val token = call.argument<String>("token").orEmpty()
                        val deviceId = call.argument<String>("deviceId").orEmpty()
                        val userId = call.argument<String>("userId").orEmpty()
                        val nickname = call.argument<String>("nickname").orEmpty()
                        val pushUrl = call.argument<String>("pushUrl").orEmpty()
                        if (token.isBlank() || deviceId.length !in 8..128 ||
                            !(pushUrl.startsWith("ws://") || pushUrl.startsWith("wss://"))) {
                            result.error("PUSH_ARGUMENT_INVALID", "推送连接参数无效", null)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED) {
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                REQUEST_POST_NOTIFICATIONS
                            )
                        }
                        val serviceIntent = Intent(this, PushConnectionService::class.java).apply {
                            action = PushConnectionService.ACTION_START
                            putExtra(PushConnectionService.EXTRA_TOKEN, token)
                            putExtra(PushConnectionService.EXTRA_DEVICE_ID, deviceId)
                            putExtra(PushConnectionService.EXTRA_USER_ID, userId)
                            putExtra(PushConnectionService.EXTRA_NICKNAME, nickname)
                            putExtra(PushConnectionService.EXTRA_PUSH_URL, pushUrl)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(serviceIntent)
                        } else {
                            startService(serviceIntent)
                        }
                        result.success(null)
                    } catch (error: Exception) {
                        result.error(
                            "PUSH_SERVICE_START_FAILED",
                            error.message ?: "无法启动后台来电服务",
                            null
                        )
                    }
                }
                "stop" -> {
                    PushCredentialStore.clear(this)
                    stopService(Intent(this, PushConnectionService::class.java))
                    result.success(null)
                }
                "getStoredSession" -> {
                    result.success(PushCredentialStore.read(this))
                }
                "consumePendingCallAction" -> {
                    val action = pendingCallAction ?: callActionFromIntent(intent)
                    clearPendingCallAction()
                    result.success(action)
                }
                "ackPendingCallAction" -> {
                    val callId = call.argument<String>("callId")
                    if (pendingCallAction?.get("call_id") == callId) {
                        clearPendingCallAction()
                    }
                    result.success(null)
                }
                "consumePendingChatNotification" -> {
                    val action = pendingChatNotification ?: chatNotificationFromIntent(intent)
                    pendingChatNotification = null
                    clearChatNotificationIntent()
                    result.success(action)
                }
                "ackPendingChatNotification" -> {
                    pendingChatNotification = null
                    clearChatNotificationIntent()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val action = callActionFromIntent(intent)
        if (action != null) {
            pendingCallAction = action
            pushChannel?.invokeMethod("onIncomingCallAction", action)
        }
        val chatAction = chatNotificationFromIntent(intent)
        if (chatAction != null) {
            pendingChatNotification = chatAction
            pushChannel?.invokeMethod("onOpenChatNotification", chatAction)
        }
    }

    private fun chatNotificationFromIntent(source: Intent?): Map<String, String>? {
        val peerId = source?.getStringExtra(PushConnectionService.EXTRA_CHAT_PEER_ID)
            ?.takeIf { it.isNotBlank() } ?: return null
        return mapOf(
            "peer_id" to peerId,
            "room" to source.getStringExtra(PushConnectionService.EXTRA_CHAT_ROOM).orEmpty(),
            "group_id" to source.getStringExtra(PushConnectionService.EXTRA_CHAT_GROUP_ID).orEmpty()
        )
    }

    private fun clearChatNotificationIntent() {
        intent?.removeExtra(PushConnectionService.EXTRA_CHAT_PEER_ID)
        intent?.removeExtra(PushConnectionService.EXTRA_CHAT_ROOM)
        intent?.removeExtra(PushConnectionService.EXTRA_CHAT_GROUP_ID)
    }

    private fun clearPendingCallAction() {
        pendingCallAction = null
        intent?.removeExtra(PushConnectionService.EXTRA_CALL_ACTION)
        intent?.removeExtra(PushConnectionService.EXTRA_CALL_ID)
        intent?.removeExtra(PushConnectionService.EXTRA_CALLER_ID)
        intent?.removeExtra(PushConnectionService.EXTRA_CALL_MEDIA)
    }

    private fun callActionFromIntent(source: Intent?): Map<String, String>? {
        val action = source?.getStringExtra(PushConnectionService.EXTRA_CALL_ACTION)
            ?: return null
        val callId = source.getStringExtra(PushConnectionService.EXTRA_CALL_ID).orEmpty()
        val callerId = source.getStringExtra(PushConnectionService.EXTRA_CALLER_ID).orEmpty()
        val media = source.getStringExtra(PushConnectionService.EXTRA_CALL_MEDIA).orEmpty()
        if (callId.isBlank() || callerId.isBlank()) return null
        return mapOf(
            "action" to action,
            "call_id" to callId,
            "from_user_id" to callerId,
            "media" to media
        )
    }

    override fun onStart() {
        super.onStart()
        PushConnectionService.appForeground = true
        Log.i("GroupIM-Lifecycle", "MainActivity onStart: appForeground=true")
    }

    override fun onStop() {
        Log.i(
            "GroupIM-Lifecycle",
            "MainActivity onStop: isChangingConfigurations=$isChangingConfigurations, isFinishing=$isFinishing"
        )
        PushConnectionService.appForeground = false
        super.onStop()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isVideoCallActive) {
            try {
                val params = PictureInPictureParams.Builder()
                    .setAspectRatio(Rational(9, 16))
                    .build()
                enterPictureInPictureMode(params)
            } catch (error: Exception) {
                android.util.Log.w("GroupIM", "Unable to enter call PiP automatically", error)
            }
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        callChannel?.invokeMethod(
            "onPictureInPictureModeChanged",
            mapOf("isInPictureInPicture" to isInPictureInPictureMode)
        )
    }

    companion object {
        private const val REQUEST_POST_NOTIFICATIONS = 7403
    }
}
