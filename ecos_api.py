#!/usr/bin/env python3
"""ecos_api.py — 한국은행 ECOS Open API 래퍼

ECOS(Economic Statistics System) API를 통해 한국 경제 지표를 조회합니다.

API 키 발급: https://ecos.bok.or.kr → 회원가입 → 마이페이지 → 인증키 발급

사용법:
  from ecos_api import fetch_ecos_indicators
  data = fetch_ecos_indicators("YOUR_API_KEY")
  # data = {"kr_cpi": {"value": "...", "trend": "up"}, ...}
"""

import json, datetime
from urllib.request import urlopen, Request
from urllib.error import URLError, HTTPError

ECOS_BASE = "https://ecos.bok.or.kr/api/StatisticSearch"

# ──────────────────────────────────────────────
# ECOS 시리즈 정의
# ──────────────────────────────────────────────
# 각 항목: (branch_id, stat_code, item_code1, item_code2, name_kr, format_fn)
# ECOS API 파라미터: /서비스명/인증키/요청유형/언어/시작건수/종료건수/통계표코드/주기/검색시작일/검색종료일/통계항목코드1/통계항목코드2

ECOS_SERIES = [
    {
        "id": "kr_cpi",
        "stat_code": "901Y009",      # 소비자물가지수(2020=100)
        "item_code1": "0",            # 총지수
        "item_code2": "",
        "cycle": "M",                 # 월별
        "name": "소비자물가지수",
        "name_en": "KR CPI",
        "format": lambda v, p: f"{v:.1f} (2020=100, 전월 {p:.1f})",
    },
    {
        "id": "kr_base_rate",
        "stat_code": "722Y001",       # 한국은행 기준금리
        "item_code1": "0101000",      # 기준금리
        "item_code2": "",
        "cycle": "M",
        "name": "한국은행 기준금리",
        "name_en": "BOK Base Rate",
        "format": lambda v, p: f"{v:.2f}% (전월 {p:.2f}%)",
    },
    {
        "id": "kr_m2",
        "stat_code": "101Y003",       # M2 (광의통화)
        "item_code1": "BBGA00",       # M2
        "item_code2": "",
        "cycle": "M",
        "name": "M2 광의통화",
        "name_en": "M2 Money Supply",
        "format": lambda v, p: f"{v/10000:.1f}조원 (전월대비 {(v-p)/p*100:+.2f}%)" if p else f"{v/10000:.1f}조원",
    },
    {
        "id": "kr_exports",
        "stat_code": "403Y003",       # 수출입 총괄
        "item_code1": "1000",         # 수출 총계
        "item_code2": "",
        "cycle": "M",
        "name": "수출액",
        "name_en": "KR Exports",
        "format": lambda v, p: f"${v/100:.0f}억달러 (전월 ${p/100:.0f}억)" if p else f"${v/100:.0f}억달러",
    },
    {
        "id": "kr_imports",
        "stat_code": "403Y003",       # 수출입 총괄
        "item_code1": "2000",         # 수입 총계
        "item_code2": "",
        "cycle": "M",
        "name": "수입액",
        "name_en": "KR Imports",
        "format": lambda v, p: f"${v/100:.0f}억달러 (전월 ${p/100:.0f}억)" if p else f"${v/100:.0f}억달러",
    },
]


