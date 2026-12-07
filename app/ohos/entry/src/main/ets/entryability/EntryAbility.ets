
import {
  FlutterAbility,
  FlutterEngine,
  MethodCall,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { preferences } from '@kit.ArkData';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';

export default class EntryAbility extends FlutterAbility {
  private secureChannel: MethodChannel | null = null;
  private ttsChannel: MethodChannel | null = null;
  private ttsEngine: textToSpeech.TextToSpeechEngine | null = null;
  private usingEnglishVoice: boolean = false;
  private enVoiceDownloadTriggered: boolean = false;
  private requestCounter: number = 0;

  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine);
    GeneratedPluginRegistrant.registerWith(flutterEngine);
    this.registerSecureStorageChannel(flutterEngine);
    this.registerTtsChannel(flutterEngine);
  }

  private registerSecureStorageChannel(flutterEngine: FlutterEngine): void {
    this.secureChannel = new MethodChannel(
      flutterEngine.dartExecutor,
      'com.lexiread/secure_storage',
    );
    this.secureChannel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        try {
          const store = preferences.getPreferencesSync(this.context, {
            name: 'lexiread_secure_vault',
          });
          const key = call.argument('key') as string;
          if (!key || key.length === 0) {
            result.error('INVALID_ARGS', 'Missing key', null);
            return;
          }
          if (call.method === 'read') {
            const exists = store.hasSync(key);
            if (!exists) {
              result.success(null);
            } else {
              const val = store.getSync(key, '') as string;
              result.success(val.length > 0 ? val : null);
            }
          } else if (call.method === 'write') {
            const value = call.argument('value') as string;
            if (value === undefined || value === null) {
              result.error('INVALID_ARGS', 'Missing value', null);
              return;
            }
            store.putSync(key, value);
            store.flushSync();
            result.success(true);
          } else if (call.method === 'delete') {
            store.deleteSync(key);
            store.flushSync();
            result.success(true);
          } else {
            result.notImplemented();
          }
        } catch (err) {
          result.error('OHOS_VAULT_ERROR', `${err}`, null);
        }
      },
    });
  }

  private registerTtsChannel(flutterEngine: FlutterEngine): void {
    this.ttsChannel = new MethodChannel(
      flutterEngine.dartExecutor,
      'com.lexiread/tts',
    );
    this.ttsChannel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        if (call.method === 'speak') {
          const text = ((call.argument('text') as string) ?? '').trim();
          if (text.length === 0) {
            result.success(false);
            return;
          }
          const rate = (call.argument('rate') as number) ?? 0.92;
          this.speakOffline(text, rate)
            .then((ok) => result.success(ok))
            .catch(() => result.success(false));
        } else if (call.method === 'stop') {
          try {
            this.ttsEngine?.stop();
          } catch (_) {
            // ignore stop errors when idle
          }
          result.success(true);
        } else {
          result.notImplemented();
        }
      },
    });
  }

  private async ensureTtsEngine(): Promise<textToSpeech.TextToSpeechEngine | null> {
    if (this.ttsEngine !== null) {
      return this.ttsEngine;
    }

    // Tier 1: Pure US English offline timbre (Laura, person=8; requires downloaded en-US voice pack)
    try {
      const enParams: textToSpeech.CreateEngineParams = {
        language: 'en-US',
        person: 8,
        online: 1,
        extraParams: {
          'style': 'interaction-broadcast',
          'locate': 'CN',
          'name': 'LexiReadTtsEn',
        },
      };
      this.ttsEngine = await textToSpeech.createEngine(enParams);
      this.usingEnglishVoice = true;
      this.attachTtsListener(this.ttsEngine);
      return this.ttsEngine;
    } catch (_) {
      // Trigger one-time silent background download of Laura (en-US, person=8) on API 19+
      this.triggerEnglishVoiceDownloadOnce();
    }

    // Tier 2: Pre-installed offline bilingual voice (zh-CN Ling Xiaoshan person=13 / default person=0)
    // Available out-of-the-box on every HarmonyOS device and speaks English words & sentences offline.
    for (const personId of [13, 0]) {
      try {
        const zhParams: textToSpeech.CreateEngineParams = {
          language: 'zh-CN',
          person: personId,
          online: 1,
          extraParams: {
            'style': 'interaction-broadcast',
            'locate': 'CN',
            'name': 'LexiReadTts',
          },
        };
        this.ttsEngine = await textToSpeech.createEngine(zhParams);
        this.usingEnglishVoice = false;
        this.attachTtsListener(this.ttsEngine);
        return this.ttsEngine;
      } catch (_) {
        // Try next candidate
      }
    }
    return null;
  }

  private attachTtsListener(engine: textToSpeech.TextToSpeechEngine): void {
    const listener: textToSpeech.SpeakListener = {
      onStart: (_requestId: string, _response: textToSpeech.StartResponse): void => {},
      onComplete: (_requestId: string, _response: textToSpeech.CompleteResponse): void => {},
      onStop: (_requestId: string, _response: textToSpeech.StopResponse): void => {},
      onError: (_requestId: string, _errorCode: number, _errorMessage: string): void => {},
    };
    engine.setListener(listener);
  }

  private triggerEnglishVoiceDownloadOnce(): void {
    if (this.enVoiceDownloadTriggered) {
      return;
    }
    this.enVoiceDownloadTriggered = true;
    try {
      const dlParams: textToSpeech.VoiceDownload = {
        requestId: `dlEnUs${++this.requestCounter}`,
        language: 'en-US',
        person: 8,
        style: 'interaction-broadcast',
      };
      textToSpeech.downloadVoice(dlParams, (err, res) => {
        if (!err && res) {
          res.on('complete', (_info: textToSpeech.VoiceInfo): void => {
            if (!this.usingEnglishVoice) {
              // Reset engine so the next utterance automatically upgrades to Laura en-US
              try {
                this.ttsEngine?.shutdown();
              } catch (_) {
                // ignore
              }
              this.ttsEngine = null;
            }
          });
        }
      });
    } catch (_) {
      // Offline or OS < API 19 — bilingual pre-installed voice remains active
    }
  }

  private async speakOffline(text: string, rate: number): Promise<boolean> {
    try {
      const engine = await this.ensureTtsEngine();
      if (engine === null) {
        return false;
      }
      if (engine.isBusy()) {
        engine.stop();
      }
      const clampedSpeed = Math.max(0.5, Math.min(2.0, rate));
      // CoreSpeechKit requires alphanumeric/Chinese requestId (no underscores)
      const speakParams: textToSpeech.SpeakParams = {
        requestId: `lexi${++this.requestCounter}`,
        extraParams: {
          'speed': clampedSpeed,
          'volume': 1.0,
          'pitch': 1.0,
          'playType': 1,
          'queueMode': 0,
        },
      };
      engine.speak(text, speakParams);
      return true;
    } catch (_) {
      return false;
    }
  }

  onDestroy(): void {
    try {
      this.ttsEngine?.stop();
      this.ttsEngine?.shutdown();
      this.ttsEngine = null;
    } catch (_) {
      // ignore teardown errors
    }
    super.onDestroy();
  }
}
