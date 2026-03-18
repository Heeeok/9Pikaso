# 9Pikaso

OpenGL 3.3 + Objective-C++ 기반 인터랙티브 경제/뉴스 3D 시각화 앱 (macOS ARM64 전용)

경제 지표와 뉴스 기사를 N각형 노드 그래프로 실시간 렌더링하고, WebKit 오버레이로 상세 정보를 제공한다. 데이터는 Python 파이프라인(yfinance, FRED, ECOS, Google News RSS, 10NeAlg)이 백그라운드에서 자동 갱신한다.

---

## 전체 아키텍처

```
┌──────────────────────────────────────────────────────────────────┐
│                    MathVisualizer (main.mm, 2643줄)               │
│                                                                  │
│  ┌─────────────┐  ┌─────────────┐  ┌──────────────────────────┐ │
│  │  OpenGL 3.3  │  │  Cocoa/GLFW │  │   WKWebView ×3           │ │
│  │  렌더링 엔진  │  │  윈도우 관리  │  │  country_select.html    │ │
│  │  - 노드 포인트│  │  - 마우스     │  │  viewer.html            │ │
│  │  - 엣지 라인  │  │  - 키보드     │  │  settings.html          │ │
│  │  - 그리드 플로어│ │  - 스크롤    │  │                         │ │
│  │  - 파티클     │  │  - 리사이즈   │  │  WKScriptMessageHandler │ │
│  │  - 비트맵 폰트│  │              │  │  ×5 핸들러 클래스          │ │
│  └──────┬───────┘  └──────────────┘  └────────┬─────────────────┘ │
│         │                                      │                  │
│         │ ┌──────────────────────────┐         │                  │
│         └─┤  ClusterLayout (N-gon)   ├─────────┘                  │
│           │  경제 클러스터 (origin)    │                            │
│           │  뉴스 클러스터 (X+15.0)   │                            │
│           └──────────┬───────────────┘                            │
│                      │ JSON 파싱                                   │
│           ┌──────────┴───────────────┐                            │
│           │  economy.json  news.json │                            │
│           └──────────┬───────────────┘                            │
└──────────────────────┼───────────────────────────────────────────┘
                       │ stat() mtime 폴링 (0.5초 간격)
         ┌─────────────┴──────────────────────┐
         │      Python 데이터 파이프라인        │
         │                                    │
         │  fetch_economy.py --watch          │
         │    ├─ yfinance   (시장/섹터 14개)    │
         │    ├─ FRED API   (거시경제 7개)      │
         │    └─ ECOS API   (한국은행 5개)      │
         │                                    │
         │  fetch_news.py --watch             │
         │    ├─ Google News KR RSS (5 카테고리)│
         │    └─ 10NeAlg 스코어링 파이프라인     │
         │       ├─ 영어 RSS 7개 소스           │
         │       ├─ Google Trends US+KR       │
         │       └─ score 1-10 산출            │
         │                                    │
         │  start_updates.sh (PID 관리)        │
         └────────────────────────────────────┘
```

---

## 데이터 흐름 상세

### 1단계: Python → JSON 파일

```
[외부 API/RSS]
    │
    ▼
fetch_economy.py ──────▶ economy.json (value/trend 필드만 갱신)
fetch_news.py   ──────▶ news.json    (전체 재생성)
    │
    └──▶ 원자적 쓰기: .json.tmp → rename
```

- `fetch_economy.py`: 기존 economy.json을 읽고, 각 branch의 `value`/`trend`만 덮어씀. 설명, 출처, 신뢰도 등 나머지는 보존
- `fetch_news.py`: news.json 전체를 새로 생성. Google News RSS에서 카테고리당 최대 5개 기사 수집

### 2단계: main.mm mtime 감시 → 핫리로드

```cpp
// 0.5초마다 stat() 호출
if (nowT - lastMtimeCheck > 0.5) {
    struct stat nst;
    if (stat("news.json", &nst) == 0) {
        if (nst.st_mtime > newsJsonMtime) {
            reloadNewsInPlace();  // nodes[] 즉시 갱신 + photon wave 트리거
        }
    }
}
```

- `news.json`: `stat()` mtime 폴링 → `reloadNewsInPlace()` 람다 호출 → newsCL 클러스터의 노드 색상/위치/메타데이터 갱신 → photon wave 애니메이션 트리거
- `config.json`: `ConfigWatcher` (0.75초 간격 `std::filesystem::last_write_time()`) → `loadConfig()` 호출 → `gCfg` 즉시 교체
- `economy.json`: 앱 시작 시 1회 로드 (런타임 핫리로드 미구현 — 뉴스와 달리 경제 데이터는 재시작 필요)

### 3단계: 3D → HTML IPC

```
사용자가 노드 클릭
    │
    ▼
main.mm writeFocusedIPC()
    │ {"id":"gdp","categoryIdx":0,"branchIdx":0,"isNews":false}
    ▼
focused_node.json (파일)
    │
    ▼
viewer.html이 setInterval(300ms)로 폴링
    │
    ▼
economy.json / news.json에서 해당 노드 데이터 로드 → 렌더링
```

### 4단계: HTML → 3D IPC

```
viewer.html에서 관련 노드 클릭
    │
    ▼
webkit.messageHandlers.navToNode.postMessage({id:"cpi"})
    │
    ▼
DetailNavHandler.navPending = YES
    │
    ▼
main.mm 메인 루프에서 감지 → gFlyActive = true → 카메라 fly-to
```

---

## 빌드 / 실행

**요구사항:** macOS Apple Silicon, Xcode Command Line Tools, Python 3.8+

```bash
# 빌드 (clang++ -std=c++17 -O2 -arch arm64)
make rebuild

# 실행
./MathVisualizer

# 데이터 업데이터 (별도 터미널)
./start_updates.sh          # economy + news 동시 시작
./start_updates.sh status   # 상태 + 현재 주기 표시
./start_updates.sh stop     # 전부 종료
./start_updates.sh economy  # economy만 시작
./start_updates.sh news     # news만 시작

# Python 의존성
pip install yfinance         # 시장/섹터 데이터 (필수)
pip install fredapi          # FRED 거시경제 데이터 (선택, fred_api_key 필요)
# ecos_api.py는 표준 라이브러리만 사용 (urllib)
```

