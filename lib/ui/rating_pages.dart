import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../features/companion/controller.dart';
import '../features/companion/models.dart';
import '../features/companion/screens.dart';
import 'gachita_theme.dart';

String _date(DateTime value) =>
    DateFormat('M.d(E) a h:mm', 'ko').format(value.toLocal());

String _remaining(RatingTask task, DateTime now) {
  final duration = task.ride.ratingDeadline!.difference(now);
  if (duration <= Duration.zero) return '평가 기간 종료';
  final minutes = (duration.inMilliseconds / 60000).ceil();
  if (minutes >= 1440) {
    return '${minutes ~/ 1440}일 ${minutes % 1440 ~/ 60}시간 남음';
  }
  if (minutes >= 60) return '${minutes ~/ 60}시간 ${minutes % 60}분 남음';
  return '$minutes분 남음';
}

class GachiTaRatingTasksPage extends StatelessWidget {
  const GachiTaRatingTasksPage({
    super.key,
    required this.controller,
    required this.onBack,
    required this.onOpenRating,
    this.clock,
  });

  final CompanionController controller;
  final VoidCallback onBack;
  final ValueChanged<String> onOpenRating;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) => _RatingView(
    controller: controller,
    title: '평가할 팟',
    onBack: onBack,
    clock: clock,
    builder: (context, now) {
      final tasks = pendingRatingTasks(controller.snapshot!.ratingTasks, now);
      return RefreshIndicator(
        onRefresh: controller.refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: tasks.isEmpty
              ? const [
                  _RatingEmpty(
                    icon: Icons.check_circle_outline,
                    title: '지금은 평가할 팟이 없어요',
                    message: '새로운 동행을 마치면 이곳에서 평가할 수 있어요.',
                  ),
                ]
              : [
                  Text(
                    '아직 남은 평가가 있는 팟 ${tasks.length}개예요',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '운행 종료 후 3일 안에 평가할 수 있어요.',
                    style: TextStyle(color: GachiTaTheme.muted, fontSize: 12),
                  ),
                  const SizedBox(height: 20),
                  for (final task in tasks)
                    _RatingTaskCard(
                      task: task,
                      now: now,
                      controller: controller,
                      onTap: controller.busy || controller.loading
                          ? null
                          : () => onOpenRating(task.ride.id),
                    ),
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      '모두 평가했거나 기한이 지난 팟은 목록에서 사라져요.',
                      style: TextStyle(color: GachiTaTheme.muted, fontSize: 11),
                    ),
                  ),
                ],
        ),
      );
    },
  );
}

class GachiTaRatingPage extends StatefulWidget {
  const GachiTaRatingPage({
    super.key,
    required this.controller,
    required this.rideId,
    required this.onBack,
    required this.onSubmitted,
    this.clock,
  });

  final CompanionController controller;
  final String rideId;
  final VoidCallback onBack;
  final VoidCallback onSubmitted;
  final DateTime Function()? clock;

  @override
  State<GachiTaRatingPage> createState() => _GachiTaRatingPageState();
}

class _GachiTaRatingPageState extends State<GachiTaRatingPage> {
  final _scores = <String, int>{};
  final _blocks = <String>{};
  String? _expandedUserId;
  bool _pickedInitialExpansion = false;
  bool _submitting = false;
  DateTime get _now => widget.clock?.call() ?? DateTime.now();

