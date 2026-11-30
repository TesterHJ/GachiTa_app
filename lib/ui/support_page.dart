import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'gachita_theme.dart';

/// MY > 고객센터: 문의하기, 자주 묻는 질문, 앱 정보.
class GachiTaSupportPage extends StatelessWidget {
  const GachiTaSupportPage({super.key, required this.onBack});

  final VoidCallback onBack;

  /// 문의 받을 이메일 주소
  static const supportEmail = 'wongyo4570@a.ut.ac.kr';
  static const appVersion = '1.0.0';

  static const _faqs = <(String, String)>[
    (
      '누가 가입할 수 있나요?',
      '한국교통대학교 이메일(@a.ut.ac.kr)로만 가입할 수 있어요. '
          '메일로 받은 6자리 코드(10분 동안 유효)로 재학생인지 확인해요.',
    ),
    (
      '팟은 언제, 몇 명까지 만들 수 있나요?',
      '오늘부터 7일 안의 날짜로, 출발 시각은 15분 단위로 만들 수 있어요. '
          '모집 인원은 방장을 포함해 2~4명이에요.',
    ),
    (
      '참여는 언제 확정되나요?',
      '방장이 신청을 승인하면 채팅방에 들어가면서 참여가 확정돼요. '
          '정원이 차면 모집은 자동으로 마감돼요.',
    ),
    (
      '탑승 확인을 못 하면 어떻게 되나요?',
      '출발 시각에 탑승 확인을 받아요. 확인하지 않은 사람은 방장이 왔는지 체크하고, '
          '출발 10분 뒤까지 확인되지 않으면 \'참여 안 함\'으로 기록돼요.',
    ),
    (
      '예상 요금은 정확한가요?',
      '카카오 API로 구한 실제 주행거리·주행시간에 충주시 택시 요금표를 적용한 참고용 금액이에요. '
          '실제 요금은 교통 상황에 따라 달라질 수 있어요.',
    ),
    (
      '채팅방은 언제 사라지나요?',
      '출발 시각 12시간 뒤에 사라져요.',
    ),
    (
      '평가는 어떻게 하나요?',
      '운행이 끝난 뒤 3일 안에 함께 탄 사람에게 0.5점 단위 별점을 한 번씩 보낼 수 있어요. '
          '프로필의 별점과 횟수는 하루에 한 번 갱신돼요.',
    ),
    (
      '불편한 사용자를 피하고 싶어요.',
      '평가 화면에서 차단할 수 있고, MY > 차단한 사용자에서 목록을 보고 해제할 수 있어요. '
          '차단한 사람이 있는 팟에 신청하면 경고가 떠요. 신고가 필요하면 아래 이메일로 알려 주세요.',
    ),
  ];

  Future<void> _copyEmail(BuildContext context) async {
    await Clipboard.setData(const ClipboardData(text: supportEmail));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('이메일 주소를 복사했어요.')),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 20, 8),
          child: Row(
            children: [
              IconButton(onPressed: onBack, icon: const Icon(Icons.arrow_back)),
              const Expanded(
                child: Text(
                  '고객센터',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: GachiTaTheme.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              const _SectionLabel('문의하기'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  onTap: () => _copyEmail(context),
                  leading: const Icon(
                    Icons.mail_outline,
                    color: GachiTaTheme.primary,
                    size: 21,
                  ),
                  title: const Text(
                    supportEmail,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: GachiTaTheme.ink,
                    ),
                  ),
                  subtitle: const Text(
                    '오류, 불편한 점, 사용자 신고를 이메일로 알려 주세요. 누르면 주소가 복사돼요.',
                    style: TextStyle(fontSize: 11, color: GachiTaTheme.muted),
                  ),
                  trailing: const Icon(
                    Icons.copy_rounded,
                    color: GachiTaTheme.subtle,
                    size: 18,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const _SectionLabel('자주 묻는 질문'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (var i = 0; i < _faqs.length; i++) ...[
                      if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
                      _FaqTile(question: _faqs[i].$1, answer: _faqs[i].$2),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const _SectionLabel('앱 정보'),
              const Card(
                child: Column(
                  children: [
                    _InfoRow(label: '버전', value: appVersion),
                    Divider(height: 1, indent: 16, endIndent: 16),
                    _InfoRow(label: '만든 팀', value: '유니링크(UniLink)'),
                    Divider(height: 1, indent: 16, endIndent: 16),
                    _InfoRow(label: '소속', value: '한국교통대학교 컴퓨터소프트웨어학과'),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: GachiTaTheme.muted,
          ),
        ),
      );
}

class _FaqTile extends StatelessWidget {
  const _FaqTile({required this.question, required this.answer});

  final String question;
  final String answer;

  @override
  Widget build(BuildContext context) => ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        expandedAlignment: Alignment.centerLeft,
        iconColor: GachiTaTheme.primary,
        collapsedIconColor: GachiTaTheme.subtle,
        title: Text(
          'Q. $question',
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: GachiTaTheme.ink,
          ),
        ),
        children: [
          Text(
            answer,
            style: const TextStyle(
              fontSize: 13,
              height: 1.5,
              color: GachiTaTheme.muted,
            ),
          ),
        ],
      );
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 14, color: GachiTaTheme.muted),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: GachiTaTheme.ink,
                ),
              ),
            ),
          ],
        ),
      );
}