**API 키 설정** (`config.json`):
```json
{
  "fred_api_key": "발급받은_키",     // https://fred.stlouisfed.org/docs/api/api_key.html
  "ecos_api_key": "발급받은_키"      // https://ecos.bok.or.kr → 마이페이지 → 인증키
}
```
키가 비어있으면 해당 소스만 스킵, 에러 없이 나머지로 동작.

---

## 키보드 단축키

| 키 | 기능 | 처리 위치 |
|---|---|---|
| `M` | 국가 선택 맵 오버레이 복귀 | `gReturnToMap = true` → 메인 루프에서 WebView 토글 |
| `V` | 뷰 모드 순환 (TOP → SIDE → PERP → 반복) | `gViewMode`, `gPitchTarget` 변경 |
| `F` | 폰트 토글 (비트맵 ↔ 라인스트로크) | `gUseBitmapFont` 플립 |
| `,` (쉼표) | 인앱 설정 패널 토글 (좌측 320px) | `gSettingsVisible` → dispatch_async |
| `1`~`4` | 카메라 뷰 프리셋 로드 (yaw/pitch/dist fly-to 보간) | `gFlyInterpolateCam = true` |
| `Shift`+`1`~`4` | 현재 시점을 프리셋 슬롯에 저장 → config.json에 즉시 기록 | `gPresetSavePending = true` |
| `ESC` | 우선순위: 설정 패널 닫기 → 상세 패널 닫기 → 포커스 해제 | 조건부 분기 |
| 마우스 드래그 | yaw/pitch 직접 조작 (자동 회전 일시 중단) | `gDragging`, `gYaw += dx`, `gPitch += dy` |
| 마우스 클릭 | 가장 가까운 노드 포커스 + fly-to | Ray picking → `gFocusIdx`, `gFlyActive` |
| 같은 노드 재클릭 | 상세 뷰어 패널 열기 (우측 45%) | `gDetailVisible = true`, viewer.html 로드 |
| 세 번째 클릭 | 상세 뷰어 패널 닫기 | `gDetailClose = true` |
| 마우스 스크롤 | 줌 인/아웃 (0.15 ~ maxDist). exitFocusDist 이상이면 포커스 자동 해제 | `gDist` 변경 |

---

## 렌더링 파이프라인 상세

### 셰이더 프로그램 (4개)

| 프로그램 | VS | FS | 용도 | Uniform |
|---|---|---|---|---|
| `progLines` | `kVS` | `kFS` | 엣지, 리더라인, 라인스트로크 텍스트 | uMVP, uCamPos, uFogDensity, uWaveT=-1 (wave OFF) |
| `progPoints` | `kVS` | `kFS_POINTS` | 노드 포인트 (원형), 파티클 | uMVP, uCamPos, uFogDensity, uWaveT, uWaveOrig, uWaveSpeed |
| `progGrid` | `kVS_GRID` | `kFS_GRID` | TRON 스타일 무한 그리드 플로어 | uMVP, uCamPos |
| `bmpFont.progText` | 내장 | 내장 | 비트맵 텍스트 (한글+영문 텍스처) | uMVP, uAtlas |

### kVS (메인 버텍스 셰이더) 동작 원리

```glsl
layout (location = 0) in vec3 aPos;      // 월드 좌표
layout (location = 1) in vec4 aCol;      // RGBA 색상
layout (location = 2) in float aSize;    // score 기반 크기 배율 (기본 1.0)

void main() {
    gl_Position = uMVP * vec4(aPos, 1.0);
    float d = length(aPos - uCamPos);
    vFog = exp(-uFogDensity * d);            // 거리 기반 fog 감쇄
    float sizeMul = max(aSize, 0.1);
    gl_PointSize = clamp(40.0/w, 2.0, 80.0) * sizeMul;  // 원근법 + score 크기

    // Photon wave: 뉴스 업데이트 시 센터에서 방사
    if (uWaveT >= 0.0 && dist < 13.0) {
        float front = uWaveT * uWaveSpeed;          // 파면 위치
        float prox = 1.0 - clamp(abs(dist - front)/2.0, 0.0, 1.0);  // 파면 근접도
        float fade = 1.0 - smoothstep(0.0, 3.5, uWaveT);            // 시간 감쇄
        vCol.rgb += vec3(glow * 1.5);               // 백색 글로우
        gl_PointSize *= (1.0 + glow * 1.0);         // 크기 팽창
    }
}
```

### 버텍스 레이아웃

| VAO | float/vertex | 레이아웃 | 용도 |
|---|---|---|---|
| `vaoP` (포인트) | **8** | `[x,y,z, r,g,b,a, sizeScale]` | 노드. `aSize`(loc=2)로 score 반영 |
| `vaoL` (라인) | **7** | `[x,y,z, r,g,b,a]` | 엣지. `glVertexAttrib1f(2, 1.0)` 디폴트 |
| `vaoT` (텍스트) | **7** | `[x,y,z, r,g,b,a]` | 라인스트로크 폰트. glow+stroke 분리 |
| `vaoFL` (리더라인) | **7** | `[x,y,z, r,g,b,a]` | 포커스 노드↔라벨 연결선 |
| `vaoParticle` | **7** | `[x,y,z, r,g,b,a]` | 배경 파티클 |
| `vaoGrid` | **3** | `[x,y,z]` | 그리드 바닥 (6 삼각형 정점, UV는 셰이더 내 계산) |
| `vaoBmpText` | **9** | `[x,y,z, u,v, r,g,b,a]` | 비트맵 폰트 텍스처 쿼드 |

### 프레임당 렌더링 순서

