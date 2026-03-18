#!/usr/bin/env python3
"""
fetch_news.py — Google News RSS → news.json (10NeAlg 스코어링 통합)

흐름:
  1. 한국 카테고리별 RSS 수집 (정치/경제/IT/사회/세계)
  2. 10NeAlg 파이프라인으로 영어 피드 수집 + 스코어링
  3. 한국 기사마다 로컬 스코어 계산:
       - 한국어 임팩트 키워드 매칭
       - 10NeAlg CORE/SECONDARY 그룹과 키워드 오버랩 → 점수 상속
  4. 카테고리별 score 내림차순 정렬 후 news.json 저장

Usage:
    python3 fetch_news.py            # 일회성
    python3 fetch_news.py --watch    # 주기 반복 (config.json 참조)
    python3 fetch_news.py --no-alg   # 10NeAlg 없이 기본 RSS만
"""

import json
import os
import sys
import re
import time as _time_module
from datetime import datetime, timedelta
from urllib.request import urlopen, Request
from xml.etree import ElementTree as ET

# ─── 10NeAlg 경로 추가 ───
PIKASO_DIR = os.path.dirname(os.path.abspath(__file__))
NEALG_DIR  = os.path.join(os.path.dirname(PIKASO_DIR), "10NeAlg")
sys.path.insert(0, NEALG_DIR)

# 10NeAlg import (없으면 graceful degradation)
NEALG_AVAILABLE = False
# 10NeAlg 없을 때 사용할 기본 상수
class _DefaultCfg:
    SCORE_CORE_THRESHOLD  = 5
    SCORE_SECONDARY_MIN   = 3
nealg_cfg = _DefaultCfg()

try:
    from pipeline.fetcher    import fetch_all_rss, fetch_google_trends
    from pipeline.normalizer import normalize_items
    from pipeline.filters    import filter_items
    from pipeline.grouper    import group_items
    from pipeline.scorer     import compute_final_scores
    import config as nealg_cfg
    NEALG_AVAILABLE = True
    print("[10NeAlg] 파이프라인 로드 성공")
except ImportError as e:
    print(f"[10NeAlg] 로드 실패 (기본 RSS 모드): {e}")

# ─── 한국 카테고리 피드 ───
FEEDS = [
    {
        "id": "politics",
        "name": "POLITICS",
        "name_kr": "정치",
        "summary_3d": "POLITICAL NEWS",
        "color": [0.65, 0.20, 0.85],
        "url": "https://news.google.com/rss/topics/CAAqIQgKIhtDQkFTRGdvSUwyMHZNRFZ4ZERBU0FtdHZLQUFQAQ?hl=ko&gl=KR&ceid=KR:ko",
        "alg_keywords": ["election", "policy", "diplomatic", "sanction", "government",
                          "parliament", "president", "congress", "summit", "alliance",
                          "nuclear", "ceasefire", "military", "protest", "vote"],
    },
    {
        "id": "economy_news",
        "name": "BIZ",
        "name_kr": "경제",
        "summary_3d": "BUSINESS NEWS",
        "color": [0.85, 0.25, 0.60],
        "url": "https://news.google.com/rss/topics/CAAqJggKIiBDQkFTRWdvSUwyMHZNRGx6TVdZU0FtdHZHZ0pMVWlnQVAB?hl=ko&gl=KR&ceid=KR:ko",
        "alg_keywords": ["rate", "inflation", "central bank", "earnings", "merger",
                          "trade", "tariff", "gdp", "debt", "bond", "stock", "market",
                          "recession", "unemployment", "jobs", "economy", "bank",
                          "acquisition", "interest", "finance", "currency"],
    },
    {
        "id": "tech",
        "name": "TECH",
        "name_kr": "IT/과학",
        "summary_3d": "TECH & SCIENCE",
        "color": [0.20, 0.80, 0.85],
        "url": "https://news.google.com/rss/search?q=IT+%EA%B3%BC%ED%95%99+%EA%B8%B0%EC%88%A0&hl=ko&gl=KR&ceid=KR:ko",
        "alg_keywords": ["artificial intelligence", "semiconductor", "chip", "cyberattack",
                          "quantum", "blockchain", "cryptocurrency", "bitcoin", "software",
                          "technology", "data", "startup", "cloud", "robot", "space"],
    },
    {
        "id": "society",
        "name": "SOCIETY",
        "name_kr": "사회",
        "summary_3d": "SOCIAL NEWS",
        "color": [0.55, 0.35, 0.80],
        "url": "https://news.google.com/rss/search?q=%EC%82%AC%ED%9A%8C+%EC%82%AC%EA%B1%B4&hl=ko&gl=KR&ceid=KR:ko",
        "alg_keywords": ["regulation", "lawsuit", "investigation", "probe", "crisis",
                          "health", "environment", "climate", "carbon", "renewable",
                          "safety", "accident", "scandal", "corruption"],
    },
    {
        "id": "world",
        "name": "WORLD",
        "name_kr": "세계",
        "summary_3d": "INTERNATIONAL",
        "color": [0.75, 0.15, 0.70],
        "url": "https://news.google.com/rss/topics/CAAqJggKIiBDQkFTRWdvSUwyMHZNRGx1YlY4U0FtdHZHZ0pMVWlnQVAB?hl=ko&gl=KR&ceid=KR:ko",
        "alg_keywords": ["war", "invasion", "escalation", "blockade", "embargo",
                          "nato", "ukraine", "middle east", "asia pacific", "geopolitical",
                          "refugee", "coup", "civil war", "peace", "treaty"],
    },
]

