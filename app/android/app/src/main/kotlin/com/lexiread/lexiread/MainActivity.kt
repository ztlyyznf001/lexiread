package com.lexiread.lexiread

import android.content.Context
import android.speech.tts.TextToSpeech
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterActivity() {
  private var tts: TextToSpeech? = null
  @Volatile private var ttsReady: Boolean = false
  private var pendingText: String? = null
  private var pendingRate: Float = 0.92f

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val messenger = flutterEngine.dartExecutor.binaryMessenger

    MethodChannel(messenger, "com.lexiread/tts").setMethodCallHandler { call, result ->
      when (call.method) {
        "speak" -> {
          val text = call.argument<String>("text")?.trim().orEmpty()
          if (text.isEmpty()) {
            result.success(false)
            return@setMethodCallHandler
          }
          val rate = (call.argument<Double>("rate") ?: 0.92).toFloat().coerceIn(0.5f, 1.5f)
          speakOffline(text, rate)
          result.success(true)
        }
        "stop" -> {
          tts?.stop()
          result.success(true)
        }
        else -> result.notImplemented()
      }
    }

    val vault = getSharedPreferences("lexiread_secure_vault", Context.MODE_PRIVATE)
    MethodChannel(messenger, "com.lexiread/secure_storage").setMethodCallHandler { call, result ->
      val key = call.argument<String>("key")
      if (key.isNullOrEmpty()) {
        result.error("INVALID_ARGS", "Missing key", null)
        return@setMethodCallHandler
      }
      when (call.method) {
        "read" -> result.success(vault.getString(key, null))
        "write" -> {
          val value = call.argument<String>("value")
          if (value == null) {
            result.error("INVALID_ARGS", "Missing value", null)
          } else {
            vault.edit().putString(key, value).apply()
            result.success(true)
          }
        }
        "delete" -> {
          vault.edit().remove(key).apply()
          result.success(true)
        }
        else -> result.notImplemented()
      }
    }
  }

  private fun speakOffline(text: String, rate: Float) {
    if (tts == null) {
      pendingText = text
      pendingRate = rate
      tts = TextToSpeech(applicationContext) { status ->
        if (status == TextToSpeech.SUCCESS) {
          tts?.language = Locale.US
          ttsReady = true
          pendingText?.let { queued ->
            pendingText = null
            tts?.setSpeechRate(pendingRate)
            tts?.speak(queued, TextToSpeech.QUEUE_FLUSH, null, "lexiread_utterance")
          }
        }
      }
      return
    }
    if (ttsReady) {
      tts?.setSpeechRate(rate)
      tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "lexiread_utterance")
    } else {
      pendingText = text
      pendingRate = rate
    }
  }

  override fun onDestroy() {
    tts?.stop()
    tts?.shutdown()
    tts = null
    ttsReady = false
    super.onDestroy()
  }
}