```
1. glClear(COLOR|DEPTH)
2. MVP 계산 (orbit camera → lookAt)
3. 라벨 빌드 (billboarded, glow+stroke 분리)
   - HUD (ZOOM 수치 + 뷰모드)
   - 노드 라벨 (config.json nodeNames or "NODE N")
   - 포커스 노드: value+trend, time_horizon 표시
   - far-zoom: 클러스터 타이틀 (gMotherBlend 기반 dissolve)
   - 엣지 라벨 (포커스 시 인접 노드 번호)
4. 포인트 버퍼 리빌드 (매 프레임)
   - 노드 위치 복사
   - 글로우 오버레이 (업데이트 후 3.5초간 white-gold 펄스)
   - score 기반 sizeScale 계산
5. 라인 버퍼 리빌드 (매 프레임)
   - 포커스 없으면: 전체 엣지 동일 밝기
   - 포커스 있으면: 트리 분류 (depth 0/1/-1)
     - depth 0: 직접 연결 → 전기 효과 (12 세그먼트, pulse 1.8/s)
     - depth 1: 센터 포커스 시 base→branch → 연속 pulse
     - depth -1: dim (0.20 alpha)
6. GPU 업로드 (glBufferSubData / glBufferData)
7. [Grid] additive blend → 그리드 플로어
8. [Particles] additive blend → 배경 파티클 (60 반경, 재생성)
9. [Lines] alpha blend → 엣지 + 전기 효과
10. [Leader lines] depth OFF → 포커스 노드↔라벨 연결선
11. [Text glow] additive blend, lineWidth=4 → 글로우 레이어
12. [Text stroke] alpha blend, lineWidth=2 → 스트로크 레이어
13. [Bitmap text] alpha blend → 텍스처 쿼드 (한글 포함)
14. [Points] alpha blend → 노드 포인트 (원형 smoothstep, wave)
15. glfwSwapBuffers
```

### 시각 효과 상세

**전기 흐름 (Electric Pulse)**
- 포커스된 노드에서 연결 엣지로 흐르는 animated pulse
- 엣지를 12 세그먼트로 분할, 각 세그먼트의 밝기를 `elecPulse = fmod(time * 1.8, 1.0)`에 따라 계산
- Head (앞쪽): `exp(behind * 25.0)` — 급격한 상승
- Trail (뒤쪽): `exp(-behind * 4.0)` — 지수 감쇄
- 센터 포커스 시: depth-0 (센터→폴리곤) = pulse 전반부(0~0.5), depth-1 (폴리곤→브랜치) = 후반부(0.5~1.0) → 연속 흐름 효과

**Photon Wave**
- `newsWaveT >= 0.0`일 때 활성화 (뉴스 갱신/수동 새로고침 시 0으로 리셋)
- 뉴스 센터(`uWaveOrig`)에서 `uWaveSpeed`(4.0 units/s) 속도로 팽창하는 구면파
- 파면 근접도 × 시간 감쇄(3.5초) = 글로우 강도
- 글로우: 색상 +1.5 백색, 포인트 크기 ×2.0
- 5.0초 후 자동 비활성화 (`newsWaveT = -1`)

**노드 글로우 (Update Glow)**
- 뉴스 핫리로드 시 해당 노드에 `nodeGlowTimer[i] = 3.5f` 설정
- 3.5초간 white-gold(`1.0, 0.95, 0.7`) 펄스 감쇄
- `sin(time * 6.0)` 기반 rapid pulse (0.6 + 0.4 × pulse)

**Far-Zoom Dissolve**
- `gDist >= motherZoom`(기본 45)이면 `gMotherBlend` 0→1 (0.6초 선형)
- 노드 라벨 페이드아웃, 클러스터 타이틀 페이드인
- 경제 클러스터: `gCfg.groupTitle` (기본 "EPSTEIN NETWORK")
- 뉴스 클러스터: `gNews.title`

**Scene Fade-In**
- WebView→3D 전환 시 `gSceneFadeIn` 0→1 (alpha 곱)
- 모든 라인/포인트/파티클의 alpha에 `sceneFade` 적용

---

## 카메라 시스템

### 3가지 뷰 모드

| 모드 | gViewMode | 동작 | pitch |
|---|---|---|---|
| TOP | 0 | yaw 자동 회전 + pitch sway(sin(t×0.6)×pitchSway) | initPitch(0.55) 중심 진동 |
| SIDE | 1 | yaw 자동 회전, 수평 시점 | 0.0 (eye-level) |
| PERP | 2 | yaw가 XY 평면 궤도 구동 — 디스크가 l↔O로 뒤집힘 | 0.0 |

### orbit camera 수식

```
// TOP / SIDE
offset.x = cos(yaw) * cos(pitch) * dist
offset.y = sin(pitch) * dist
offset.z = sin(yaw) * cos(pitch) * dist

// PERP
offset.x = cos(yaw) * dist
offset.y = sin(yaw) * dist
offset.z = 0
```

`camPos = target + offset + (camOffsetX, camOffsetY, camOffsetZ)`

### Fly-to 보간

```
easeInOut(t) = t < 0.5 ? 2t² : 1 - (-2t+2)²/2
```

- 노드 클릭: `gFlyGoalTarget = nodes[idx].pos`, `gFlyGoalDist = 1.2`
- 프리셋 로드: + `gFlyInterpolateCam = true` → yaw/pitch도 보간
- 매 프레임: `gFlyT += dt/flyDuration`, `target = mix(start, goal, easeInOut(t))`
- `flyDuration` 기본 0.85초 (`config.json → camera.flyDuration`)

### 줌 동작

- 스크롤: `gDist -= yoff * 0.6`, 범위 `[0.15, maxDist(120)]`
- `gDist >= exitFocusDist(60)`: 자동 포커스 해제 → `clearFocus()`
- `gDist >= motherZoom(45)`: far-zoom dissolve 시작

---

## 노드 그래프 구조

### ClusterLayout 시스템 (`cluster_layout.h`)

데이터의 카테고리 수 N에 따라 자동으로 N각형 레이아웃을 생성한다.

```
          [cat_0]                          센터(1) = 모든 폴리곤 정점과 연결
         /  |  \                           폴리곤 정점(N) = 카테고리, 원형 배치
   [cat_4]  |  [cat_1]                    인접 정점끼리 엣지 연결 (N각형 변)
        \   |   /                          브랜치(가변) = 각 정점에서 부채꼴
     [CENTER]                              부채꼴 각도 = spreadDeg × brCnt/6
        /   |   \
   [cat_3]  |  [cat_2]
             |
        브랜치들이 각
        폴리곤 정점에서
        방사형으로 퍼진다
        (rMin ~ rMax 거리)
```

### `buildCluster()` 상세 단계

