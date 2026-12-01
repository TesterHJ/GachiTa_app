import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/app_config.dart';
import 'core/push_service.dart';
import 'core/session_gate.dart';
import 'core/team_features.dart';
import 'features/auth/signup_flow.dart';
import 'features/ride_create/ride_create_repository.dart';
import 'features/companion/controller.dart';
import 'features/companion/models.dart';
import 'features/companion/profile_photo_editor.dart';
import 'features/companion/repositories.dart';
import 'features/companion/screens.dart';
import 'features/ride_flow/ride_flow_feature.dart';
import 'ui/gachita_theme.dart';
import 'ui/ride_pages.dart';
import 'ui/rating_pages.dart';
import 'ui/support_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('ko', null);

  if (!AppConfig.isLive ||
      AppConfig.supabaseUrl.isEmpty ||
      AppConfig.supabaseKey.isEmpty) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('Supabase 연결 설정이 필요합니다. README의 적용 가이드를 확인하세요.'),
            ),
          ),
        ),
      ),
    );
    return;
  }
  try {
    await Supabase.initialize(
      url: AppConfig.supabaseUrl,
      publishableKey: AppConfig.supabaseKey,
    );
    // 팀 기능 연결: F-04 참여 신청·승인, F-05 그룹 채팅, F-06 출발·도착 확인 (원교).
    // 다른 기능은 attachRideFlow(client, TeamFeatureBindings(...))의 두 번째 인자로 이어 붙입니다.
    // F-01 회원가입 · 로그인 (종혁): 로그아웃 상태에서 학교 메일 가입 화면을 보여 준다.
    // F-02 동행팟 등록 (종혁): 팟 만들기 화면의 "팟 올리기".
    final teamFeatures = attachRideFlow(
      Supabase.instance.client,
      TeamFeatureBindings(
        authenticationBuilder: _signupScreen,
        onCreateRide: RideCreateRepository(Supabase.instance.client).create,
      ),
    );
    runApp(
      SessionGate(
        authenticationBuilder: teamFeatures.authenticationBuilder,
        builder: (repository) =>
            GachiTaApp(repository: repository, teamFeatures: teamFeatures),
      ),
    );
  } catch (_) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('연결을 준비하지 못했어요. 설정과 네트워크를 확인해 주세요.')),
        ),
      ),
    );
  }
}

// F-01 가입 시작 화면 (TeamFeatureBindings 가 const 라서 최상위 함수로 넘긴다)
Widget _signupScreen(BuildContext context) => const SignupFlow();

// 화면 종류 정의
enum _Page {
  home,
  trips,
  notices,
  my,
  detail,
  ratingTasks,
  rating,
  keywords,
  blocks,
  settings,
  applicants,
  create,
  chat,
  account,
  support,
}

class GachiTaApp extends StatefulWidget {
  const GachiTaApp({
    super.key,
    required this.repository,
    this.onRequestJoin,
    this.teamFeatures = const TeamFeatureBindings(),
  });
  final CompanionRepository repository;
  final Future<void> Function(String rideId)? onRequestJoin;
  final TeamFeatureBindings teamFeatures;
  @override
  State<GachiTaApp> createState() => _GachiTaAppState();
}

