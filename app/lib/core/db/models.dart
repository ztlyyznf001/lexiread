import 'dart:convert';

class AppUser {
  const AppUser({
    required this.id,
    required this.email,
    required this.displayName,
    required this.accessToken,
    required this.tokenExpiresAt,
    required this.lastLoginAt,
    required this.createdAt,
  });

  final String id;
  final String email;
  final String displayName;
  final String accessToken;
  final int tokenExpiresAt;
  final int lastLoginAt;
  final int createdAt;

  factory AppUser.fromMap(Map<String, Object?> map) {
    return AppUser(
      id: map['id'] as String,
      email: map['email'] as String,
      displayName: map['display_name'] as String,
      accessToken: (map['access_token'] as String?) ?? '',
      tokenExpiresAt: (map['token_expires_at'] as int?) ?? 0,
      lastLoginAt: (map['last_login_at'] as int?) ?? 0,
      createdAt: (map['created_at'] as int?) ?? 0,
    );
  }
}

class Article {
  const Article({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.summary,
    required this.category,
    required this.difficulty,
    required this.coverAsset,
    required this.author,
    required this.wordCount,
    required this.estimatedMinutes,
    required this.paragraphs,
    required this.isCached,
    required this.publishedAt,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String subtitle;
  final String summary;
  final String category;
  final String difficulty;
  final String coverAsset;
  final String author;
  final int wordCount;
  final int estimatedMinutes;
  final List<String> paragraphs;
  final bool isCached;
  final String publishedAt;
  final int updatedAt;

  factory Article.fromDb(Map<String, Object?> map) {
    final rawParagraphs = jsonDecode(map['paragraphs_json'] as String) as List;
    return Article(
      id: map['id'] as String,
      title: map['title'] as String,
      subtitle: map['subtitle'] as String,
      summary: map['summary'] as String,
      category: map['category'] as String,
      difficulty: map['difficulty'] as String,
      coverAsset: map['cover_asset'] as String,
      author: map['author'] as String,
      wordCount: map['word_count'] as int,
      estimatedMinutes: map['estimated_minutes'] as int,
      paragraphs: rawParagraphs.map((e) => e.toString()).toList(),
      isCached: (map['is_cached'] as int? ?? 1) == 1,
      publishedAt: map['published_at'] as String,
      updatedAt: map['updated_at'] as int,
    );
  }

  Map<String, Object?> toDb() {
    return {
      'id': id,
      'title': title,
      'subtitle': subtitle,
      'summary': summary,
      'category': category,
      'difficulty': difficulty,
      'cover_asset': coverAsset,
      'author': author,
      'word_count': wordCount,
      'estimated_minutes': estimatedMinutes,
      'paragraphs_json': jsonEncode(paragraphs),
      'is_cached': isCached ? 1 : 0,
      'published_at': publishedAt,
      'updated_at': updatedAt,
    };
  }
}

class ReadingProgress {
  const ReadingProgress({
    required this.userId,
    required this.articleId,
    this.progressPercent = 0.0,
    this.scrollOffset = 0.0,
    this.lastParagraphIndex = 0,
    this.isCompleted = false,
    this.completedAt,
    this.totalReadSeconds = 0,
    this.version = 1,
    this.syncStatus = 'pending',
    required this.updatedAt,
  });

  final String userId;
  final String articleId;
  final double progressPercent;
  final double scrollOffset;
  final int lastParagraphIndex;
  final bool isCompleted;
  final int? completedAt;
  final int totalReadSeconds;
  final int version;
  final String syncStatus;
  final int updatedAt;

  ReadingProgress copyWith({
    double? progressPercent,
    double? scrollOffset,
    int? lastParagraphIndex,
    bool? isCompleted,
    int? completedAt,
    int? totalReadSeconds,
    int? version,
    String? syncStatus,
    int? updatedAt,
  }) {
    return ReadingProgress(
      userId: userId,
      articleId: articleId,
      progressPercent: progressPercent ?? this.progressPercent,
      scrollOffset: scrollOffset ?? this.scrollOffset,
      lastParagraphIndex: lastParagraphIndex ?? this.lastParagraphIndex,
      isCompleted: isCompleted ?? this.isCompleted,
      completedAt: completedAt ?? this.completedAt,
      totalReadSeconds: totalReadSeconds ?? this.totalReadSeconds,
      version: version ?? this.version,
      syncStatus: syncStatus ?? this.syncStatus,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory ReadingProgress.fromDb(Map<String, Object?> map) {
    return ReadingProgress(
      userId: map['user_id'] as String,
      articleId: map['article_id'] as String,
      progressPercent: (map['progress_percent'] as num).toDouble(),
      scrollOffset: (map['scroll_offset'] as num).toDouble(),
      lastParagraphIndex: map['last_paragraph_index'] as int,
      isCompleted: (map['is_completed'] as int) == 1,
      completedAt: map['completed_at'] as int?,
      totalReadSeconds: map['total_read_seconds'] as int,
      version: map['version'] as int,
      syncStatus: map['sync_status'] as String,
      updatedAt: map['updated_at'] as int,
    );
  }

  Map<String, Object?> toDb() {
    return {
      'user_id': userId,
      'article_id': articleId,
      'progress_percent': progressPercent,
      'scroll_offset': scrollOffset,
      'last_paragraph_index': lastParagraphIndex,
      'is_completed': isCompleted ? 1 : 0,
      'completed_at': completedAt,
      'total_read_seconds': totalReadSeconds,
      'version': version,
      'sync_status': syncStatus,
      'updated_at': updatedAt,
    };
  }

  Map<String, dynamic> toSyncJson() => toDb();
}

class ArticleWithProgress {
  const ArticleWithProgress({required this.article, this.progress});

  final Article article;
  final ReadingProgress? progress;

  double get progressPercent => progress?.progressPercent ?? 0.0;
  bool get isCompleted => progress?.isCompleted ?? false;
  int get totalReadSeconds => progress?.totalReadSeconds ?? 0;
}

class VocabularyEntry {
  const VocabularyEntry({
    required this.id,
    required this.userId,
    required this.word,
    required this.wordNormalized,
    required this.phonetic,
    required this.partOfSpeech,
    required this.meaningZh,
    required this.meaningEn,
    required this.exampleSentence,
    required this.articleId,
    required this.paragraphIndex,
    required this.contextSentence,
    this.articleTitle = '',
    this.isDeleted = false,
    this.deletedAt,
    this.version = 1,
    this.syncStatus = 'pending',
    required this.createdAt,
    required this.updatedAt,
    this.easeFactor = 2.5,
    this.intervalDays = 0,
    this.reviewCount = 0,
    this.nextReviewAt = 0,
    this.lastReviewedAt,
  });

  final String id;
  final String userId;
  final String word;
  final String wordNormalized;
  final String phonetic;
  final String partOfSpeech;
  final String meaningZh;
  final String meaningEn;
  final String exampleSentence;
  final String articleId;
  final int paragraphIndex;
  final String contextSentence;
  final String articleTitle;
  final bool isDeleted;
  final int? deletedAt;
  final int version;
  final String syncStatus;
  final int createdAt;
  final int updatedAt;
  final double easeFactor;
  final int intervalDays;
  final int reviewCount;
  final int nextReviewAt;
  final int? lastReviewedAt;

  bool isDueForReview([int? nowMs]) =>
      nextReviewAt <= (nowMs ?? DateTime.now().millisecondsSinceEpoch);

  bool get isMastered => intervalDays >= 6 && reviewCount >= 2;

  VocabularyEntry copyWith({
    bool? isDeleted,
    int? deletedAt,
    int? version,
    String? syncStatus,
    int? updatedAt,
    double? easeFactor,
    int? intervalDays,
    int? reviewCount,
    int? nextReviewAt,
    int? lastReviewedAt,
  }) {
    return VocabularyEntry(
      id: id,
      userId: userId,
      word: word,
      wordNormalized: wordNormalized,
      phonetic: phonetic,
      partOfSpeech: partOfSpeech,
      meaningZh: meaningZh,
      meaningEn: meaningEn,
      exampleSentence: exampleSentence,
      articleId: articleId,
      paragraphIndex: paragraphIndex,
      contextSentence: contextSentence,
      articleTitle: articleTitle,
      isDeleted: isDeleted ?? this.isDeleted,
      deletedAt: deletedAt ?? this.deletedAt,
      version: version ?? this.version,
      syncStatus: syncStatus ?? this.syncStatus,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      easeFactor: easeFactor ?? this.easeFactor,
      intervalDays: intervalDays ?? this.intervalDays,
      reviewCount: reviewCount ?? this.reviewCount,
      nextReviewAt: nextReviewAt ?? this.nextReviewAt,
      lastReviewedAt: lastReviewedAt ?? this.lastReviewedAt,
    );
  }

  factory VocabularyEntry.fromDb(Map<String, Object?> map) {
    return VocabularyEntry(
      id: map['id'] as String,
      userId: map['user_id'] as String,
      word: map['word'] as String,
      wordNormalized: map['word_normalized'] as String,
      phonetic: map['phonetic'] as String,
      partOfSpeech: map['part_of_speech'] as String,
      meaningZh: map['meaning_zh'] as String,
      meaningEn: map['meaning_en'] as String,
      exampleSentence: map['example_sentence'] as String,
      articleId: map['article_id'] as String,
      paragraphIndex: map['paragraph_index'] as int,
      contextSentence: map['context_sentence'] as String,
      articleTitle: (map['article_title'] as String?) ?? '',
      isDeleted: (map['is_deleted'] as int? ?? 0) == 1,
      deletedAt: map['deleted_at'] as int?,
      version: map['version'] as int? ?? 1,
      syncStatus: map['sync_status'] as String? ?? 'pending',
      createdAt: map['created_at'] as int,
      updatedAt: map['updated_at'] as int,
      easeFactor: (map['ease_factor'] as num?)?.toDouble() ?? 2.5,
      intervalDays: (map['interval_days'] as num?)?.toInt() ?? 0,
      reviewCount: (map['review_count'] as num?)?.toInt() ?? 0,
      nextReviewAt: (map['next_review_at'] as num?)?.toInt() ?? 0,
      lastReviewedAt: (map['last_reviewed_at'] as num?)?.toInt(),
    );
  }

  Map<String, Object?> toDb() {
    return {
      'id': id,
      'user_id': userId,
      'word': word,
      'word_normalized': wordNormalized,
      'phonetic': phonetic,
      'part_of_speech': partOfSpeech,
      'meaning_zh': meaningZh,
      'meaning_en': meaningEn,
      'example_sentence': exampleSentence,
      'article_id': articleId,
      'paragraph_index': paragraphIndex,
      'context_sentence': contextSentence,
      'is_deleted': isDeleted ? 1 : 0,
      'deleted_at': deletedAt,
      'version': version,
      'sync_status': syncStatus,
      'created_at': createdAt,
      'updated_at': updatedAt,
      'ease_factor': easeFactor,
      'interval_days': intervalDays,
      'review_count': reviewCount,
      'next_review_at': nextReviewAt,
      'last_reviewed_at': lastReviewedAt,
    };
  }
}

class DictionaryEntry {
  const DictionaryEntry({
    required this.word,
    required this.phonetic,
    required this.partOfSpeech,
    required this.meaningZh,
    required this.meaningEn,
    required this.exampleSentence,
    this.source = 'local_dict',
  });

  final String word;
  final String phonetic;
  final String partOfSpeech;
  final String meaningZh;
  final String meaningEn;
  final String exampleSentence;
  final String source;

  factory DictionaryEntry.fromJson(
    Map<String, dynamic> json, {
    String source = 'local_dict',
  }) {
    return DictionaryEntry(
      word: json['word'] as String,
      phonetic: (json['phonetic'] as String?) ?? '',
      partOfSpeech: (json['part_of_speech'] as String?) ?? 'n.',
      meaningZh: (json['meaning_zh'] as String?) ?? '',
      meaningEn: (json['meaning_en'] as String?) ?? '',
      exampleSentence: (json['example_sentence'] as String?) ?? '',
      source: source,
    );
  }
}

class AnalyticsEventRecord {
  const AnalyticsEventRecord({
    required this.eventId,
    required this.eventName,
    required this.userId,
    required this.deviceId,
    required this.sessionId,
    required this.appVersion,
    required this.platform,
    required this.networkType,
    required this.ts,
    required this.payload,
    this.status = 'pending',
    this.retryCount = 0,
    this.nextRetryAt = 0,
    this.lastError,
    required this.createdAt,
  });

  final String eventId;
  final String eventName;
  final String userId;
  final String deviceId;
  final String sessionId;
  final String appVersion;
  final String platform;
  final String networkType;
  final int ts;
  final Map<String, dynamic> payload;
  final String status;
  final int retryCount;
  final int nextRetryAt;
  final String? lastError;
  final int createdAt;

  factory AnalyticsEventRecord.fromDb(Map<String, Object?> map) {
    return AnalyticsEventRecord(
      eventId: map['event_id'] as String,
      eventName: map['event_name'] as String,
      userId: map['user_id'] as String,
      deviceId: map['device_id'] as String,
      sessionId: map['session_id'] as String,
      appVersion: map['app_version'] as String,
      platform: map['platform'] as String,
      networkType: map['network_type'] as String,
      ts: map['ts'] as int,
      payload:
          jsonDecode(map['payload_json'] as String) as Map<String, dynamic>,
      status: map['status'] as String,
      retryCount: map['retry_count'] as int,
      nextRetryAt: map['next_retry_at'] as int,
      lastError: map['last_error'] as String?,
      createdAt: map['created_at'] as int,
    );
  }

  Map<String, Object?> toDb() {
    return {
      'event_id': eventId,
      'event_name': eventName,
      'user_id': userId,
      'device_id': deviceId,
      'session_id': sessionId,
      'app_version': appVersion,
      'platform': platform,
      'network_type': networkType,
      'ts': ts,
      'payload_json': jsonEncode(payload),
      'status': status,
      'retry_count': retryCount,
      'next_retry_at': nextRetryAt,
      'last_error': lastError,
      'created_at': createdAt,
    };
  }

  Map<String, dynamic> toUploadJson() {
    return {
      'event_id': eventId,
      'event_name': eventName,
      'user_id': userId,
      'device_id': deviceId,
      'session_id': sessionId,
      'app_version': appVersion,
      'platform': platform,
      'network_type': networkType,
      'ts': ts,
      'payload': payload,
    };
  }
}