```
입력: numCats, branchCounts[], catColors[], centerColor,
      worldOffset, polyRadius, rMin, rMax, spreadDeg

1. 폴리곤 정점 N개 생성
   - N=1: angle = -90° (상단)
   - N=2: angle = -90°, +90° (상하 대칭)
   - N≥3: angle = 360°/N × i - 90° (정다각형)
   - 위치: (cos(angle)×polyRadius, 0, sin(angle)×polyRadius) + worldOffset
   - 색상: catColors[i]

2. 센터 노드 1개 생성
   - 위치: worldOffset (원점)
   - 색상: centerColor

3. 브랜치 노드 생성 (카테고리별)
   - 부모 = 폴리곤 정점[pi]
   - 방향벡터 dir = 부모 → 센터의 반대 (바깥쪽)
   - 측면벡터 side = cross(up, dir)
   - adjustedSpread = spreadDeg × brCnt / 6 (브랜치 많을수록 넓게)
   - k번째 브랜치:
     - theta = -adjustedSpread + 2×adjustedSpread × k/(brCnt-1)
     - r = rMin + (rMax-rMin) × k/(brCnt-1)
     - pos = 부모 + dir×r×cos(theta) + side×r×sin(theta)
     - y = 0 (평면 고정)
   - 색상: catColors[pi] × 0.95 (약간 어둡게)

4. 엣지 생성: base(N+1개) 사이 complete graph
   - 폴리곤 정점끼리 + 센터와 모든 폴리곤 정점

5. 브랜치 엣지: 부모→자식 + 형제끼리 체인
   - parentIdx → branch[0], branch[1], ...
   - branch[k] ↔ branch[k+1] (시각적 체인)
```

### `ClusterLayout` 구조체 쿼리 함수

| 함수 | 반환 | 용도 |
|---|---|---|
| `isCenter(idx)` | bool | 센터 노드인지 (전기 효과 depth 판정) |
| `isPolygon(idx)` | bool | 폴리곤 정점인지 (카테고리 노드) |
| `isBranch(idx)` | bool | 브랜치 노드인지 (개별 지표/기사) |
| `isInCluster(idx)` | bool | 이 클러스터에 속하는지 |
| `polygonLocalIdx(idx)` | int | 폴리곤 내 로컬 인덱스 (0~N-1) |
| `parentOfBranch(idx)` | int | 이 브랜치의 부모 폴리곤 글로벌 인덱스 |
| `getBranchCount(polyIdx)` | int | 특정 폴리곤 노드의 브랜치 수 |
| `getBranchStart(polyIdx)` | int | 특정 폴리곤 노드의 첫 브랜치 글로벌 인덱스 |

### 두 개의 독립 클러스터

| 항목 | 경제 (econCL) | 뉴스 (newsCL) |
|---|---|---|
| 데이터 소스 | `economy.json` | `news.json` |
| 월드 오프셋 | `(0, 0, 0)` | `(15, 0, 0)` |
| 카테고리 수 | 5 (macro, markets, policy, sectors, risk) | 5 (politics, economy, tech, society, world) |
| 총 브랜치 | 36 (가변) | 25 (5×5 고정) |
| 핫리로드 | 미지원 (재시작 필요) | 지원 (mtime 폴링 → reloadNewsInPlace) |
| score 적용 | 없음 (sizeScale=1.0) | 있음 (sizeScale = 0.6 + (score-1)/9) |
| 센터 색상 | 밝은 흰색 `(0.95, 0.95, 0.95)` | 보라색 `(0.65, 0.20, 0.85)` |

### score 기반 노드 크기 (뉴스 전용)

```
score(1~10)  → sizeMul = 0.6 + (score-1)/9.0 × 1.0
score=1      → 0.6x (작은 노드)
score=5      → 1.04x (평균)
score=10     → 1.6x (큰 노드)

vertex shader: gl_PointSize = clamp(40.0/w, 2.0, 80.0) × sizeMul
```

---

## 데이터 파이프라인 상세

### economy.json 구조

5 카테고리 × 가변 브랜치 = 총 36개 경제 지표:

| 카테고리 | ID | 브랜치 수 | 브랜치 ID |
|---|---|---|---|
| 거시경제 | `macro` | 12 | gdp, cpi, interest_rate, unemployment, consumer_conf, pmi, leading_index, **kr_cpi, kr_base_rate, kr_m2, kr_exports, kr_imports** |
| 금융시장 | `markets` | 6 | stock_index, bond_yield, forex, commodities, crypto, volatility |
| 정책 | `policy` | 5 | central_bank, fiscal_policy, tax_policy, regulation, trade_policy |
| 산업섹터 | `sectors` | 8 | tech, energy, healthcare, financials, real_estate, consumer, industrial, materials |
| 리스크 | `risk` | 5 | geopolitical, recession, debt_crisis, systemic, black_swan |

(**굵은 글씨** = ECOS API 한국 특화 지표)

**브랜치 데이터 구조 전체:**
```json
{
  "id": "gdp",
  "name": "GDP",                    // 3D 라벨용 (ASCII)
  "name_kr": "국내총생산",            // WebView 표시용 (한국어)
  "summary_3d": "GROSS DOM PRODUCT", // 3D 포커스 시 하위 텍스트
  "description_kr": "초보자 친화 설명...",
  "hidden_meaning_kr": "전문가가 보는 숨은 의미...",
  "action_hint_kr": "실행 가능한 투자 조언...",
  "value": "-0.28% (전분기 대비, 한국)",
  "trend": "down",                   // "up" | "down" | "stable"
  "time_horizon": "quarterly",       // "daily" | "weekly" | "monthly" | "quarterly" | "annual"
  "sources": [{
    "name": "한국은행 경제통계시스템",
    "url": "https://ecos.bok.or.kr/",
    "date": "2025-09",
    "type": "official"               // "official" | "research" | "news"
  }],
  "reliability": {
    "score": 10,                     // 1~10 (신뢰도)
    "basis": "정부 공식 통계, 분기별 발표",
    "freshness": "quarterly",
    "factOrOpinion": "fact"          // "fact" | "opinion" | "estimate"
  },
  "related": ["cpi", "unemployment"] // 관련 노드 ID (viewer.html 네비게이션)
}
```

### 데이터 소스 3단계 (fetch_economy.py)

| 단계 | 소스 | 조건 | 업데이트 대상 | 라이브러리 |
|---|---|---|---|---|
| 1 | **yfinance** | `pip install yfinance` | 14개 (시장 6 + 섹터 8) | `yf.Ticker().history()` |
| 2 | **FRED API** | `fred_api_key` ≠ "" | 7개 (GDP, CPI, 실업률, 소비자신뢰, 경기선행, 기준금리×2) | `fredapi.Fred` |
| 3 | **ECOS API** | `ecos_api_key` ≠ "" | 5개 (kr_cpi, kr_base_rate, kr_m2, kr_exports, kr_imports) | `urllib` (표준) |

