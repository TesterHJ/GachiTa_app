# 🚕 같이타 (GachiTa) — 한국교통대학교 택시 동행 모바일 앱

> **한국교통대학교 학생들을 위한 지능형 택시 동행/카풀 서비스**  
> 카카오 내비 API 기반의 정밀 택시 요금 산출, 충주시 택시 조례 복합/심야할증 연동, 교통대학생 할증 면제 혜택 비교, 내 팟 기간별 필터링 관리를 제공합니다.

---

## 📌 담당한 핵심 기능 구현 (My Core Contributions)

본 프로젝트에서 **홈 화면 팟 카드, 팟 개설, 팟 상세 화면, 현재 팟/지난 팟 기간 필터링 관리, 카카오 맵 연동, 택시 요금 계산 엔진 개발**을 총괄하여 구현하였습니다.

---

### 1. 🏠 홈 화면 (`_RideCard`)

<img src="docs/screenshots/home_card.png" width="300" alt="홈 화면 팟 카드" />

* **학생 혜택 자동 감지 뱃지**:
  - 교통대 통학 노선의 경우 카드가 로드될 때 자동으로 복합할증 60% 면제가 적용된 혜택가를 산출하고 우측 상단에 **`[학생혜택]`** 뱃지를 표시합니다.

---

### 2. 📝 동행팟 만들기 화면 (`GachiTaCreateRidePage`)

#### [초기 및 장소 선택 화면]
| 장소 미선택 초기화면 | 장소 선택 모달 | 장소 선택 완료 |
| :---: | :---: | :---: |
| <img src="docs/screenshots/create_ride1.png" width="220" alt="장소 미선택 초기화면"> | <img src="docs/screenshots/create_ride2.png" width="220" alt="장소 선택 모달"> | <img src="docs/screenshots/create_ride3.png" width="220" alt="장소 선택 완료"> |

#### [혜택 적용 및 노선별 예상 요금]
| 교통대 혜택 자동 적용 (복합할증 면제) | 일반 노선 (혜택 미적용) |
| :---: | :---: |
| <img src="docs/screenshots/create_ride4.png" width="250" alt="교통대 혜택 자동 적용"> | <img src="docs/screenshots/create_ride5.png" width="250" alt="일반 노선 미적용"> |

* **직관적인 팟 생성 프로세스**:
  - 출발지, 도착지, 출발 날짜(오늘, 내일 등), 출발 시각(시간 휠), 모집 인원수(최대 4명) 설정.
* **실시간 동적 요금 재계산 (`_updateFareForTimeChange`)**:
  - 출발 시각이나 날짜 변경 시, 화면이나 요금 카드 전체가 깜빡이거나 로딩되지 않고 **요금 숫자만 0.001초 만에 즉시 실시간 동적 전환**.
* **교통대학생 혜택 안내 상자**:
  - 출발지 또는 도착지가 교통대 거점일 경우 **`교통대학생 혜택 자동 적용 (복합할증 60% 면제)`** 안내 상자 자동 표기 (`create_ride4.png`).

---

### 3. 🔍 팟 상세 화면 (`_RideDetailPage`)

| 팟 상세 메인 (ride_detail1) | 혜택 적용 스위치 ON (ride_detail2) | 혜택 미적용/일반 노선 (ride_detail3) |
| :---: | :---: | :---: |
| <img src="docs/screenshots/ride_detail1.png" width="220" alt="팟 상세 메인"> | <img src="docs/screenshots/ride_detail2.png" width="220" alt="스위치 ON 혜택 적용"> | <img src="docs/screenshots/ride_detail3.png" width="220" alt="스위치 OFF 혜택 미적용"> |

* **카카오 Static Map API 및 경로 카드 연동**:
  - 출발지 ➔ 도착지 주행 거리(km), 예상 소요시간(분), 스타틱 지도를 동적으로 렌더링 (`fetchStaticMapBytes`).
* **`교통대학생 복합할증 제외 혜택` ON/OFF 토글 스위치**:
  - **스위치 ON (기본값 / ride_detail2.png)**: 복합할증(60%)이 면제된 시내 표준 최저가로 실시간 계산.
  - **스위치 OFF (ride_detail3.png)**: 일반 승객 기준(복합할증 60% 포함) 요금으로 실시간 계산.
  - 교통대 통학 노선이 아닌 노선은 스위치를 자동으로 비활성화(Disabled) 및 유의사항 노출.
  - 카드 하단 안내 문구:
    `ℹ️ 복합할증 면제 혜택은 출발/도착지가 교통대인 경우에만 적용됩니다.`
    `탑승 시 기사님께 학생증(모바일 가능)을 보여주세요!`

---

### 4. 🚘 내 팟 화면 (`_MyRidesPage`)

