package com.example.hw

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import android.content.pm.ServiceInfo
import org.json.JSONObject
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.concurrent.TimeUnit

class PushConnectionService : Service() {
    companion object {
        const val ACTION_START = "com.example.hw.push.START"
        const val ACTION_STOP = "com.example.hw.push.STOP"
        const val EXTRA_TOKEN = "token"
        const val EXTRA_DEVICE_ID = "device_id"
        const val EXTRA_USER_ID = "user_id"
        const val EXTRA_NICKNAME = "nickname"
        const val EXTRA_PUSH_URL = "push_url"

        const val EXTRA_CALL_ACTION = "groupim.call.action"
        const val EXTRA_CALL_ID = "groupim.call.id"
        const val EXTRA_CALLER_ID = "groupim.call.caller"
        const val EXTRA_CALL_MEDIA = "groupim.call.media"
        const val EXTRA_CHAT_PEER_ID = "groupim.chat.peer"
        const val EXTRA_CHAT_ROOM = "groupim.chat.room"
        const val EXTRA_CHAT_GROUP_ID = "groupim.chat.group"

        private const val SERVICE_CHANNEL = "groupim_push_service"
        private const val CALL_CHANNEL = "groupim_incoming_calls"
        private const val MESSAGE_CHANNEL = "groupim_messages"
        private const val SERVICE_NOTIFICATION_ID = 7402
        private const val TAG = "GroupIM-Push"

        @Volatile
        var appForeground: Boolean = false
    }

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var httpClient: OkHttpClient
    private var socket: WebSocket? = null
    private var authenticated = false
    private var userStopped = false
    private var reconnectDelay = 1_000L
    private var reconnectTask: Runnable? = null
    private var heartbeatTask: Runnable? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannels()
        httpClient = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .retryOnConnectionFailure(true)
            .build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            Log.i(TAG, "收到停止后台推送服务指令")
            userStopped = true
            stopConnection()
            PushCredentialStore.clear(this)
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }

        if (intent?.action == ACTION_START) {
            Log.i(TAG, "收到启动后台推送服务指令")
            val token = intent.getStringExtra(EXTRA_TOKEN).orEmpty()
            val deviceId = intent.getStringExtra(EXTRA_DEVICE_ID).orEmpty()
            val userId = intent.getStringExtra(EXTRA_USER_ID).orEmpty()
            val nickname = intent.getStringExtra(EXTRA_NICKNAME).orEmpty()
            val pushUrl = intent.getStringExtra(EXTRA_PUSH_URL).orEmpty()
            if (token.isBlank() || deviceId.length !in 8..128 ||
                !(pushUrl.startsWith("ws://") || pushUrl.startsWith("wss://"))) {
                stopSelf()
                return START_NOT_STICKY
            }
            Log.i(TAG, "启动参数检查通过，deviceIdLength=${deviceId.length}, pushUrlValid=true")
            PushCredentialStore.save(this, token, deviceId, userId, nickname, pushUrl)
            userStopped = false
        }

        val credentials = PushCredentialStore.read(this)
        if (credentials == null || userStopped) {
            Log.w(TAG, "没有可用的后台推送凭据或服务已停止，credentialsAvailable=${credentials != null}")
            stopSelf()
            return START_NOT_STICKY
        }

        Log.i(TAG, "前台服务已启动，准备连接推送 WebSocket")
        startAsForeground()
        connect(credentials)
        return START_STICKY
    }

    private fun startAsForeground() {
        val notification = notificationBuilder(SERVICE_CHANNEL)
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle("GroupIM 后台来电服务")
            .setContentText("正在保持来电连接")
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .build()

        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                SERVICE_NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING
            )
        } else {
            startForeground(SERVICE_NOTIFICATION_ID, notification)
        }
    }

    private fun connect(credentials: Map<String, String>) {
        if (userStopped || socket != null) return
        val request = try {
            Request.Builder().url(credentials.getValue("pushUrl")).build()
        } catch (error: Exception) {
            Log.e(TAG, "推送 WebSocket URL 无效", error)
            scheduleReconnect()
            return
        }

        socket = httpClient.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                Log.i(TAG, "WebSocket 已建立，HTTP=${response.code}，发送 Token 认证")
                val auth = JSONObject()
                    .put("type", "auth")
                    .put("token", credentials.getValue("token"))
                    .put("device_id", credentials.getValue("deviceId"))
                if (!webSocket.send(auth.toString())) {
                    Log.e(TAG, "发送推送认证消息失败")
                    webSocket.cancel()
                } else {
                    Log.i(TAG, "推送认证消息已发送（不记录 Token）")
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                val type = try { JSONObject(text).optString("type", "unknown") } catch (_: Exception) { "invalid_json" }
                Log.i(TAG, "收到服务端消息 type=$type")
                handleServerMessage(webSocket, text)
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                Log.w(TAG, "服务端要求关闭连接 code=$code reason=$reason")
                webSocket.close(code, reason)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                Log.w(TAG, "推送 WebSocket 已关闭 code=$code reason=$reason")
                if (socket === webSocket) socket = null
                authenticated = false
                stopHeartbeat()
                scheduleReconnect()
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                Log.e(TAG, "推送 WebSocket 连接失败，httpCode=${response?.code ?: -1}", t)
                if (socket === webSocket) socket = null
                authenticated = false
                stopHeartbeat()
                scheduleReconnect()
            }
        })
    }

    private fun handleServerMessage(webSocket: WebSocket, raw: String) {
        val message = try { JSONObject(raw) } catch (_: Exception) { return }
        when (message.optString("type")) {
            "push_ready" -> {
                Log.i(TAG, "后台推送认证成功，服务端已注册设备")
                authenticated = true
                reconnectDelay = 1_000L
                startHeartbeat()
            }
            "chat" -> {
                showChatMessage(message)
            }
            "call_invite" -> {
                Log.i(TAG, "收到来电邀请，准备显示通知")
                val callId = message.optString("call_id")
                val callerId = message.optString("from_user_id")
                val media = if (message.optString("media") == "video") "video" else "audio"
                if (callId.isNotBlank() && callerId.isNotBlank()) {
                    showIncomingCall(callId, callerId, media)
                }
            }
            "call_taken", "call_rejected_elsewhere", "call_timeout",
            "call_hangup", "call_peer_disconnected", "call_cancelled",
            "call_rejected", "call_failed" -> {
                cancelIncomingCall(message.optString("call_id"))
            }
            "error" -> {
                val text = message.optString("msg")
                Log.e(TAG, "服务端拒绝推送请求：$text")
                if (text.contains("Token") || text.contains("设备注册失败")) {
                    userStopped = true
                    stopConnection()
                    PushCredentialStore.clear(this)
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
            "pong" -> Log.d(TAG, "推送心跳收到 pong")
        }
    }

    private fun startHeartbeat() {
        stopHeartbeat()
        heartbeatTask = object : Runnable {
            override fun run() {
                if (!authenticated || userStopped) return
                val activeSocket = socket
                val sent = activeSocket?.send(JSONObject().put("type", "ping").toString()) ?: false
                if (!sent) {
                    Log.w(TAG, "发送推送心跳失败，authenticated=$authenticated, socketPresent=${activeSocket != null}")
                    activeSocket?.cancel()
                    return
                }
                Log.i(TAG, "推送心跳 ping 已提交发送，20 秒后再次发送")
                handler.postDelayed(this, 20_000L)
            }
        }
        Log.i(TAG, "启动推送心跳定时器，首次 ping 将在 20 秒后发送")
        handler.postDelayed(heartbeatTask!!, 20_000L)
    }

    private fun stopHeartbeat() {
        val wasActive = heartbeatTask != null
        heartbeatTask?.let(handler::removeCallbacks)
        heartbeatTask = null
        if (wasActive) Log.w(TAG, "推送心跳定时器已停止")
    }

    private fun scheduleReconnect() {
        if (userStopped || reconnectTask != null) return
        val delay = reconnectDelay
        Log.w(TAG, "安排推送重连，${delay}ms 后尝试")
        reconnectDelay = (reconnectDelay * 2).coerceAtMost(60_000L)
        reconnectTask = Runnable {
            reconnectTask = null
            val credentials = PushCredentialStore.read(this)
            if (credentials == null) {
                stopSelf()
            } else {
                connect(credentials)
            }
        }.also { handler.postDelayed(it, delay) }
    }

    private fun stopConnection() {
        reconnectTask?.let(handler::removeCallbacks)
        reconnectTask = null
        stopHeartbeat()
        authenticated = false
        socket?.close(1000, "service stopped")
        socket = null
    }

    private fun showChatMessage(message: JSONObject) {
        if (appForeground) return

        val from = message.optString("from").ifBlank { "新消息" }
        val currentUserId = PushCredentialStore.read(this)?.get("userId").orEmpty()
        if (from == currentUserId) return
        val room = message.optString("room")
        val groupId = message.optString("group_id")
        val peerId = if (room == "direct") from else groupId.ifBlank {
            message.optString("to")
        }
        val title = when (room) {
            "private_group" -> "群聊消息 · $groupId"
            "group" -> "公共群聊有新消息"
            else -> "$from 发来消息"
        }
        val rawBody = message.optString("message").ifBlank { "你收到一条新消息" }
        val body = if (rawBody.length > 120) rawBody.take(117) + "…" else rawBody
        val messageId = message.optString("message_id")
        val notificationId = 30_000 + ((messageId.ifBlank {
            "${from}:${message.optLong("timestamp")}"
        }.hashCode()) and 0x3fffffff)

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(EXTRA_CHAT_PEER_ID, peerId)
            putExtra(EXTRA_CHAT_ROOM, room)
            putExtra(EXTRA_CHAT_GROUP_ID, groupId)
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            notificationId,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val notification = notificationBuilder(MESSAGE_CHANNEL)
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(rawBody))
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setPriority(Notification.PRIORITY_HIGH)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(contentIntent)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java)
            .notify(notificationId, notification)
        Log.i(TAG, "后台聊天消息通知已显示，room=$room")
    }

    private fun showIncomingCall(callId: String, callerId: String, media: String) {
        if (appForeground) {
            cancelIncomingCall(callId)
            return
        }
        val requestCode = 10_000 + (callId.hashCode() and 0x3fffffff)
        val openIntent = callPendingIntent("open", callId, callerId, media, requestCode)
        val answerIntent = callPendingIntent("answer", callId, callerId, media, requestCode + 1)
        val rejectIntent = callPendingIntent("reject", callId, callerId, media, requestCode + 2)
        val fullScreenIntent = PendingIntent.getActivity(
            this,
            requestCode + 3,
            Intent(this, IncomingCallActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_CALLER_ID, callerId)
                putExtra(EXTRA_CALL_MEDIA, media)
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val title = if (media == "video") "视频通话" else "语音通话"
        val builder = notificationBuilder(CALL_CHANNEL)
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle("$callerId 邀请你进行$title")
            .setContentText("GroupIM 来电")
            .setCategory(Notification.CATEGORY_CALL)
            .setPriority(Notification.PRIORITY_MAX)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setContentIntent(openIntent)
            .setFullScreenIntent(fullScreenIntent, true)
            .setAutoCancel(true)
            .addAction(Notification.Action.Builder(null, "接听", answerIntent).build())
            .addAction(Notification.Action.Builder(null, "拒绝", rejectIntent).build())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder.setTimeoutAfter(45_000L)
        }
        val notification = builder.build()
        getSystemService(NotificationManager::class.java)
            .notify(notificationId(callId), notification)
    }

    private fun callPendingIntent(
        action: String,
        callId: String,
        callerId: String,
        media: String,
        requestCode: Int
    ): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(EXTRA_CALL_ACTION, action)
            putExtra(EXTRA_CALL_ID, callId)
            putExtra(EXTRA_CALLER_ID, callerId)
            putExtra(EXTRA_CALL_MEDIA, media)
        }
        return PendingIntent.getActivity(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun notificationBuilder(channelId: String): Notification.Builder =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

    private fun notificationId(callId: String): Int =
        20_000 + (callId.hashCode() and 0x3fffffff)

    private fun cancelIncomingCall(callId: String) {
        if (callId.isBlank()) return
        getSystemService(NotificationManager::class.java).cancel(notificationId(callId))
    }

    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                SERVICE_CHANNEL,
                "后台来电连接",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "保持 GroupIM 后台来电连接"
                setShowBadge(false)
            }
        )
        val ringtoneAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        manager.createNotificationChannel(
            NotificationChannel(
                MESSAGE_CHANNEL,
                "聊天消息",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "GroupIM 单聊和群聊新消息提醒"
                enableVibration(true)
                setSound(
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            }
        )
        manager.createNotificationChannel(
            NotificationChannel(
                CALL_CHANNEL,
                "来电提醒",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "GroupIM 语音和视频来电提醒"
                enableVibration(true)
                setSound(
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                    ringtoneAttributes
                )
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
        )
    }

    override fun onDestroy() {
        Log.w(TAG, "后台推送服务 onDestroy")
        userStopped = true
        stopConnection()
        httpClient.dispatcher.executorService.shutdown()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