  Future<void> _submit(RatingTask task) async {
    final c = widget.controller;
    if (_submitting || c.busy || c.loading || !task.availableAt(_now)) return;
    final users = task.pending.where((u) => _scores.containsKey(u.id)).toList();
    if (users.isEmpty) return;
    final inputs = [
      for (final user in users)
        RatingInput(
          targetId: user.id,
          halfUnits: _scores[user.id]!,
          block:
              c.featureReady(CompanionFeature.blocking) &&
              _blocks.contains(user.id) &&
              !(c.snapshot?.blockedIds.contains(user.id) ?? false),
        ),
    ];
    setState(() => _submitting = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${users.length}명에게 평가를 보낼까요?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('보낸 별점은 수정할 수 없어요.'),
                const SizedBox(height: 16),
                for (var i = 0; i < users.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${users[i].name}${inputs[i].block ? ' · 차단' : ''}',
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          '${(inputs[i].halfUnits / 2).toStringAsFixed(1)}점',
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('돌아가기'),
            ),
            FilledButton(
              key: const ValueKey('confirm-rating-submit'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('보내기'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      final current = c.snapshot?.ratingTasks
          .where((t) => t.ride.id == widget.rideId)
          .firstOrNull;
      if (current == null || !current.ride.ratingOpen(_now)) {
        _message('평가 기간이 끝났거나 평가할 수 없는 팟이에요.');
        return;
      }
      final pendingIds = current.pending.map((u) => u.id).toSet();
      if (inputs.any((input) => !pendingIds.contains(input.targetId))) {
        _message('평가 대상 정보가 바뀌었어요. 다시 확인해 주세요.');
        return;
      }
      final saved = await c.submitRatings(widget.rideId, inputs);
      if (!mounted || !saved) return;
      _message('${inputs.length}명에게 평가를 보냈어요.');
      widget.onSubmitted();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _message(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  @override
  Widget build(BuildContext context) => _RatingView(
    controller: widget.controller,
    title: '동승자 평가',
    onBack: widget.onBack,
    clock: widget.clock,
    builder: (context, now) {
      final c = widget.controller;
      final task = c.snapshot!.ratingTasks
          .where((t) => t.ride.id == widget.rideId)
          .firstOrNull;
      if (task == null) {
        return _RatingEmpty(
          icon: Icons.info_outline,
          title: '평가할 팟을 찾을 수 없어요',
          message: '팟 정보를 다시 불러와 주세요.',
          action: TextButton(
            onPressed: c.loading ? null : c.refresh,
            child: const Text('다시 불러오기'),
          ),
        );
      }
      if (!task.ride.ratingOpen(now)) {
        return _RatingEmpty(
          icon: Icons.schedule,
          title: '평가 기간이 끝났어요',
          message: '운행 종료 후 3일이 지나 더 이상 평가를 보낼 수 없어요.',
          action: TextButton(
            onPressed: widget.onBack,
            child: const Text('돌아가기'),
          ),
        );
      }
      final users = task.pending;
      final previous = task.targets
          .where((u) => task.submittedUserIds.contains(u.id))
          .toList();
      if (users.isEmpty) {
        return _RatingEmpty(
          icon: Icons.check_circle_outline,
          title: task.targets.isEmpty
              ? '함께 탑승한 평가 대상이 없어요'
              : '이 팟의 평가를 모두 마쳤어요',
          action: TextButton(
            onPressed: widget.onBack,
            child: const Text('돌아가기'),
          ),
        );
      }
      if (!_pickedInitialExpansion) {
        _expandedUserId = users.first.id;
        _pickedInitialExpansion = true;
      }
      final enabled = !_submitting && !c.busy && !c.loading;
      final selected = users.where((u) => _scores.containsKey(u.id)).length;
      return Column(
        children: [
          Expanded(
            child: RefreshIndicator(
              onRefresh: c.refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                children: [
                  Card(
                    margin: const EdgeInsets.only(bottom: 20),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_date(task.ride.departureAt)} 출발',
                            style: _secondary,
                          ),
                          const SizedBox(height: 7),
                          _Route(task: task),
                          const SizedBox(height: 10),
                          _DeadlineBadge(task: task, now: now),
                          const SizedBox(height: 7),
                          Text(
                            '${_date(task.ride.ratingDeadline!)} 마감',
                            style: _secondary,
                          ),
                          const SizedBox(height: 13),
                          _RatingProgress(task: task),
                        ],
                      ),
                    ),
                  ),
                  const Text(
                    '함께 탄 사람들은 어땠나요?',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  const Text('평가하고 싶은 사람의 별점을 선택해 주세요.', style: _secondary),
                  const SizedBox(height: 14),
                  for (final user in users)
                    _RatingPersonCard(
                      user: user,
                      controller: c,
                      score: _scores[user.id],
                      expanded: _expandedUserId == user.id,
                      blocked: _blocks.contains(user.id),
                      alreadyBlocked: c.snapshot!.blockedIds.contains(user.id),
                      enabled: enabled,
                      onToggle: () => setState(() {
                        _expandedUserId = _expandedUserId == user.id
                            ? null
                            : user.id;
                      }),
                      onScore: (halfUnits) => setState(() {
                        if (halfUnits == null) {
                          _scores.remove(user.id);
                          _blocks.remove(user.id);
                        } else {
                          _scores[user.id] = halfUnits;
                        }
                      }),
                      onBlock: (value) => setState(() {
                        if (value) {
                          _blocks.add(user.id);
                        } else {
                          _blocks.remove(user.id);
                        }
                      }),
                    ),
                  if (previous.isNotEmpty)
                    ExpansionTile(
                      key: ValueKey('completed-${task.ride.id}'),
                      tilePadding: EdgeInsets.zero,
                      title: Text(
                        '평가 완료 ${previous.length}명',
                        style: _secondary,
                      ),
                      children: [
                        for (final user in previous)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: ProfileAvatar(
                              controller: c,
                              user: user,
                              radius: 16,
                            ),
                            title: Text(user.name),
                            trailing: const Text('평가 완료', style: _secondary),
                            onTap: () =>
                                showCompanionProfile(context, c, user.id),
                          ),
                      ],
                    ),
                  const SizedBox(height: 12),
                  const Text(
                    '한 사람에게 한 번만 보낼 수 있어요.\n프로필 수치는 하루에 한 번 갱신돼요.',
                    style: _secondary,
                  ),
                ],
              ),
            ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(20, 10, 20, 14),
            child: Column(
              children: [
                Text(
                  selected == 0
                      ? '별점을 선택한 사람만 한 번에 보낼 수 있어요.'
                      : '$selected명 선택 · 선택하지 않은 사람은 나중에 평가할 수 있어요.',
                  textAlign: TextAlign.center,
                  style: _secondary,
                ),
                const SizedBox(height: 9),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('submit-ratings'),
                    onPressed: enabled && selected > 0
                        ? () => _submit(task)
                        : null,
                    child: Text(
                      _submitting
                          ? '처리 중이에요'
                          : selected > 0
                          ? '$selected명 평가 보내기'
                          : '별점을 선택해 주세요',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

const _secondary = TextStyle(color: GachiTaTheme.muted, fontSize: 12);

class _RatingPersonCard extends StatelessWidget {
  const _RatingPersonCard({
    required this.user,
    required this.controller,
    required this.score,
    required this.expanded,
    required this.blocked,
    required this.alreadyBlocked,
    required this.enabled,
    required this.onToggle,
    required this.onScore,
    required this.onBlock,
  });
  final UserSummary user;
  final CompanionController controller;
  final int? score;
  final bool expanded, blocked, alreadyBlocked, enabled;
  final VoidCallback onToggle;
  final ValueChanged<int?> onScore;
  final ValueChanged<bool> onBlock;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: ProfileIdentity(
                  controller: controller,
                  user: user,
                  radius: 18,
                ),
              ),
              TextButton(
                key: ValueKey('rating-toggle-${user.id}'),
                onPressed: enabled ? onToggle : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      score == null
                          ? '평가하기'
                          : '${(score! / 2).toStringAsFixed(1)}점',
                    ),
                    const SizedBox(width: 5),
                    Icon(
                      expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 18,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (expanded) ...[
            const SizedBox(height: 9),
            Row(
              children: [
                const Expanded(child: Text('0.5점 단위로 선택', style: _secondary)),
                DropdownButton<int>(
                  key: ValueKey('rating-score-${user.id}'),
                  value: score ?? 0,
                  items: [
                    const DropdownMenuItem(value: 0, child: Text('선택 안 함')),
                    for (var units = 1; units <= 10; units++)
                      DropdownMenuItem(
                        value: units,
                        child: Text('${(units / 2).toStringAsFixed(1)}점'),
                      ),
                  ],
                  onChanged: enabled
                      ? (value) => onScore(value == 0 ? null : value)
                      : null,
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (var index = 0; index < 5; index++)
                  Semantics(
                    label: '${index + 1}점',
                    button: true,
                    enabled: enabled,
                    onTap: enabled ? () => onScore((index + 1) * 2) : null,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: enabled
                          ? (details) => onScore(
                              index * 2 +
                                  (details.localPosition.dx < 22 ? 1 : 2),
                            )
                          : null,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Icon(
                          (score ?? 0) >= (index + 1) * 2
                              ? Icons.star_rounded
                              : (score ?? 0) == index * 2 + 1
                              ? Icons.star_half_rounded
                              : Icons.star_outline_rounded,
                          color: GachiTaTheme.taxi,
                          size: 32,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const Divider(height: 20),
            CheckboxListTile(
              key: ValueKey('rating-block-${user.id}'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(
                alreadyBlocked ? '차단 중인 사용자' : '이 사용자 차단하기',
                style: _secondary,
              ),
              value: alreadyBlocked || blocked,
              onChanged:
                  enabled &&
                      score != null &&
                      !alreadyBlocked &&
                      controller.featureReady(CompanionFeature.blocking)
                  ? (value) => onBlock(value ?? false)
                  : null,
            ),
          ],
        ],
      ),
    ),
  );
}

class _Route extends StatelessWidget {
  const _Route({required this.task});
  final RatingTask task;
  @override
  Widget build(BuildContext context) => Text(
    '${task.ride.from} → ${task.ride.to}',
    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
  );
}

class _DeadlineBadge extends StatelessWidget {
  const _DeadlineBadge({required this.task, required this.now});
  final RatingTask task;
  final DateTime now;
  @override
  Widget build(BuildContext context) {
    final urgent =
        task.ride.ratingDeadline!.difference(now) < const Duration(days: 1);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: urgent ? const Color(0xFFFFF4E2) : GachiTaTheme.primaryLight,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        _remaining(task, now),
        style: TextStyle(
          color: urgent ? const Color(0xFF9E5A00) : GachiTaTheme.primary,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _RatingProgress extends StatelessWidget {
  const _RatingProgress({required this.task});
  final RatingTask task;
  @override
  Widget build(BuildContext context) {
    final completed = task.targets.length - task.pending.length;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '$completed / ${task.targets.length}명 평가 완료',
                style: _secondary,
              ),
            ),
            Text(
              '${task.pending.length}명 남음',
              style: const TextStyle(color: GachiTaTheme.primary, fontSize: 12),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Semantics(
          label: '${task.targets.length}명 중 $completed명 평가 완료',
          child: Row(
            children: [
              for (var i = 0; i < task.targets.length; i++)
                Expanded(
                  child: Container(
                    height: 4,
                    margin: EdgeInsets.only(left: i == 0 ? 0 : 4),
                    decoration: BoxDecoration(
                      color: i < completed
                          ? GachiTaTheme.primary
                          : GachiTaTheme.line,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RatingTaskCard extends StatelessWidget {
  const _RatingTaskCard({
    required this.task,
    required this.now,
    required this.controller,
    required this.onTap,
  });
  final RatingTask task;
  final DateTime now;
  final CompanionController controller;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Card(
    key: ValueKey('rating-task-${task.ride.id}'),
    margin: const EdgeInsets.only(bottom: 14),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 7,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(_date(task.ride.departureAt), style: _secondary),
                _DeadlineBadge(task: task, now: now),
              ],
            ),
            const SizedBox(height: 14),
            _Route(task: task),
            const SizedBox(height: 5),
            Text('${_date(task.ride.ratingDeadline!)} 마감', style: _secondary),
            const SizedBox(height: 18),
            _RatingProgress(task: task),
            const SizedBox(height: 12),
            Row(
              children: [
                for (final user in task.pending)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ProfileAvatar(
                      controller: controller,
                      user: user,
                      radius: 14,
                    ),
                  ),
                const Spacer(),
                Text(
                  task.submittedUserIds.isEmpty ? '평가 시작하기' : '이어서 평가',
                  style: const TextStyle(
                    color: GachiTaTheme.primary,
                    fontSize: 12,
                  ),
                ),
                const Icon(
                  Icons.chevron_right,
                  color: GachiTaTheme.primary,
                  size: 18,
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _RatingEmpty extends StatelessWidget {
  const _RatingEmpty({
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 64),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleAvatar(
          radius: 30,
          backgroundColor: GachiTaTheme.primaryLight,
          child: Icon(icon, color: GachiTaTheme.primary, size: 28),
        ),
        const SizedBox(height: 20),
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        if (message != null) ...[
          const SizedBox(height: 10),
          Text(message!, textAlign: TextAlign.center, style: _secondary),
        ],
        if (action != null) ...[const SizedBox(height: 16), action!],
      ],
    ),
  );
}

/// Rebuild at the exact deadline as well as when data or app visibility changes.
class _RatingView extends StatefulWidget {
  const _RatingView({
    required this.controller,
    required this.title,
    required this.onBack,
    required this.builder,
    this.clock,
  });
  final CompanionController controller;
  final String title;
  final VoidCallback onBack;
  final Widget Function(BuildContext context, DateTime now) builder;
  final DateTime Function()? clock;
  @override
  State<_RatingView> createState() => _RatingViewState();
}

class _RatingViewState extends State<_RatingView> with WidgetsBindingObserver {
  Timer? _timer;
  DateTime get _now => widget.clock?.call() ?? DateTime.now();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_changed);
    _armTimer();
  }

  @override
  void didUpdateWidget(covariant _RatingView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    _armTimer();
  }

  void _armTimer() {
    _timer?.cancel();
    final now = _now;
    var delay = const Duration(seconds: 30);
    for (final task
        in widget.controller.snapshot?.ratingTasks ?? <RatingTask>[]) {
      final remaining = task.ride.ratingDeadline?.difference(now);
      if (remaining != null && remaining > Duration.zero && remaining < delay) {
        delay = remaining;
      }
    }
    _timer = Timer(delay, _changed);
  }

  void _changed() {
    if (!mounted) return;
    _armTimer();
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _changed();
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.controller.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    Widget body;
    if (c.snapshot == null) {
      body = c.loading
          ? const Center(child: CircularProgressIndicator())
          : _RatingEmpty(
              icon: Icons.cloud_off_outlined,
              title: '정보를 불러오지 못했어요',
              action: TextButton(
                onPressed: c.refresh,
                child: const Text('다시 불러오기'),
              ),
            );
    } else if (!c.featureReady(CompanionFeature.profile)) {
      body = SingleChildScrollView(child: CompanionModuleNotice(controller: c));
    } else {
      body = widget.builder(context, _now);
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 20, 8),
          child: Row(
            children: [
              IconButton(
                onPressed: widget.onBack,
                tooltip: '뒤로',
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child: Text(
                  widget.title,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (c.loading) const LinearProgressIndicator(minHeight: 2),
        if (c.error != null && c.snapshot != null)
          Material(
            color: const Color(0xFFFFF4E5),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      c.error!,
                      style: const TextStyle(
                        color: GachiTaTheme.danger,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: c.loading || c.busy ? null : c.refresh,
                    child: const Text('다시 불러오기'),
                  ),
                ],
              ),
            ),
          ),
        Expanded(child: body),
      ],
    );
  }
}