# ─── 한국어 임팩트 키워드 (점수 +1~2) ───
KR_IMPACT_HIGH = [
    "긴급", "비상", "위기", "붕괴", "전쟁", "침공", "폭발", "테러",
    "역대급", "사상 최", "최초", "기록", "충격", "급락", "급등",
    "파산", "경보", "계엄", "탄핵", "재난",
]
KR_IMPACT_MID = [
    "조 원", "억 달러", "대규모", "대폭", "폭락", "폭등",
    "논란", "수사", "구속", "기소", "판결", "합의", "분쟁",
]
EN_IMPACT = [
    "billion", "trillion", "record", "crash", "surge", "historic",
    "unprecedented", "emergency", "collapse", "war", "crisis", "ban",
]

MAX_ITEMS_PER_CATEGORY = 5
OUTPUT_FILE = os.path.join(PIKASO_DIR, "news.json")
USER_AGENT  = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"


# ──────────────────────────────────────────────
# RSS fetch (stdlib)
# ──────────────────────────────────────────────
def fetch_rss_simple(url, max_items=10):
    try:
        req  = Request(url, headers={"User-Agent": USER_AGENT})
        data = urlopen(req, timeout=15).read()
        root = ET.fromstring(data)
    except Exception as e:
        print(f"  [WARN] RSS 실패: {e}", file=sys.stderr)
        return []
    items = []
    for el in root.findall('.//item'):
        if len(items) >= max_items:
            break
        title    = (el.findtext('title')   or '').strip()
        link     = (el.findtext('link')    or '').strip()
        pub_date = (el.findtext('pubDate') or '').strip()
        src_el   = el.find('source')
        source   = src_el.text.strip() if src_el is not None and src_el.text else ''
        if title:
            items.append({"title": title, "link": link, "pubDate": pub_date, "source": source})
    return items


# ──────────────────────────────────────────────
# ASCII 변환 (3D 라벨용)
# ──────────────────────────────────────────────
def ascii_slug(text, max_len=28):
    text = re.sub(r'\s*-\s*\S+$', '', text)
    chars = [c for c in text if ord(c) < 128 and c.isprintable()]
    result = ''.join(chars).strip()
    if len(result) < 3:
        return ""
    return (result[:max_len].rstrip() + "..").upper() if len(result) > max_len else result.upper()

def summary_slug(text, max_len=22):
    return ascii_slug(text, max_len) or "NEWS"