**yfinance 티커 매핑:**
| 지표 | 티커 |
|---|---|
| S&P 500 | `^GSPC` |
| KOSPI | `^KS11` |
| NASDAQ | `^IXIC` |
| 미국 10년 채권 | `^TNX` |
| USD/KRW | `USDKRW=X` |
| WTI 원유 | `CL=F` |
| 금 | `GC=F` |
| BTC | `BTC-USD` |
| VIX | `^VIX` |
| 반도체(SOX) | `^SOX` |
| 섹터 ETF | `XLE`, `XLV`, `XLF`, `XLRE`, `XLP`, `XLY`, `XLI`, `XLB` |

**ECOS API 시리즈:**
| 지표 | stat_code | item_code1 | 주기 |
|---|---|---|---|
| 소비자물가지수 | `901Y009` | `0` (총지수) | 월별 |
| 기준금리 | `722Y001` | `0101000` | 월별 |
| M2 광의통화 | `101Y003` | `BBGA00` | 월별 |
| 수출액 | `403Y003` | `1000` | 월별 |
| 수입액 | `403Y003` | `2000` | 월별 |

### news.json 구조

5 카테고리 × 5기사 = 25개 뉴스 노드:

| 카테고리 | ID | RSS URL | 10NeAlg 키워드 (영어 매칭) |
|---|---|---|---|
| 정치 | `politics` | Google News KR 정치 | election, policy, diplomatic, sanction, government, ... |
| 경제 | `economy_news` | Google News KR 비즈니스 | rate, inflation, earnings, merger, trade, tariff, ... |
| IT/과학 | `tech` | Google News KR 기술 | AI, semiconductor, chip, quantum, blockchain, ... |
| 사회 | `society` | Google News KR 사회 | regulation, lawsuit, investigation, health, climate, ... |
| 세계 | `world` | Google News KR 국제 | war, invasion, escalation, NATO, Ukraine, geopolitical, ... |

### 10NeAlg 스코어링 파이프라인

```
[1] fetch_all_rss()        → 영어 RSS 7개 소스 (BBC, CNBC, NYT, Reuters 등)
[2] fetch_google_trends()  → US + KR 트렌드 키워드
[3] normalize_items()      → 정규화
[4] filter_items()         → 트렌드 키워드 매칭 필터
[5] group_items()          → Union-Find 중복 그룹화
[6] compute_final_scores() → CORE(≥5) / SECONDARY(3~4) 분류, score 1~10

한국 기사 스코어링:
  base_score = 1
  + 한국어 HIGH 임팩트 키워드 매칭 (긴급, 비상, 위기, 붕괴 등) → +2
  + 한국어 MID 임팩트 키워드 매칭 (조원, 억달러, 폭락 등) → +1
  + 영어 임팩트 키워드 매칭 (billion, crash, crisis 등) → +1
  + 10NeAlg CORE 그룹 키워드 오버랩 → 점수 상속
  최종: clamp(1, 10)
```

**10NeAlg가 없을 때** (`--no-alg` 또는 import 실패): base_score=1 + 한국어 임팩트 키워드만으로 스코어링. graceful degradation.

---

## WebView / IPC 시스템

3개의 독립 WKWebView, 5개의 ObjC 핸들러 클래스.

### 핸들러 클래스 상세

| 클래스 | 메시지 이름 | 프로토콜 | 데이터 형식 | 처리 |
|---|---|---|---|---|
| `CountrySelectionHandler` | `countrySelect` | `WKScriptMessageHandler` | `{country:"kr", name_kr:"대한민국"}` | `gWebViewVisible=false` → 3D 씬 전환 |
| `RefreshNewsHandler` | `refreshNews` | `WKScriptMessageHandler` | (빈 메시지) | `triggerNewsFetch()` + wave |
| `DetailNavHandler` | `navToNode` | `WKScriptMessageHandler` | `{id:"cpi"}` | 해당 노드 fly-to |
| `WebViewUIDelegate` | - | `WKUIDelegate` | JS confirm()/alert() | macOS 다이얼로그 표시 |
| `SettingsUpdateHandler` | `settingsUpdate` | `WKScriptMessageHandler` | `{"key":"layout.spreadDeg","value":26}` | config.json 쓰기 |

### WebView별 상세

**1. country_select.html — 국가 선택 (초기 전체화면)**
- 앱 시작 시 `[contentView addSubview:webView]`로 표시
- 국가 선택 후 `countrySelected = YES` → `gWebViewVisible = false` → WebView 제거 → `gSceneFadeIn` 0→1 페이드인
- `M` 키로 다시 표시 가능 (`gReturnToMap = true`)

**2. viewer.html — 상세 정보 패널 (우측 45%)**
- 노드 더블클릭 시 열림: `detailWebView.frame = NSMakeRect(width*0.55, 0, width*0.45, height)`
- `focused_node.json`을 300ms 폴링 → `isNews` 필드로 경제/뉴스 분기 → economy.json 또는 news.json에서 데이터 로드
- **경제 모드**: description_kr, hidden_meaning_kr, action_hint_kr, reliability (별점 게이지), sources (링크), related (클릭 네비게이션)
- **뉴스 모드**: 헤드라인, 원문 링크, score 표시, 다음 갱신 타이머 (news_status.json 폴링)
- refresh 버튼: `webkit.messageHandlers.refreshNews.postMessage('')`
- 관련 노드 클릭: `webkit.messageHandlers.navToNode.postMessage({id: nodeId})`

**3. settings.html — 인앱 설정 패널 (좌측 max 320px)**
- `,` 키로 토글: `settingsWebView.frame = NSMakeRect(0, 0, min(320, width*0.3), height)`
- config.json을 XHR sync로 읽어 초기값 세팅
- 슬라이더/입력 변경 시: `webkit.messageHandlers.settingsUpdate.postMessage(JSON.stringify({key, value}))`
- 설정 항목 4개 섹션:
  - **Layout**: polygon(select), spreadDeg, rMin, rMax, polygonRadius
  - **Camera**: spinSpeed, pitchSway, flyDuration, camOffsetX/Y/Z, motherZoom
  - **Auto Update**: economy_interval_min, news_interval_min
  - **Labels**: baseScaleMul, branchScaleMul