class _GachiTaAppState extends State<GachiTaApp> with WidgetsBindingObserver {
  late final CompanionController _controller;
  late final PushService _push;
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  _Page _page = _Page.home;
  final List<_Page> _history = [];
  int _tab = 0;
  String? _rideId;
  bool _joining = false;
  bool _pushStarting = false;
  bool _teamBusy = false;
  bool _openingNotice = false;
  RideRecord? _linkedRide;
  String? _ratingRideId;
  Timer? _inboxTimer;
  int _seenRideFeedVersion = 0;
  BuildContext? _chatContext;
  String? _displayedChatRideId;
  DateTime? _displayedChatThrough;
  bool _readingChatNotices = false;
  final _readChatNoticeIds = <String>{};
  Future<void> Function(String rideId)? get _joinHandler =>
      widget.onRequestJoin ?? widget.teamFeatures.onRequestJoin;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _inboxTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_controller.refreshInbox());
      }
    });
    _controller = CompanionController(widget.repository);
    _push = PushService(
      widget.repository,
      onInboxChanged: _controller.refreshInbox,
      isViewingChat: _isViewingChat,
      onOpenRide: _openRideId,
      onOpenNotice: _openNoticeId,
      onForegroundNotice: (title, body, id, source) {
        _messenger.currentState?.showSnackBar(
          SnackBar(
            content: Text('$title\n$body'),
            action: SnackBarAction(
              label: '보기',
              onPressed: () {
                if (id == null) {
                  _goTab(2);
                } else {
                  unawaited(_openNoticeId(id, source));
                }
              },
            ),
          ),
        );
      },
    );
    _controller.addListener(_changed);
    unawaited(_initialize());
  }

  bool _isViewingChat(String rideId) =>
      mounted && _page == _Page.chat && _rideId == rideId &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      _chatContext?.mounted == true &&
      ModalRoute.of(_chatContext!)?.isCurrent == true;

  void _chatMessagesDisplayed(String rideId, DateTime through) {
    if (!_isViewingChat(rideId)) return;
    if (_displayedChatRideId != rideId || _displayedChatThrough == null ||
        through.isAfter(_displayedChatThrough!)) {
      _displayedChatRideId = rideId;
      _displayedChatThrough = through;
    }
    unawaited(_readDisplayedChatNotices());
  }

  Future<void> _readDisplayedChatNotices() async {
    final rideId = _displayedChatRideId;
    final through = _displayedChatThrough;
    if (_readingChatNotices || rideId == null || through == null ||
        !_isViewingChat(rideId)) {
      return;
    }
    // Message and its notification share the server transaction timestamp.
    // Only acknowledge notices through messages actually rendered in this chat.
    final notices = _controller.snapshot?.notices.where((n) =>
      n.source == 'ride' && n.eventType == 'chat_message' &&
      n.rideId == rideId && n.readAt == null &&
      !n.createdAt.isAfter(through) && !_readChatNoticeIds.contains(n.id),
    ).toList() ?? <AppNotice>[];
    if (notices.isEmpty) return;
    _readingChatNotices = true;
    var changed = false;
    try {
      for (final notice in notices) {
        if (!_isViewingChat(rideId)) break;
        try {
          await _controller.repository.readNotice(notice).timeout(const Duration(seconds: 20));
          _readChatNoticeIds.add(notice.id);
          changed = true;
        } catch (_) {
          // A later inbox refresh retries a failed acknowledgement.
        }
      }
      if (mounted && changed) await _controller.refreshInbox();
    } finally {
      _readingChatNotices = false;
    }
    if (mounted && changed) unawaited(_readDisplayedChatNotices());
  }

  Future<void> _initialize() async {
    await _controller.refresh();
    if (!mounted || !_controller.companionReady) return;
    try {
      final recovered = await GalleryProfilePhotoSource().recover();
      if (recovered != null && mounted && _controller.companionReady) {
        await showProfilePhotoEditor(
          _navigator.currentContext!,
          _controller,
          recoveredBytes: recovered,
        );
      }
    } catch (_) {
      if (mounted) _message('선택했던 사진을 복구하지 못했어요. MY에서 다시 선택해 주세요.');
    }
  }

  void _changed() {
    if (!mounted) return;
    if (_seenRideFeedVersion != _controller.rideFeedVersion) {
      _seenRideFeedVersion = _controller.rideFeedVersion;
      final current = _controller.snapshot?.rides.where((r) => r.id == _rideId).firstOrNull;
      if (_page == _Page.chat && current != null) {
        _linkedRide = current;
      } else if (_page != _Page.chat && current?.id == _linkedRide?.id) {
        _linkedRide = null;
      }
    }
    _push.moduleReady = _controller.featureReady(CompanionFeature.keywords) || _controller.featureReady(CompanionFeature.notifications);
    if (_push.moduleReady && !_pushStarting) unawaited(_startPush());
    setState(() {});
    unawaited(_readDisplayedChatNotices());
  }

  Future<void> _startPush() async {
    _pushStarting = true;
    try {
      await _push.start();
    } catch (_) {
      if (mounted) _message('기기 푸시 등록을 완료하지 못했어요. 알림 설정에서 다시 시도해 주세요.');
    } finally {
      _pushStarting = false;
    }
  }

  void _message(String value) => _messenger.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(value)));

  void _go(_Page page) {
    // F-09 inbox refresh must keep the selected conversation visible on failure.
    if (page == _Page.chat) _linkedRide = _selectedRide;
    setState(() {
      _history.add(_page);
      _page = page;
    });
  }

  void _back() => setState(() {
    _page = _history.isEmpty ? _Page.home : _history.removeLast();
    final rootIndex = [
      _Page.home,
      _Page.trips,
      _Page.notices,
      _Page.my,
    ].indexOf(_page);
    if (rootIndex >= 0) _tab = rootIndex;
  });

  void _goTab(int index) {
    setState(() {
      _tab = index;
      _history.clear();
      _page = [_Page.home, _Page.trips, _Page.notices, _Page.my][index];
    });
    unawaited(_controller.refresh());
  }

  bool get _isRootPage =>
      [_Page.home, _Page.trips, _Page.notices, _Page.my].contains(_page);

  void _openRide(RideRecord ride) {
    _linkedRide = ride;
    _rideId = ride.id;
    _go(_Page.detail);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_controller.refreshInbox());
  }

  Future<void> _openRideId(String id) async {
    try {
      final ride = await _controller.repository
          .ride(id)
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (ride == null) {
        _message('이 팟은 삭제되었거나 더 이상 볼 수 없어요.');
        return;
      }
      _linkedRide = ride;
      _openRide(ride);
    } catch (_) {
      if (mounted) _message('팟 정보를 불러오지 못했어요. 다시 시도해 주세요.');
    }
  }

  Future<void> _openNoticeId(String id, String source) async {
    try {
      final notice = await _controller.repository
          .notice(id, source)
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (notice == null) {
        _goTab(2);
        _message('이 알림은 삭제되었거나 더 이상 볼 수 없어요.');
        return;
      }
      await _openNotice(notice);
    } catch (_) {
      if (mounted) _message('알림 정보를 불러오지 못했어요. 다시 시도해 주세요.');
    }
  }

  Future<void> _openNotice(AppNotice notice) async {
    if (_openingNotice) return;
    _openingNotice = true;
    try {
      await _controller.repository
          .readNotice(notice)
          .timeout(const Duration(seconds: 20));
      if (notice.target == NoticeTarget.rating) {
        await _controller.refresh(); // F-07 needs the newly completed rating task.
      } else {
        await _controller.refreshInbox();
      }
      if (!mounted) return;
      if (notice.expired(DateTime.now()) ||
          notice.target == NoticeTarget.inbox) {
        _goTab(2);
        _message(
          notice.expired(DateTime.now()) ? '이 알림의 확인 기간이 지났어요.' : notice.body,
        );
        return;
      }
      final ride = await _controller.repository
          .ride(notice.rideId)
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (ride == null) {
        _goTab(2);
        _message('이 팟은 삭제되었거나 더 이상 볼 수 없어요.');
        return;
      }
      final member =
          ride.host.id == _controller.repository.userId ||
          ride.participants.any((m) => m.user.id == _controller.repository.userId);
      _linkedRide = ride;
      _rideId = ride.id;
      switch (notice.target) {
        case NoticeTarget.applicants:
          if (ride.host.id != _controller.repository.userId) {
            _message('방장만 신청자 목록을 볼 수 있어요.');
            return;
          }
          _go(_Page.applicants);
        case NoticeTarget.chat:
          if (!member ||
              DateTime.now().toUtc().isAfter(
                ride.departureAt.add(const Duration(hours: 12)),
              )) {
            _goTab(2);
            _message('이 채팅방에는 더 이상 입장할 수 없어요.');
            return;
          }
          _go(_Page.chat);
        case NoticeTarget.rating:
          _openRatings(ride.id);
        case NoticeTarget.detail:
          _go(_Page.detail);
        case NoticeTarget.inbox:
          _goTab(2);
      }
    } catch (_) {
      if (mounted) _message('알림을 처리하지 못했어요. 다시 시도해 주세요.');
    } finally {
      _openingNotice = false;
    }
  }

  void _openRatings([String? rideId]) {
    final page = rideId == null ? _Page.ratingTasks : _Page.rating;
    if (_page == page) {
      setState(() => _ratingRideId = rideId);
      return;
    }
    _ratingRideId = rideId;
    _go(page);
  }

  void _ratingSubmitted() => setState(() {
    _ratingRideId = null;
    while (_history.isNotEmpty &&
        (_history.last == _Page.ratingTasks || _history.last == _Page.rating)) {
      _history.removeLast();
    }
    _page = _Page.ratingTasks;
  });

  Future<void> _requestJoin(RideRecord ride) async {
    final request = _joinHandler;
    if (request == null || _joining) return;
    setState(() => _joining = true);
    try {
      final status = _controller.snapshot?.companionStatus;
      if (status == null || status == CompanionStatus.error) {
        throw FeatureFailure(_controller.companionMessage);
      }
      if (status == CompanionStatus.ready) {
        if (!_controller.featureReady(CompanionFeature.blocking)) {
          throw FeatureFailure(
            _controller.featureMessage(CompanionFeature.blocking),
          );
        }
        final blocked = await widget.repository
            .blockedParticipants(ride.id)
            .timeout(const Duration(seconds: 20));
        if (!mounted) return;
        if (blocked.isNotEmpty) {
          final proceed = await showDialog<bool>(
            context: _navigator.currentContext!,
            builder: (context) => AlertDialog(
              title: const Text('차단한 사용자가 참여 중인 팟이에요'),
              content: const Text('그래도 신청할까요?'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('취소'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('신청하기'),
                ),
              ],
            ),
          );
          if (proceed != true) return;
        }
      }
      await request(ride.id).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      _message('참여 신청을 보냈어요.');
      await _controller.refresh();
    } catch (e) {
      if (mounted) {
        _message(
          e is FeatureFailure ? e.message : '신청 결과를 확인하지 못했어요. 최신 상태를 확인해 주세요.',
        );
      }
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  Future<void> _logout() async {
    try {
      await _push.disconnect().timeout(const Duration(seconds: 20));
    } catch (_) {
      _push.dispose();
    }
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (_) {
      if (mounted) _message('로그아웃을 완료하지 못했어요. 다시 시도해 주세요.');
    }
  }

  Widget _feed({required bool mine}) => mine
      ? GachiTaTripsPage(
    controller: _controller,
    userId: widget.repository.userId,
    onOpenRide: _openRide,
  )
      : GachiTaHomePage(
    controller: _controller,
    onOpenRide: _openRide,
    onNotifications: () => _goTab(2),
    onKeywords: () => _go(_Page.keywords),
    onCreate: () => _go(_Page.create),
    onSearchNearby: widget.teamFeatures.onSearchNearby,
  );

  RideRecord? get _selectedRide =>
      (_linkedRide?.id == _rideId ? _linkedRide : null) ??
      _controller.snapshot?.rides.where((ride) => ride.id == _rideId).firstOrNull;

  Widget _unavailableRide([String? message]) => Column(
    children: [
      RidePageHeader(title: '팟', onBack: _back),
      Expanded(
        child: Center(
          child: RideEmptyState(
            message:
            message ?? _controller.snapshot?.rideError ??
                _controller.error ??
                (_controller.loading
                    ? '팟 정보를 불러오는 중이에요.'
                    : '이 팟은 삭제되었거나 더 이상 볼 수 없어요.'),
            action: TextButton(
              onPressed: _controller.loading ? null : _controller.refresh,
              child: const Text('다시 불러오기'),
            ),
          ),
        ),
      ),
    ],
  );

  Widget _detail() {
    final ride = _selectedRide;
    if (ride == null) return _unavailableRide();
    return GachiTaRideDetailPage(
      controller: _controller,
      ride: ride,
      userId: widget.repository.userId,
      onBack: _back,
      onChat: () => _go(_Page.chat),
      joining: _joining,
      joinUnavailable: _joinHandler == null,
      onRequestJoin:
      _joinHandler == null ||
          _joining ||
          _controller.loading ||
          _controller.busy
          ? null
          : () => _requestJoin(ride),
      onApplicants: ride.host.id == widget.repository.userId
          ? () => _go(_Page.applicants)
          : null,
    );
  }

  TeamRideContext _teamContext(RideRecord ride) => TeamRideContext(
    ride: ride,
    userId: widget.repository.userId,
    onBack: _back,
    onRefresh: _controller.refresh,
    profileController: _controller,
    onChatMessagesDisplayed: (through) => _chatMessagesDisplayed(ride.id, through),
  );

  Future<void> _createRide(RideDraft draft) async {
    final create = widget.teamFeatures.onCreateRide;
    if (create == null || _teamBusy) return;
    setState(() => _teamBusy = true);
    try {
      final id = await create(draft).timeout(const Duration(seconds: 20));
      if (id.trim().isEmpty) {
        throw const FeatureFailure(
          '등록 결과의 팟 ID를 확인하지 못했어요. 다시 등록하기 전에 목록을 확인해 주세요.',
        );
      }
      await _controller.refresh();
      if (!mounted) return;
      setState(() {
        _rideId = id;
        _page = _Page.detail;
      });
      _message('팟을 등록했어요.');
    } finally {
      if (mounted) setState(() => _teamBusy = false);
    }
  }

  Future<void> _runTeamAction(
      Future<void> Function(String)? action,
      String rideId,
      ) async {
    if (action == null || _teamBusy) return;
    setState(() => _teamBusy = true);
    try {
      await action(rideId).timeout(const Duration(seconds: 20));
      await _controller.refresh();
    } catch (error) {
      if (mounted) {
        _message(
          error is FeatureFailure
              ? error.message
              : '처리 결과를 확인하지 못했어요. 다시 요청하기 전에 새로고침해 주세요.',
        );
      }
    } finally {
      if (mounted) setState(() => _teamBusy = false);
    }
  }

  Widget _chat() {
    final ride = _selectedRide;
    if (ride == null) return _unavailableRide();
    // F-09 terminal notices remain authoritative even when the cached ride
    // feed is retained after a failed refresh. Transient read errors alone
    // must not close a valid conversation.
    final revokedByNotice = _controller.snapshot?.notices.any((notice) =>
      notice.source == 'ride' && notice.rideId == ride.id &&
      (notice.eventType == 'member_kicked' || notice.eventType == 'ride_cancelled'),
    ) ?? false;
    if (revokedByNotice) {
      return _unavailableRide('참여가 종료되어 이 채팅방을 이용할 수 없어요.');
    }
    final canEnter =
        ride.host.id == widget.repository.userId ||
            ride.members.any(
                  (member) =>
              member.user.id == widget.repository.userId &&
                  member.status == 'approved',
            );
    if (!canEnter) return _unavailableRide();
    final builder = widget.teamFeatures.chatBuilder;
    if (builder != null) {
      return Builder(
        builder: (context) {
          _chatContext = context;
          return builder(context, _teamContext(ride));
        },
      );
    }
    return GachiTaChatShell(
      controller: _controller,
      ride: ride,
      userId: widget.repository.userId,
      onBack: _back,
      busy: _teamBusy,
      onBoarding: widget.teamFeatures.onConfirmBoarding == null
          ? null
          : () =>
          _runTeamAction(widget.teamFeatures.onConfirmBoarding, ride.id),
      onArrival: widget.teamFeatures.onConfirmArrival == null
          ? null
          : () => _runTeamAction(widget.teamFeatures.onConfirmArrival, ride.id),
    );
  }

  Widget _applicants() {
    final ride = _selectedRide;
    if (ride == null) return _unavailableRide();
    final builder = widget.teamFeatures.applicantsBuilder;
    if (builder != null) {
      return Builder(
        builder: (context) => builder(context, _teamContext(ride)),
      );
    }
    return CompanionApplicantsPage(
      controller: _controller,
      rideId: ride.id,
      onBack: _back,
    );
  }

  Widget _account() => Column(
    children: [
      RidePageHeader(title: '계정 관리', onBack: _back),
      Expanded(
        child: widget.teamFeatures.accountBuilder == null
            ? const Center(child: RideEmptyState(message: '계정 관리는 아직 준비 중이에요.'))
            : Builder(builder: widget.teamFeatures.accountBuilder!),
      ),
    ],
  );

  Widget _body() => Stack(
    fit: StackFit.expand,
    children: [
      Offstage(
        offstage: !_isRootPage,
        child: TickerMode(
          enabled: _isRootPage,
          child: IndexedStack(
            index: _tab,
            children: [
              for (final page in [
                _Page.home,
                _Page.trips,
                _Page.notices,
                _Page.my,
              ])
                _pageContent(page),
            ],
          ),
        ),
      ),
      if (!_isRootPage) _pageContent(_page),
    ],
  );

  Widget _pageContent(_Page page) {
    return switch (page) {
      _Page.home => _feed(mine: false),
      _Page.trips => _feed(mine: true),
      _Page.detail => _detail(),
      _Page.notices => GachiTaNoticesPage(
        controller: _controller,
        onOpenRide: _openRideId,
        onOpenNotice: _openNotice,
        onRatings: (rideId) => _openRatings(rideId),
      ),
      _Page.my => GachiTaMyPage(
        controller: _controller,
        onKeywords: () => _go(_Page.keywords),
        onBlocks: () => _go(_Page.blocks),
        onSettings: () => _go(_Page.settings),
        onRatings: () => _openRatings(),
        onLogout: _logout,
        onAccount: () => _go(_Page.account),
        onSupport: () => _go(_Page.support),
      ),
      _Page.ratingTasks => GachiTaRatingTasksPage(
        controller: _controller,
        onBack: _back,
        onOpenRating: (rideId) => _openRatings(rideId),
      ),
      _Page.rating => GachiTaRatingPage(
        key: ValueKey(_ratingRideId),
        controller: _controller,
        onBack: _back,
        rideId: _ratingRideId!,
        onSubmitted: _ratingSubmitted,
      ),
      _Page.keywords => GachiTaKeywordPage(
        controller: _controller,
        onBack: _back,
      ),
      _Page.blocks => GachiTaBlocksPage(controller: _controller, onBack: _back),
      _Page.settings => GachiTaSettingsPage(
        controller: _controller,
        onBack: _back,
        enablePush: _push.enable,
      ),
      _Page.applicants => _applicants(),
      _Page.create => GachiTaCreateRidePage(
        onBack: _back,
        places: (_controller.snapshot?.rides ?? <RideRecord>[])
            .expand((ride) => [ride.from, ride.to])
            .where((place) => place.trim().isNotEmpty)
            .toSet()
            .toList(),
        onSubmit: widget.teamFeatures.onCreateRide == null ? null : _createRide,
      ),
      _Page.chat => _chat(),
      _Page.account => _account(),
      _Page.support => GachiTaSupportPage(onBack: _back),
    };
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: _navigator,
    scaffoldMessengerKey: _messenger,
    debugShowCheckedModeBanner: false,
    title: '같이타(GachiTa)',
    theme: GachiTaTheme.data,
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: const [
      Locale('ko', 'KR'),
      Locale('en', 'US'),
    ],
    locale: const Locale('ko', 'KR'),
    home: PopScope<Object?>(
      canPop: _isRootPage,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        body: SafeArea(child: _body()),
        floatingActionButton: _page == _Page.home
            ? FloatingActionButton.extended(
          onPressed: () => _go(_Page.create),
          backgroundColor: GachiTaTheme.primary,
          foregroundColor: Colors.white,
          icon: const Icon(Icons.add),
          label: const Text('팟 만들기'),
        )
            : null,
        bottomNavigationBar: _isRootPage
            ? NavigationBar(
          selectedIndex: _tab,
          height: 68,
          backgroundColor: Colors.white,
          indicatorColor: GachiTaTheme.primaryLight,
          onDestinationSelected: _goTab,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: '홈',
            ),
            NavigationDestination(
              icon: Icon(Icons.luggage_outlined),
              selectedIcon: Icon(Icons.luggage),
              label: '내 팟',
            ),
            NavigationDestination(
              icon: Icon(Icons.notifications_none),
              selectedIcon: Icon(Icons.notifications),
              label: '알림',
            ),
            NavigationDestination(
              icon: Icon(Icons.person_outline),
              selectedIcon: Icon(Icons.person),
              label: 'MY',
            ),
          ],
        )
            : null,
      ),
    ),
  );

  @override
  void dispose() {
    _inboxTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _push.dispose();
    _controller.removeListener(_changed);
    _controller.dispose();
    super.dispose();
  }
}