# ──────────────────────────────────────────────
# 10NeAlg 파이프라인 실행 → scored groups 반환
# ──────────────────────────────────────────────
def run_nealg_pipeline():
    """10NeAlg Stage-1 파이프라인 실행. 실패하면 빈 dict 반환."""
    if not NEALG_AVAILABLE:
        return {}, []
    try:
        print("[10NeAlg] Stage-1 파이프라인 실행 중...")
        rss_items    = fetch_all_rss()
        trend_items  = fetch_google_trends(["US", "KR"])
        rss_items    = normalize_items(rss_items)
        trend_kws    = [t.keyword for t in trend_items]
        kept         = filter_items(rss_items, trend_kws)
        groups       = group_items(kept)
        groups       = compute_final_scores(groups, trend_items, [])
        print(f"[10NeAlg] {len(rss_items)}개 기사 → {len(kept)}개 필터 통과 → {len(groups)}개 그룹")
        return groups, trend_items
    except Exception as e:
        print(f"[10NeAlg] 파이프라인 오류: {e}")
        return {}, []


# ──────────────────────────────────────────────
# 한국 기사 스코어링
# ──────────────────────────────────────────────
def score_article(title_kr: str, cat_keywords: list,
                  nealg_groups: dict, trend_items: list) -> tuple[int, list, list]:
    """
    점수(1-10), 매칭된 영어 소스 목록, 매칭 키워드 반환.

    스코어 구성:
      base          : 1
      임팩트(한/영) : +1 (mid) or +2 (high)
      10NeAlg CORE  : +3 (score≥5 그룹과 키워드 오버랩)
      10NeAlg SECOND: +1 (score 3-4 그룹과 키워드 오버랩)
      Trend 매칭    : +1
    """
    score = 1
    matched_keywords = []
    matched_sources  = []

    title_lower = title_kr.lower()

    # 한국어 임팩트
    for kw in KR_IMPACT_HIGH:
        if kw in title_kr:
            score += 2
            matched_keywords.append(kw)
            break
    else:
        for kw in KR_IMPACT_MID:
            if kw in title_kr:
                score += 1
                matched_keywords.append(kw)
                break

    # 영어 임팩트
    for kw in EN_IMPACT:
        if kw in title_lower:
            score += 1
            matched_keywords.append(kw)
            break

    # 트렌드 키워드 매칭
    for t in trend_items:
        if t.keyword and t.keyword in title_lower:
            score += 1
            matched_keywords.append(f"trend:{t.keyword}")
            break

    # 10NeAlg 그룹 오버랩 (카테고리 키워드 기반)
    best_group_score = 0
    for g in nealg_groups.values():
        # 카테고리 키워드가 그룹의 matched_keywords와 겹치는지
        overlap = set(cat_keywords) & set(g.matched_core_keywords)
        if overlap:
            if g.final_score >= nealg_cfg.SCORE_CORE_THRESHOLD:
                if g.final_score > best_group_score:
                    best_group_score = g.final_score
                    matched_sources  = list(g.sources)[:4]
                    for kw in overlap:
                        if kw not in matched_keywords:
                            matched_keywords.append(kw)
            elif g.final_score >= nealg_cfg.SCORE_SECONDARY_MIN:
                if best_group_score == 0:
                    best_group_score = g.final_score
                    matched_sources  = list(g.sources)[:2]

    if best_group_score >= nealg_cfg.SCORE_CORE_THRESHOLD:
        score += 3
    elif best_group_score >= nealg_cfg.SCORE_SECONDARY_MIN:
        score += 1

    score = min(score, 10)
    return score, matched_sources, matched_keywords[:5]