**설정 반영 경로:**
```
슬라이더 변경
  → settingsUpdate JS 메시지
  → SettingsUpdateHandler.settingsJSON에 저장
  → main.mm 메인 루프에서 JSON 파싱
  → config.json의 해당 키 업데이트 (section.field → cj[section][field])
  → ConfigWatcher가 0.75초 내에 감지
  → gCfg = loadConfig() 호출
  → 다음 프레임부터 새 설정 반영
```

### IPC 파일 상세

| 파일 | 방향 | 쓰기 주체 | 읽기 주체 | 형식 | 갱신 빈도 |
|---|---|---|---|---|---|
| `focused_node.json` | 3D → HTML | main.mm `writeFocusedIPC()` | viewer.html (300ms 폴링) | `{"id":"gdp","categoryIdx":0,"branchIdx":0,"isNews":false}` | 노드 클릭 시 |
| `news_status.json` | 3D → HTML | main.mm `writeNewsStatus()` | viewer.html (1s 폴링) | `{"nextUpdate":1800,"isRefreshing":false,"lastUpdate":"..."}` | 매 프레임 |
| `config.json` | 양방향 | settings.html / Shift+1~4 / 수동 편집 | main.mm (ConfigWatcher 0.75s) | 전체 앱 설정 | 설정 변경 시 |

---

## config.json 설정 전체 레퍼런스

```jsonc
{
  // ── 레거시 노드 이름 (하위 호환) ──
  "nodeNames": { "0": "NAME", ... },  // 인덱스 → 라벨 매핑 (없으면 "NODE N")
  "groupTitle": "EPSTEIN NETWORK",     // far-zoom 클러스터 타이틀

  // ── 하이라이트 / 리더라인 ──
  "highlight": {
    "enabled": true,             // 포커스 노드↔라벨 연결선 표시 여부
    "alpha": 0.28,               // 리더라인 불투명도
    "endUpOffset": 0.03,         // 라벨쪽 끝점 위쪽 오프셋
    "endFwdOffset": 0.01,        // 라벨쪽 끝점 카메라 방향 오프셋
    "startFwdOffset": 0.02       // 노드쪽 시작점 카메라 방향 오프셋
  },

  // ── 라벨 크기 ──
  "labels": {
    "baseScaleMin": 0.09,        // 카테고리 라벨 최소 크기
    "baseScaleMax": 0.22,        // 카테고리 라벨 최대 크기
    "baseScaleMul": 1.0,         // 카테고리 라벨 크기 배율
    "branchScaleMul": 0.62,      // 브랜치 라벨 크기 배율 (base × 이 값)
    "branchScaleMin": 0.055,     // 브랜치 라벨 최소 크기
    "branchScaleMax": 0.14       // 브랜치 라벨 최대 크기
  },

  // ── 레이아웃 (레거시: branchLayout) ──
  "branchLayout": {
    "branchesPerParent": 6,      // (레거시, layout 섹션으로 이전됨)
    "spreadDeg": 26,
    "rMin": 1.4,
    "rMax": 3.8
  },

  // ── 레이아웃 (현재) ──
  "layout": {
    "polygon": "auto",           // "auto" = 데이터 카테고리 수 | 3~8 = 강제 N각형
    "spreadDeg": 26,             // 브랜치 부채꼴 기본 각도 (도). 실제값 = spreadDeg × brCnt/6
    "rMin": 1.4,                 // 브랜치 최소 반경 (폴리곤 정점 기준)
    "rMax": 3.8,                 // 브랜치 최대 반경
    "polygonRadius": 5.0         // 폴리곤 정점 배치 반경 (센터에서의 거리)
  },

  // ── 카메라 ──
  "camera": {
    "initYaw": 0.45,             // 초기 yaw (라디안)
    "initPitch": 0.55,           // 초기 pitch (라디안)
    "initDist": 16.0,            // 초기 거리
    "spinSpeed": 0.15,           // 자동 회전 속도 (rad/s). 0 = 정지
    "pitchSway": 0.03,           // pitch sway 진폭 (TOP 모드에서 sin(t×0.6)×이 값)
    "flyDuration": 0.85,         // fly-to 애니메이션 시간 (초)
    "camOffsetX": 0.0,           // 카메라 X 바이어스 (orbit 위에 추가)
    "camOffsetY": 0.0,           // 카메라 Y 바이어스
    "camOffsetZ": 0.0,           // 카메라 Z 바이어스
    "maxDist": 120,              // 스크롤 줌아웃 최대 거리
    "exitFocusDist": 60,         // 이 거리 이상 줌아웃 시 포커스 자동 해제
    "motherZoom": 45             // 이 거리 이상에서 far-zoom dissolve (노드→타이틀)
  },

  // ── API 키 ──
  "fred_api_key": "",            // FRED API 키. 비어있으면 거시경제 스킵
  "ecos_api_key": "",            // ECOS API 키. 비어있으면 한국은행 스킵

  // ── 자동 업데이트 주기 ──
  "auto_update": {
    "economy_interval_min": 30,  // 경제 데이터 갱신 주기 (분). 양쪽 스크립트가 참조
    "news_interval_min": 10      // 뉴스 갱신 주기 (분)
  },

  // ── 뷰 프리셋 (1~4 슬롯) ──
  "viewPresets": {
    "D": { ... },                // 기본 프리셋 (코드 내 하드코딩 참조용)
    "1": {
      "yaw": 0.45,              // 카메라 yaw
      "pitch": 0.55,            // 카메라 pitch
      "dist": 16.0,             // 카메라 거리
      "viewMode": 0,            // 0=TOP, 1=SIDE, 2=PERP
      "note": "경제 맵 기본"      // 사람 읽기용 메모
    }
  }
}
```

---

## 파일 상세 레퍼런스

### C++ / Objective-C++ (앱 본체)

