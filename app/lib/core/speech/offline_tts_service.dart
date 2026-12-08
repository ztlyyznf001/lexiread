import 'package:flutter/services.dart';

/// Zero-dependency offline English speech synthesizer backed by platform-native engines:
/// - iOS: `AVSpeechSynthesizer` (`AVFoundation`) via `com.lexiread/tts`
/// - Android: `android.speech.tts.TextToSpeech` (`Locale.US`) via `com.lexiread/tts`
///
/// Works 100% offline with zero network calls and degrades gracefully to a no-op
/// in headless Dart / widget test environments where the channel is not registered.
class OfflineTtsService {
  OfflineTtsService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'com.lexiread/tts';

  final MethodChannel _channel;

  Future<bool> speakWord(String word, {String language = 'en-US'}) {
    final clean = word.trim();
    if (clean.isEmpty) return Future.value(false);
    return _invokeSpeak(text: clean, language: language, rate: 0.88);
  }

  Future<bool> speakSentence(
    String sentence, {
    String language = 'en-US',
    double rate = 0.94,
  }) {
    final clean = sentence.trim();
    if (clean.isEmpty) return Future.value(false);
    return _invokeSpeak(
      text: clean,
      language: language,
      rate: rate.clamp(0.5, 1.8),
    );
  }

  /// Speaks an entire English paragraph at configurable speed (`0.75x` / `1.0x` / `1.25x`).
  Future<bool> speakParagraph(
    String paragraph, {
    String language = 'en-US',
    double speedMultiplier = 1.0,
  }) {
    final clean = paragraph.trim();
    if (clean.isEmpty) return Future.value(false);
    final rate = (0.94 * speedMultiplier).clamp(0.55, 1.65);
    return _invokeSpeak(text: clean, language: language, rate: rate);
  }

  Future<void> stop() async {
    try {
      await _channel.invokeMethod<bool>('stop');
    } on MissingPluginException {
      // Headless unit/widget test environment.
    } on PlatformException {
      // Ignore native audio interruption errors.
    }
  }

  Future<bool> _invokeSpeak({
    required String text,
    required String language,
    required double rate,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('speak', {
        'text': text,
        'language': language,
        'rate': rate,
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