| 현재 참여 중인 팟 (my_rides1) | 지난 팟 목록 보기 바텀시트 (my_rides2) |
| :---: | :---: |
| <img src="docs/screenshots/my_rides1.png" width="250" alt="현재 참여 중인 내 팟"> | <img src="docs/screenshots/my_rides2.png" width="250" alt="지난 팟 목록 바텀시트"> |

* **현재 팟 유예 기간 (Active Grace Period)**:
  - 출발 시각(`departureAt`)이 지난 후에도 1시간 동안은 "참여 중(현재 팟)" 목록에 유지되도록 관리 (`my_rides1.png`).
* **지난 팟 목록 보기 바텀시트 (`_PastRidesBottomSheet`)**:
  - 출발 후 1시간이 지나거나 운행이 종료/취소된 지난 팟들을 하단 바텀시트에서 기간별로 필터링 조회 (`my_rides2.png`):
    - **`최근 1주일`** (기본값)
    - **`최근 1개월`**
    - **`직접 선택`** (선택한 날짜 기준 ±15일 범위 탐색)

---

### 5. 🚕 택시 요금 산출 (`KakaoNaviService.calculateMediumTaxiFare`)

| 팟 만들기: 혜택 적용 | 팟 만들기: 혜택 미적용 | 팟 상세: 혜택 적용 (ON) | 팟 상세: 혜택 미적용 (OFF) |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/create_ride4.png" width="200" alt="팟 만들기 혜택 적용"> | <img src="docs/screenshots/create_ride5.png" width="200" alt="팟 만들기 혜택 미적용"> | <img src="docs/screenshots/ride_detail2.png" width="200" alt="팟 상세 혜택 적용 ON"> | <img src="docs/screenshots/ride_detail3.png" width="200" alt="팟 상세 혜택 미적용 OFF"> |

* **2023.08.21 개정 충주시 중형택시 조례 요금 완전 구현**:
  - **기본운임**: 1.8km(1,800m)까지 **`4,000원`**
  - **거리운임**: 1.8km 초과 시 **`127m당 100원`**
  - **정체 시간운임**: 평균 주행 속도 15km/h 이하 서행/정체 시 **`32초당 100원`** (동시병산제)
* **시내 ↔ 읍/면 복합할증(60%) 계산 로직**:
  - 대소원면(교통대) ↔ 동 지역(충주역, 버스터미널, 신연수동 등) 이동 시 1.8km 초과 구간에 대해 **`60% 복합할증(+1.6배)`** 계산 반영.
* **시간대별 3단계 심야할증 & 타임존(UTC) 정밀 처리**:
  - `22:00 ~ 23:00` (20%), `23:00 ~ 02:00` (40%), `02:00 ~ 04:00` (20%)
  - DB 타임존(UTC)을 한국 로컬 시각(`departureAt.toLocal()`)으로 자동 전환하여 홈/상세/만들기 모든 화면에서 심야할증이 정밀 산출되도록 처리.

---

## 📂 파일 및 디렉터리 구조 (Directory Structure)

```text
lib/
├── core/                         # 공통 핵심 서비스 및 요금 산출 엔진
│   ├── app_config.dart           # 앱 런타임 환경 설정
│   ├── kakao_navi_service.dart   # 카카오 내비/Static Map API & 충주시 개정 요금 계산 엔진
│   ├── push_service.dart         # FCM/알림 푸시 서비스
│   ├── session_gate.dart         # 사용자 인증 세션 바운더리
│   └── team_features.dart        # 팀원 기능 바인딩 제어
│
├── features/                     # 도메인별 컨트롤러 및 리포지토리
│   ├── auth/                     # 회원가입 및 로그인 모듈
│   │   ├── screens/              # 로그인/회원가입 단계별 화면
│   │   └── widgets/              # 인증 공통 위젯 (앱 로고 등)
│   ├── companion/                # 동행팟 통합 컨트롤러 및 Supabase 데이터 모델
│   │   ├── controller.dart       # 팟 상태 및 데이터 흐름 컨트롤러
│   │   ├── models.dart           # RideRecord 및 사용자 모델
│   │   ├── repositories.dart     # 리포지토리 인터페이스
│   │   └── supabase_repository.dart # Supabase DB 연동 구현체
│   └── ride_flow/                # 동행 주행 및 채팅 방장/동승자 페이지
│       ├── ride_chat_page.dart   # 실시간 동행 채팅방
│       └── ride_manage_page.dart # 팟 탑승자 관리 페이지
│
├── ui/                           # 주요 사용자 인터페이스 (UI)
│   ├── gachita_theme.dart        # 서비스 테마 및 브랜드 컬러 디자인 시스템
│   ├── rating_pages.dart         # 동승자 별점 평가 화면
│   ├── ride_pages.dart           # 홈, 팟 개설, 팟 상세, 내 팟(현재/지난 팟) 메인 UI
│   └── support_page.dart         # MY 탭 고객센터 화면
│
└── main.dart                     # 애플리케이션 엔트리포인트 및 글로벌 주입
```
