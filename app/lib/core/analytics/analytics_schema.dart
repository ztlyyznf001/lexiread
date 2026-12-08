/// Canonical analytics event definitions & strict required/optional schemas.
enum AnalyticsEventName {
  appOpen('app_open'),
  pageView('page_view'),
  articleListExpose('article_list_expose'),
  categorySwitch('category_switch'),
  articleOpen('article_open'),
  readDuration('read_duration'),
  wordLookup('word_lookup'),
  wordCollect('word_collect'),
  articleFinish('article_finish'),
  articleShare('article_share'),
  offlineCacheHit('offline_cache_hit'),
  aiInference('ai_inference'),
  quizSubmit('quiz_submit'),
  vocabReview('vocab_review'),
  ttsListen('tts_listen'),
  paragraphTranslate('paragraph_translate');

  const AnalyticsEventName(this.wireName);
  final String wireName;
}

class EventSchemaRule {
  const EventSchemaRule({
    required this.requiredKeys,
    this.optionalKeys = const {},
  });

  final Set<String> requiredKeys;
  final Set<String> optionalKeys;

  Set<String> get allowedKeys => {...requiredKeys, ...optionalKeys};
}

class AnalyticsSchemaRegistry {
  static const Map<AnalyticsEventName, EventSchemaRule> rules = {
    AnalyticsEventName.appOpen: EventSchemaRule(
      requiredKeys: {'launch_type'},
      optionalKeys: {'cold_start_ms', 'restored_session'},
    ),
    AnalyticsEventName.pageView: EventSchemaRule(
      requiredKeys: {'page_name'},
      optionalKeys: {'referrer_page', 'tab_index'},
    ),
    AnalyticsEventName.articleListExpose: EventSchemaRule(
      requiredKeys: {
        'article_id',
        'category',
        'difficulty',
        'position',
        'visible_ratio',
        'dwell_ms',
      },
      optionalKeys: {'list_session_id'},
    ),
    AnalyticsEventName.categorySwitch: EventSchemaRule(
      requiredKeys: {'from_category', 'to_category'},
      optionalKeys: {'difficulty_filter', 'result_count'},
    ),
    AnalyticsEventName.articleOpen: EventSchemaRule(
      requiredKeys: {
        'article_id',
        'category',
        'difficulty',
        'source',
        'is_offline_hit',
      },
      optionalKeys: {'resume_percent', 'target_paragraph'},
    ),
    AnalyticsEventName.readDuration: EventSchemaRule(
      requiredKeys: {
        'article_id',
        'duration_ms',
        'max_scroll_depth',
        'current_depth',
      },
      optionalKeys: {'theme', 'font_size', 'is_foreground', 'exit_reason'},
    ),
    AnalyticsEventName.wordLookup: EventSchemaRule(
      requiredKeys: {'article_id', 'word', 'paragraph_index', 'dict_source'},
      optionalKeys: {'matched_lemma', 'is_offline_hit', 'phrase_match'},
    ),
    AnalyticsEventName.wordCollect: EventSchemaRule(
      requiredKeys: {'article_id', 'word', 'action'},
      optionalKeys: {'vocab_total_count', 'paragraph_index'},
    ),
    AnalyticsEventName.articleFinish: EventSchemaRule(
      requiredKeys: {
        'article_id',
        'total_read_seconds',
        'word_collected_count',
      },
      optionalKeys: {'streak_days', 'completion_trigger'},
    ),
    AnalyticsEventName.articleShare: EventSchemaRule(
      requiredKeys: {'article_id', 'share_channel'},
      optionalKeys: {'quote_length'},
    ),
    AnalyticsEventName.offlineCacheHit: EventSchemaRule(
      requiredKeys: {'resource_type', 'article_id', 'network_status'},
      optionalKeys: {'query_ms'},
    ),
    AnalyticsEventName.aiInference: EventSchemaRule(
      requiredKeys: {'feature', 'model', 'source', 'cache_hit', 'latency_ms'},
      optionalKeys: {'total_tokens', 'fallback_used', 'article_id'},
    ),
    AnalyticsEventName.quizSubmit: EventSchemaRule(
      requiredKeys: {
        'article_id',
        'difficulty',
        'score',
        'total_questions',
        'passed',
        'duration_ms',
      },
      optionalKeys: {'source', 'cefr_level'},
    ),
    AnalyticsEventName.vocabReview: EventSchemaRule(
      requiredKeys: {'word', 'rating', 'review_count'},
      optionalKeys: {
        'interval_days',
        'new_interval_days',
        'ease_factor',
        'response_ms',
        'article_id',
      },
    ),
    AnalyticsEventName.ttsListen: EventSchemaRule(
      requiredKeys: {'article_id'},
      optionalKeys: {
        'action',
        'paragraph_index',
        'paragraphs_played',
        'speed',
        'speed_rate',
        'duration_ms',
        'total_paragraphs',
      },
    ),
    AnalyticsEventName.paragraphTranslate: EventSchemaRule(
      requiredKeys: {'article_id', 'paragraph_index', 'source', 'cache_hit'},
      optionalKeys: {'latency_ms', 'model'},
    ),
  };

  /// Validates that all mandatory business parameters are present and non-null.
  static List<String> validate(
    AnalyticsEventName event,
    Map<String, dynamic> payload,
  ) {
    final rule = rules[event]!;
    final errors = <String>[];
    for (final key in rule.requiredKeys) {
      if (!payload.containsKey(key) || payload[key] == null) {
        errors.add('Missing required field "$key" for ${event.wireName}');
      }
    }
    for (final key in payload.keys) {
      if (!rule.allowedKeys.contains(key)) {
        errors.add('Unexpected field "$key" for ${event.wireName}');
      }
    }
    return errors;
  }
}