def _ecos_fetch(api_key, stat_code, cycle, item_code1, item_code2="",
                start_date=None, end_date=None, count=5):
    """ECOS API 단일 호출 → [(date, value), ...]"""
    if not end_date:
        end_date = datetime.datetime.now().strftime("%Y%m")
    if not start_date:
        # 6개월 전부터
        d = datetime.datetime.now() - datetime.timedelta(days=200)
        start_date = d.strftime("%Y%m")

    # /서비스명/인증키/요청유형/언어/시작건수/종료건수/통계표코드/주기/시작일/종료일/항목1/항목2
    parts = [
        ECOS_BASE,
        api_key,
        "json",
        "kr",
        "1",
        str(count),
        stat_code,
        cycle,
        start_date,
        end_date,
        item_code1,
    ]
    if item_code2:
        parts.append(item_code2)

    url = "/".join(parts)

    try:
        req = Request(url, headers={"User-Agent": "Mozilla/5.0 Pikaso/1.0"})
        with urlopen(req, timeout=10) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except (URLError, HTTPError) as e:
        print(f"  [ECOS] HTTP 오류 ({stat_code}): {e}")
        return []
    except json.JSONDecodeError as e:
        print(f"  [ECOS] JSON 파싱 오류 ({stat_code}): {e}")
        return []

    # 에러 체크
    if "StatisticSearch" not in data:
        err = data.get("RESULT", {})
        code = err.get("CODE", "?")
        msg = err.get("MESSAGE", "Unknown error")
        print(f"  [ECOS] API 오류 ({stat_code}): [{code}] {msg}")
        return []

    rows = data["StatisticSearch"].get("row", [])
    results = []
    for row in rows:
        date_str = row.get("TIME", "")
        val_str = row.get("DATA_VALUE", "")
        try:
            val = float(val_str)
            results.append((date_str, val))
        except (ValueError, TypeError):
            continue

    return results


def _trend(current, prev, threshold_pct=0.3):
    """변화율 기반 trend 판단"""
    if current is None or prev is None or prev == 0:
        return "stable"
    pct = (current - prev) / abs(prev) * 100
    if pct > threshold_pct:
        return "up"
    elif pct < -threshold_pct:
        return "down"
    return "stable"


def fetch_ecos_indicators(api_key):
    """ECOS에서 모든 한국 경제 지표 조회 → dict[branch_id] = {value, trend}"""
    if not api_key:
        return {}

    results = {}
    print(f"  [ECOS] API 키 확인 → 한국 경제 지표 조회 시작")

    for series in ECOS_SERIES:
        sid = series["id"]
        try:
            data = _ecos_fetch(
                api_key,
                series["stat_code"],
                series["cycle"],
                series["item_code1"],
                series.get("item_code2", ""),
            )
            if len(data) < 2:
                print(f"  [ECOS] {sid}: 데이터 부족 ({len(data)}건)")
                continue

            # 최신값과 이전값
            current_date, current_val = data[-1]
            prev_date, prev_val = data[-2]

            value_str = series["format"](current_val, prev_val)
            trend = _trend(current_val, prev_val, threshold_pct=0.3)

            results[sid] = {
                "value": value_str,
                "trend": trend,
                "date": current_date,
            }
            print(f"  ✅ [{sid}] {series['name']}: {value_str} ({trend})")

        except Exception as e:
            print(f"  [ECOS] {sid} 오류: {e}")
            continue

    return results


# ──────────────────────────────────────────────
# Standalone 테스트
# ──────────────────────────────────────────────
if __name__ == "__main__":
    import sys
    from pathlib import Path

    config_path = Path(__file__).parent / "config.json"
    api_key = ""
    try:
        with open(config_path) as f:
            cfg = json.load(f)
        api_key = cfg.get("ecos_api_key", "")
    except Exception:
        pass

    if not api_key:
        print("ECOS API 키가 없습니다.")
        print("config.json에 \"ecos_api_key\": \"발급받은키\" 추가 후 재실행하세요.")
        print("키 발급: https://ecos.bok.or.kr → 마이페이지 → 인증키 신청")
        sys.exit(1)

    print(f"\n{'='*50}")
    print(f"ECOS 한국 경제 지표 조회")
    print(f"{'='*50}\n")

    data = fetch_ecos_indicators(api_key)
    print(f"\n총 {len(data)}개 지표 조회 완료")
    for k, v in data.items():
        print(f"  {k}: {v['value']} [{v['trend']}]")
