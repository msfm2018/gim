package com.example.hw

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Full-screen incoming-call UI shown over the lock screen when Android
 * permits full-screen call notifications for this app.
 */
class IncomingCallActivity : Activity() {
    private var callId: String = ""
    private var callerId: String = ""
    private var media: String = "audio"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        readCallExtras(intent)
        configureLockScreenPresentation()
        renderCallScreen()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        readCallExtras(intent)
        renderCallScreen()
    }

    private fun readCallExtras(source: Intent?) {
        callId = source?.getStringExtra(PushConnectionService.EXTRA_CALL_ID).orEmpty()
        callerId = source?.getStringExtra(PushConnectionService.EXTRA_CALLER_ID).orEmpty()
        media = source?.getStringExtra(PushConnectionService.EXTRA_CALL_MEDIA) ?: "audio"
        if (callId.isBlank() || callerId.isBlank()) finish()
    }

    private fun configureLockScreenPresentation() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.statusBarColor = Color.rgb(18, 24, 38)
        window.navigationBarColor = Color.rgb(18, 24, 38)
    }

    private fun renderCallScreen() {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(32, 48, 32, 48)
            setBackgroundColor(Color.rgb(18, 24, 38))
        }

        val appName = TextView(this).apply {
            text = "GroupIM"
            textSize = 18f
            setTextColor(Color.LTGRAY)
            gravity = Gravity.CENTER
        }
        val caller = TextView(this).apply {
            text = callerId
            textSize = 30f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setPadding(0, 48, 0, 12)
        }
        val description = TextView(this).apply {
            text = if (media == "video") "邀请你进行视频通话" else "邀请你进行语音通话"
            textSize = 17f
            setTextColor(Color.LTGRAY)
            gravity = Gravity.CENTER
            setPadding(0, 0, 0, 64)
        }
        val actions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        val reject = Button(this).apply {
            text = "拒绝"
            textSize = 18f
            setTextColor(Color.WHITE)
            setBackgroundColor(Color.rgb(210, 55, 65))
            setOnClickListener { openMainActivity("reject") }
        }
        val answer = Button(this).apply {
            text = "接听"
            textSize = 18f
            setTextColor(Color.WHITE)
            setBackgroundColor(Color.rgb(25, 155, 80))
            setOnClickListener { openMainActivity("answer") }
        }
        actions.addView(reject, LinearLayout.LayoutParams(0, 64, 1f).apply {
            marginEnd = 12
        })
        actions.addView(answer, LinearLayout.LayoutParams(0, 64, 1f).apply {
            marginStart = 12
        })
        root.addView(appName)
        root.addView(caller)
        root.addView(description)
        root.addView(actions, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ))
        setContentView(root)
    }

    private fun openMainActivity(action: String) {
        val main = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(PushConnectionService.EXTRA_CALL_ACTION, action)
            putExtra(PushConnectionService.EXTRA_CALL_ID, callId)
            putExtra(PushConnectionService.EXTRA_CALLER_ID, callerId)
            putExtra(PushConnectionService.EXTRA_CALL_MEDIA, media)
        }
        startActivity(main)
        finish()
    }
}