| 파일 | 줄 수 | 역할 | 핵심 내용 |
|---|---|---|---|
| `main.mm` | 2643 | 메인 앱 전체. OpenGL + GLFW + Cocoa + WebKit 단일 파일 | ObjC 핸들러 5개, GLSL 셰이더 4세트, orbit camera, fly-to, electric pulse, photon wave, 비트맵/라인스트로크 이중 폰트, 노드 물리, mtime 감시, JSON IPC |
| `cluster_layout.h` | ~200 | 동적 N각형 레이아웃 엔진 | `ClusterLayout` 구조체 (쿼리 헬퍼 8개), `buildCluster()` 함수, `NNode` 구조체 정의 |
| `config.h` | ~250 | 앱 설정 파서 + 핫리로드 감시자 | `PikasoConfig` (30+ 필드), `ViewPreset`, `loadConfig()`, `ConfigWatcher` (filesystem::last_write_time 0.75s 폴링) |
| `econ_data.h` | ~190 | economy.json 파서 | `EconSource`, `EconReliability`, `EconBranch` (description/hidden_meaning/action_hint + value/trend + sources + reliability + related), `EconCategory`, `EconData`, `loadEconData()` |
| `news_data.h` | ~140 | news.json 파서 | `NewsBranch` (score 1~10, sources[], matched_keywords[]), `NewsCategory`, `NewsData`, `loadNewsData()` |
| `bitmapFont.h` | ~380 | stb_truetype 비트맵 폰트 | 동적 글리프 베이킹 (요청 시 새 글리프를 아틀라스에 추가), AppleSDGothicNeo (한글 시스템 폰트), `appendText()` → 9-float 쿼드 생성, `flushAtlas()` → GPU 업로드 |
| `engFont.h` | ~390 | 영문 라인스트로크 폰트 데이터 | 각 ASCII 문자의 벡터 패스 (이동/선분 명령 배열) |
| `korFont.h` | ~430 | 한글 라인스트로크 폰트 데이터 | 한글 자모 벡터 패스 |
| `numspecFont.h` | ~80 | 숫자+특수문자 라인스트로크 | 0-9, %, $, +, -, . 등 |

### main.mm 내부 구조 (섹션별)

```
[1-30]       #include / #import (11개 헤더)
[32-127]     ObjC 핸들러 클래스 5개
               CountrySelectionHandler  — NSDictionary body, countryId/countryNameKr
               RefreshNewsHandler       — BOOL refreshRequested
               DetailNavHandler         — NSString* navId, BOOL navPending
               WebViewUIDelegate        — JS confirm() → NSAlert runModal
               SettingsUpdateHandler    — NSString* settingsJSON, BOOL updatePending
[128-144]    전역 상태 플래그
               gWebViewVisible, gSettingsVisible, gDetailVisible, gDetailClose
               gSceneFadeIn, gReturnToMap, gUseBitmapFont
[145-195]    유틸리티 함수
               asciiOnly()  — UTF-8 → ASCII (TRON 대문자) 변환
               clampf(), clampi()
               frand() — mt19937 기반 난수
[196-275]    카메라 전역 변수
               gW/gH, gYaw/gPitch/gDist, gDragging
               gViewMode (0=TOP/1=SIDE/2=PERP), gPitchTarget
               gFocusIdx, gFocusTarget, gDefaultTarget
               gFlyActive/gFlyT/gFlyDur, start/goal 벡터
               gFlyInterpolateCam, gFlyStartYaw/GoalYaw 등
               gPresetSavePending, gPresetSaveKey
[275-335]    IPC 함수
               clearFocus()       — 포커스 해제 + focused_node.json 클리어
               writeFocusedIPC()  — {id, categoryIdx, branchIdx, isNews}
               writeNewsStatus()  — {nextUpdate, isRefreshing}
               triggerNewsFetch() — NSTask로 fetch_news.py 실행
[336-407]    key_callback()
               ESC → 설정닫기 / 상세닫기
               M → gReturnToMap
               F → 폰트 토글
               V → 뷰모드 순환
               1-4 → 프리셋 로드 (fly-to)
               Shift+1-4 → 프리셋 저장
               , → 설정 패널 토글
[408-463]    scroll_callback() + 셰이더 유틸리티
               compileShader(), linkProgram()
[465-563]    GLSL 셰이더 소스 코드
               kVS (fog + wave + aSize), kFS, kFS_POINTS (원형 smoothstep)
               kVS_GRID, kFS_GRID (TRON 네온 그리드)
[564-850]    레거시/미사용 함수들
               loadPPM_P6, imageToNodes, sampleLife, randColor, flowField 등
[850-940]    WKWebView 3개 생성
               country_select (webView) → countryHandler + allowFileAccess
               detail viewer (detailWebView) → detailNav + refreshHandler + UIDelegate
               settings (settingsWebView) → settingsHandler + allowFileAccess
[940-1100]   OpenGL 리소스 생성
               셰이더 컴파일/링크 (progLines, progPoints, progGrid)
               VAO/VBO 7세트 (포인트, 라인, 라벨, 리더라인, 파티클, 그리드, 비트맵폰트)
               bitmapFont.init() — AppleSDGothicNeo.ttc 48px
[1100-1400]  데이터 로드 + 클러스터 빌드
               economy.json → econData → econCL = buildCluster(numCats, branchCounts, ...)
               news.json → gNews → newsCL = buildCluster(...)
               nodeEcon[] 메타데이터 배열 구축
               reloadNewsInPlace 람다 정의
               파티클 초기화 (PARTICLE_COUNT개, 반경 5~55)
               newsNextUpdate, newsWaveT 초기화
[1400-1560]  메인 루프 — 입력 처리
               국가 선택 핸들링, 노드 클릭 (ray picking: screen→NDC→ray→최근접)
               상세 패널 열기/닫기, 설정 패널 토글
               설정 업데이트 JSON 파싱 → config.json 쓰기
               HTML 네비게이션 (navToNode), M키 복귀
[1560-1750]  메인 루프 — 타이머/갱신
               config 핫리로드, 프리셋 저장
               뉴스: wave tick, 자동 fetch, mtime 폴링, status.json, 수동 refresh
               far-zoom dissolve (gMotherBlend)
[1750-1890]  메인 루프 — 카메라 & 물리
               fly-to 보간 (easeInOut)
               pitch 부드러운 lerp
               자동 카메라 drift (spin + sway)
               센터 노드 위치 고정
               노드 글로우 타이머 틱
[1890-2070]  메인 루프 — 버퍼 리빌드
               포인트 버퍼: pos + color + glow overlay + sizeScale
               라인 버퍼: 전기 효과 (트리 분류 → 12-seg pulse) + dim 엣지
               GPU 업로드
[2070-2375]  메인 루프 — 라벨 빌드
               MVP 계산, orbit camera 수식
               빌보드 camRight/camUp 추출 + 방향 안정화
               HUD (줌 + 모드)
               노드 라벨 (baseScale/branchScale, 포커스 dissolve)
               포커스: value+trend, time_horizon
               far-zoom: 클러스터 타이틀
               엣지 라벨 (인접 노드 번호)
[2375-2620]  메인 루프 — 렌더링
               Grid (additive blend, depth mask off)
               Particles (additive blend, fog 0.012)
               Lines + 전기 효과 (alpha blend)
               Leader-lines (depth off)
               Text glow (additive, lineWidth=4) + stroke (alpha, lineWidth=2)
               Bitmap text (텍스처 쿼드)
               Points + wave (alpha blend, depth on)
               swapBuffers
[2620-2643]  정리 (glDelete*, glfwTerminate)
```

