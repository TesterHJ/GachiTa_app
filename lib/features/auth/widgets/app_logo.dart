import 'package:flutter/material.dart';

import '../auth_colors.dart';

/// 같이타 로고: 파란 둥근 사각형 안에 겹친 위치 핀 두 개 (흰색 · 노란색).
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 96});

  final double size;

  static const _yellow = Color(0xFFFFC93C);

  @override
  Widget build(BuildContext context) {
    final pin = size * 0.5;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AuthColors.primary,
        borderRadius: BorderRadius.circular(size * 0.26),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.translate(
            offset: Offset(-size * 0.12, -size * 0.04),
            child: Icon(Icons.location_on, size: pin, color: Colors.white),
          ),
          Transform.translate(
            offset: Offset(size * 0.13, size * 0.06),
            child: Icon(Icons.location_on, size: pin, color: _yellow),
          ),
        ],
      ),
    );
  }
}

/// 앱을 켤 때 보여 주는 로딩 화면: 흰 배경에 로고, 이름, 로딩 표시.
class AppSplash extends StatelessWidget {
  const AppSplash({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppLogo(size: 104),
            SizedBox(height: 20),
            Text(
              '같이타',
              style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: AuthColors.textStrong),
            ),
            SizedBox(height: 6),
            Text('같은 길, 같이 타요', style: TextStyle(fontSize: 14, color: AuthColors.textSub)),
            SizedBox(height: 36),
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: AuthColors.primary),
            ),
          ],
        ),
      ),
    );
  }
}
