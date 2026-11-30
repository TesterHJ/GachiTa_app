import 'package:flutter/material.dart';

import '../auth_colors.dart';

/// 같이타 로고: 연한 파란 둥근 사각형 안에 파란 택시 (앱 아이콘과 같은 모양 · 색).
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 96});

  final double size;

  // 앱 아이콘(android/app/src/main/res)과 같은 색
  static const _background = Color(0xFFEEF1FF);
  static const _glyph = Color(0xFF3B5BFD);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _background,
        borderRadius: BorderRadius.circular(size * 0.26),
      ),
      alignment: Alignment.center,
      child: Icon(Icons.local_taxi, size: size * 0.82, color: _glyph),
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