### HTML / WebView

| 파일 | 줄 수 | 역할 | 기술 |
|---|---|---|---|
| `country_select.html` | ~560 | 초기 국가 선택 화면 | TRON 다크 UI, CSS 애니메이션, `webkit.messageHandlers.countrySelect` |
| `viewer.html` | ~1090 | 노드 상세 정보 패널 | focused_node.json 300ms 폴링, economy/news.json XHR, 신뢰도 별점, related 클릭 네비게이션, 뉴스 타이머, Noto Sans KR 구글폰트 |
| `settings.html` | ~330 | 인앱 설정 UI | range/number/select 입력, 실시간 값 표시, config.json 초기 로드, `webkit.messageHandlers.settingsUpdate`, RESET 버튼 |

### Python (데이터 파이프라인)

| 파일 | 줄 수 | 역할 | 의존성 |
|---|---|---|---|
| `fetch_economy.py` | ~400 | 경제 데이터 자동 업데이터 | yfinance(필수), fredapi(선택), ecos_api.py(선택) |
| `fetch_news.py` | ~410 | 뉴스 데이터 자동 업데이터 | urllib(표준), xml.etree(표준), 10NeAlg(선택) |
| `ecos_api.py` | ~200 | 한국은행 ECOS Open API 래퍼 | urllib(표준) — 외부 패키지 불필요 |
| `pikaso_settings.py` | ~1700 | 독립 웹 UI 설정 도구 | http.server(표준), 앱과 별도 실행, localhost:9090 |

**fetch 스크립트 실행 모드:**
```
fetch_*.py              # 일회성 실행 (cron/launchd에 적합)
fetch_*.py --watch      # config.json 주기에 따라 무한 루프
fetch_news.py --no-alg  # 10NeAlg 없이 기본 RSS + 한국어 키워드 스코어링만
```

### 셸 스크립트

| 파일 | 역할 | 인자 |
|---|---|---|
| `start_updates.sh` | 두 fetch 스크립트 백그라운드 PID 관리 | `[all\|economy\|news\|stop\|status]` |

**PID 관리:** `logs/economy_update.pid`, `logs/news_update.pid` 파일로 추적. `kill -0`으로 생존 확인.

### 라이브러리 (`lib/`)

| 경로 | 유형 | 용도 |
|---|---|---|
| `lib/glfw/` | pre-built (ARM64 + Universal) | 윈도우 생성, OpenGL 컨텍스트, 입력 이벤트 |
| `lib/glad/` | 생성된 소스 | OpenGL 3.3 Core 함수 포인터 로더 (`glad.c` 컴파일 필요) |
| `lib/glm/` | header-only | `glm::vec3`, `glm::mat4`, `glm::perspective`, `glm::lookAt` 등 수학 |
| `lib/nlohmann/json.hpp` | header-only | JSON 파싱/직렬화. config.h, econ_data.h, news_data.h에서 사용 |
| `lib/stb_truetype.h` | header-only | TrueType 글리프 래스터라이저. bitmapFont.h에서 `#define STB_TRUETYPE_IMPLEMENTATION` |

### 기타 파일

| 파일 | 역할 |
|---|---|
| `P_Chaos.cpp` | 아카이브 — 이전 카오스 시각화 프로토타입 (미사용) |
| `P_Tron.cpp` | 아카이브 — 이전 TRON 스타일 프로토타입 (미사용) |
| `test_font.cpp` / `test_bake.cpp` | 비트맵 폰트 베이킹 단위 테스트 유틸리티 |
| `.pikaso_apikeys.json` | pikaso_settings.py용 API 키 별도 저장 |
| `.pikaso_presets.json` | pikaso_settings.py용 프리셋 데이터 |
| `CMakeLists.txt` | CMake 빌드 설정 (미사용, Makefile 권장) |
| `Makefile` | `clang++ -std=c++17 -O2 -arch arm64`. 의존성: config.h, cluster_layout.h, 폰트 헤더 3개, econ_data.h, news_data.h |
| `tortoise-tts/` | TTS 음성 합성 관련 디렉토리 (향후 기능) |

---

## 구현 완료 기능

| 기능 | 상태 | 핵심 파일 | 설명 |
|---|---|---|---|
| 뉴스 알고리즘 통합 | **완료** | fetch_news.py, news_data.h, main.mm (kVS) | 10NeAlg score(1~10) → vertex shader aSize → 노드 크기 0.6x~1.6x |
| 노드 레이아웃 자율화 | **완료** | cluster_layout.h, main.mm | ClusterLayout + buildCluster(). 하드코딩 BASE_N=6 완전 제거, N=1~8+ 자동 처리 |
| 인앱 설정 패널 | **완료** | settings.html, main.mm (SettingsUpdateHandler) | `,` 키 토글, 실시간 config.json 반영, ConfigWatcher 핫리로드 |
| 뷰 프리셋 시스템 | **완료** | config.h (ViewPreset), main.mm (key_callback) | 1~4 로드 (yaw/pitch/dist fly-to 보간), Shift+1~4 저장 → config.json |
| ECOS 한국 데이터 | **완료** | ecos_api.py, fetch_economy.py, economy.json | CPI, 기준금리, M2, 수출, 수입 5개 시리즈. urllib만 사용 |

---

## 향후 과제

- 브랜치 과다(15+) 시 2-ring 레이아웃 옵션
- economy.json 런타임 핫리로드 (현재는 뉴스만)
- 10NeAlg GDELT 실시간 스트림 연동
- 다국가 지원 (현재 한국 전용, country_select.html 존재하지만 데이터는 KR만)
- 경제 지표 간 상관관계 시각화 (엣지 가중치 / 두께)
- TTS 음성 브리핑 (`tortoise-tts/` 디렉토리 존재)
- 노드 물리 시뮬레이션 개선 (현재 위치 고정, 물리 미사용)
