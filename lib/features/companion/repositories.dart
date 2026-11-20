import 'models.dart';

abstract interface class RatingRepository {
  Future<ProfileStats> profile(String userId);

  /// Own profile only. Null removes the photo; bytes are stored in PostgreSQL.
  Future<void> saveProfilePhoto(ProfilePhoto? photo);
  Future<List<RatingTask>> ratingTasks();

  /// Atomic batch, including optional blocks. Same payload retries are idempotent.
  Future<void> submitRatings(String rideId, List<RatingInput> inputs);
}

abstract interface class KeywordRepository {
  Future<List<Keyword>> keywords();
  Future<bool> keywordAlertsEnabled();
  Future<void> addKeyword(String text);
  Future<void> removeKeyword(String keywordId);
  Future<void> setKeywordEnabled(String keywordId, bool enabled);
  Future<void> setKeywordAlerts(bool enabled);
}

abstract interface class BlockingRepository {
  Future<List<UserSummary>> blockedUsers();
  Future<void> block(String targetId);
  Future<void> unblock(String targetId);
  Future<List<UserSummary>> blockedParticipants(String rideId);
}

abstract interface class NoticeRepository {
  Future<List<AppNotice>> notices();
  Future<void> markNoticeRead(String noticeId);
}

abstract interface class RideReadRepository {
  /// Common F-02/F-04/F-06 contract; excludes unauthorized memberships.
  Future<List<RideRecord>> rides();
  Future<RideRecord?> ride(String rideId);

  /// Only the host can read pending applicants.
  Future<List<UserSummary>> applicants(String rideId);
}

abstract interface class DeviceTokenRepository {
  Future<void> registerDeviceToken(String token);
  Future<void> removeDeviceToken(String token);
}

abstract class CompanionRepository
    implements
        RatingRepository,
        KeywordRepository,
        BlockingRepository,
        NoticeRepository,
        RideReadRepository,
        DeviceTokenRepository {
  String get userId;
  Future<UserSummary?> account();
  Future<bool> companionInstalled();
  Future<Map<String, ProfileStats>> profiles(Set<String> ids) async {
    final rows = await Future.wait(ids.map(profile));
    return {for (final value in rows) value.user.id: value};
  }

  Future<RideFeed> rideFeed() async {
    final rows = await rides();
    return (rides: rows, profiles: <String, ProfileStats>{});
  }

  Future<bool> notificationsInstalled() async => false;
  Future<NotificationPreferences> notificationPreferences() async =>
      const NotificationPreferences();
  Future<void> setNotificationPreferences(
    NotificationPreferences value,
  ) async => throw const FeatureFailure('채팅·운행 알림 연결을 준비 중이에요.');
  Future<AppNotice?> notice(String id, String source) async => (await notices())
      .where((n) => n.id == id && n.source == source)
      .firstOrNull;
  Future<void> readNotice(AppNotice notice) => markNoticeRead(notice.id);
  Future<NotificationInboxState> notificationInboxState() async =>
      const NotificationInboxState();
  Future<NotificationInboxState> dismissNotice(
    String id,
    String source, {
    String? ratingRideId,
  }) async => throw const FeatureFailure('알림 삭제 기능을 준비 중이에요.');
  Future<NotificationInboxState> clearNotices(DateTime through) async =>
      throw const FeatureFailure('알림 삭제 기능을 준비 중이에요.');

  Future<FeatureSnapshot> load() async {
    UserSummary? user;
    String? accountError;
    var feed = (rides: <RideRecord>[], profiles: <String, ProfileStats>{});
    String? rideError;
    var status = CompanionStatus.error;
    String? moduleError;
    ProfileStats? ownProfile;
    List<RatingTask> tasks = [];
    List<Keyword> keywordRows = [];
    bool alertsEnabled = false;
    List<AppNotice> noticeRows = [];
    var inboxState = const NotificationInboxState();
    List<UserSummary> blockRows = [];
    final featureErrors = <CompanionFeature, String>{};
    Map<String, ProfileStats> hostStats = {};
    var installed = false;
    var preferences = const NotificationPreferences();
    String message(Object error) =>
        error is FeatureFailure ? error.message : '연결 상태를 확인하고 다시 시도해 주세요.';
    try {
      installed = await notificationsInstalled().timeout(
        const Duration(seconds: 20),
      );
    } catch (e) {
      featureErrors[CompanionFeature.notifications] = message(e);
    }
    // One module failure must not discard another module's real results.
    await Future.wait([
      (() async {
        try {
          user = await account().timeout(const Duration(seconds: 20));
        } catch (e) {
          accountError = message(e);
        }
      })(),
      (() async {
        try {
          feed = await rideFeed().timeout(const Duration(seconds: 20));
        } catch (e) {
          rideError = message(e);
        }
      })(),
      (() async {
        try {
          if (!await companionInstalled().timeout(
            const Duration(seconds: 20),
          )) {
            status = CompanionStatus.missing;
            return;
          }
          status = CompanionStatus.ready;
        } catch (e) {
          moduleError = message(e);
        }
      })(),
    ]);
    Future<void> readFeature(
      CompanionFeature feature,
      Future<void> Function() read,
    ) async {
      try {
        await read().timeout(const Duration(seconds: 20));
      } catch (e) {
        featureErrors[feature] = message(e);
      }
    }

    if (status == CompanionStatus.ready) {
      await Future.wait([
        readFeature(CompanionFeature.profile, () async {
          final data = await Future.wait<Object>([
            profile(userId),
            ratingTasks(),
            profiles(feed.rides.map((r) => r.host.id).toSet()),
          ]);
          ownProfile = data[0] as ProfileStats;
          tasks = data[1] as List<RatingTask>;
          hostStats = data[2] as Map<String, ProfileStats>;
        }),
        readFeature(CompanionFeature.keywords, () async {
          final data = await Future.wait<Object>([
            keywords(),
            keywordAlertsEnabled(),
          ]);
          keywordRows = data[0] as List<Keyword>;
          alertsEnabled = data[1] as bool;
        }),
        readFeature(
          installed
              ? CompanionFeature.notifications
              : CompanionFeature.keywords,
          () async {
            noticeRows = await notices();
            inboxState = await notificationInboxState();
            if (installed) preferences = await notificationPreferences();
          },
        ),
        readFeature(CompanionFeature.blocking, () async {
          blockRows = await blockedUsers();
        }),
      ]);
    }
    return FeatureSnapshot(
      account: user,
      accountError: accountError,
      profile: ownProfile,
      keywords: keywordRows,
      keywordAlertsEnabled: alertsEnabled,
      blockedUsers: blockRows,
      rides: feed.rides,
      rideError: rideError,
      companionStatus: status,
      companionError: moduleError,
      featureErrors: Map.unmodifiable(featureErrors),
      ratingTasks: tasks,
      notices: noticeRows,
      hostStats: hostStats,
      notificationsInstalled: installed,
      notificationPreferences: preferences,
      inboxState: inboxState,
    );
  }
}