# ──────────────────────────────────────────────
# 메인 빌드
# ──────────────────────────────────────────────
def build_news_json(use_alg=True):
    now = datetime.now().strftime("%Y-%m-%dT%H:%M:%S+09:00")

    # 10NeAlg 파이프라인 실행
    nealg_groups, trend_items = {}, []
    if use_alg:
        nealg_groups, trend_items = run_nealg_pipeline()

    categories = []
    for feed in FEEDS:
        cat_id = feed["id"]
        print(f"  [{feed['name_kr']}] RSS 수집 중...")

        items = fetch_rss_simple(feed["url"], max_items=MAX_ITEMS_PER_CATEGORY * 2)
        print(f"    → {len(items)}개 기사 수집")

        branches = []
        for idx, item in enumerate(items):
            branch_id = f"news_{cat_id}_{idx:03d}"
            name_ascii = ascii_slug(item["title"]) or f"{feed['name']} {idx+1}"
            summary    = summary_slug(item["title"]) or feed["summary_3d"]

            # 스코어링
            score, sources, keywords = score_article(
                item["title"],
                feed["alg_keywords"],
                nealg_groups,
                trend_items
            )

            branches.append({
                "id":           branch_id,
                "name":         name_ascii,
                "name_kr":      item["title"],
                "summary_3d":   summary,
                "link":         item["link"],
                "source":       item["source"],
                "pubDate":      item["pubDate"],
                "value":        item["source"],
                "trend":        "stable",
                "score":        score,
                "sources":      sources,
                "matched_keywords": keywords,
            })

        # score 내림차순 정렬 후 상위 N개
        branches.sort(key=lambda b: b["score"], reverse=True)
        branches = branches[:MAX_ITEMS_PER_CATEGORY]

        print(f"    → 상위 {len(branches)}개 선택 (scores: {[b['score'] for b in branches]})")

        categories.append({
            "id":         cat_id,
            "name":       feed["name"],
            "name_kr":    feed["name_kr"],
            "summary_3d": feed["summary_3d"],
            "color":      feed["color"],
            "branches":   branches,
        })

    return {
        "version":     1,
        "title":       "NEWS MAP",
        "title_kr":    "뉴스 지도",
        "lastUpdated": now,
        "center": {
            "id":         "news_center",
            "name":       "NEWS",
            "name_kr":    "뉴스",
            "summary_3d": "KOREAN NEWS",
        },
        "categories": categories,
    }


def main(use_alg=True):
    print(f"[fetch_news] 시작 (10NeAlg: {'ON' if use_alg and NEALG_AVAILABLE else 'OFF'})")

    data  = build_news_json(use_alg=use_alg)
    total = sum(len(c["branches"]) for c in data["categories"])
    print(f"[fetch_news] 완료: {len(data['categories'])}개 카테고리, {total}개 기사")

    tmp_path = OUTPUT_FILE + ".tmp"
    try:
        with open(tmp_path, 'w', encoding='utf-8') as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        os.replace(tmp_path, OUTPUT_FILE)
        print(f"[fetch_news] → {OUTPUT_FILE}")
    except Exception as e:
        print(f"[fetch_news] 쓰기 오류: {e}", file=sys.stderr)
        if os.path.exists(tmp_path):
            os.remove(tmp_path)
        sys.exit(1)


# ──────────────────────────────────────────────
# Watch 모드
# ──────────────────────────────────────────────
def get_news_interval():
    try:
        with open(os.path.join(PIKASO_DIR, "config.json")) as f:
            cfg = json.load(f)
        return int(cfg.get("auto_update", {}).get("news_interval_min", 10))
    except Exception:
        return 10

def watch_mode(use_alg=True):
    while True:
        interval = get_news_interval()
        print(f"\n{'='*50}")
        print(f"[{datetime.now().strftime('%H:%M:%S')}] news.json 업데이트 시작")
        print(f"{'='*50}")
        try:
            main(use_alg=use_alg)
        except Exception as e:
            print(f"[!] 오류: {e}")
        next_time = datetime.now() + timedelta(minutes=interval)
        print(f"\n⏳ 다음 업데이트: {interval}분 후 ({next_time:%H:%M:%S})")
        _time_module.sleep(interval * 60)


if __name__ == "__main__":
    use_alg = "--no-alg" not in sys.argv
    if "--watch" in sys.argv:
        interval = get_news_interval()
        print(f"[News] 자동 업데이트 시작 (주기: {interval}분, 10NeAlg: {'ON' if use_alg else 'OFF'})")
        print(f"       종료: Ctrl+C\n")
        watch_mode(use_alg=use_alg)
    else:
        main(use_alg=use_alg)
