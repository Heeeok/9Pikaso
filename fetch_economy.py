#!/usr/bin/env python3
"""fetch_economy.py — economy.json 자동 업데이트

[자동 업데이트]
  - markets  : 주가지수, 채권수익률, 환율, 원자재, 암호화폐, VIX
  - sectors  : 기술/에너지/헬스케어/금융/부동산/소비재/산업재/소재

[FRED API 키 있을 때 추가]
  - macro    : GDP, CPI, 실업률, 소비자신뢰, PMI, 경기선행지수
  - policy   : 기준금리 (Fed, 한은)

FRED 무료 키 발급: https://fred.stlouisfed.org/docs/api/api_key.html
config.json에 추가: { "fred_api_key": "여기에_키" }

사용법:
  python3 fetch_economy.py
"""

import json, sys, os, tempfile, datetime, time
from pathlib import Path

try:
    import yfinance as yf
except ImportError:
    print("[!] pip install yfinance")
    sys.exit(1)

SCRIPT_DIR = Path(__file__).parent
ECON_FILE  = SCRIPT_DIR / "economy.json"
CONFIG_FILE = SCRIPT_DIR / "config.json"

# ──────────────────────────────────────────────
# FRED API (optional)
# ──────────────────────────────────────────────
def get_fred_key():
    try:
        with open(CONFIG_FILE) as f:
            cfg = json.load(f)
        return cfg.get("fred_api_key", "")
    except Exception:
        return ""

def get_ecos_key():
    try:
        with open(CONFIG_FILE) as f:
            cfg = json.load(f)
        return cfg.get("ecos_api_key", "")
    except Exception:
        return ""

def fred_latest(series_id, fred_key):
    """FRED에서 최신값과 이전값(1달 전) 가져오기"""
    try:
        from fredapi import Fred
        fred = Fred(api_key=fred_key)
        s = fred.get_series(series_id, observation_start="2023-01-01")
        s = s.dropna()
        if len(s) < 2:
            return None, None
        current = float(s.iloc[-1])
        prev    = float(s.iloc[-2])
        return current, prev
    except Exception as e:
        print(f"  [FRED] {series_id} 실패: {e}")
        return None, None

# ──────────────────────────────────────────────
# yfinance 헬퍼
# ──────────────────────────────────────────────
def yf_get(ticker, period="5d"):
    """최근값과 이전값 반환 (current, prev)"""
    try:
        h = yf.Ticker(ticker).history(period=period)
        if len(h) < 2:
            return None, None
        return float(h["Close"].iloc[-1]), float(h["Close"].iloc[-2])
    except Exception:
        return None, None

def trend_from(current, prev, threshold_pct=0.3):
    """변화율에 따라 trend 문자열 반환"""
    if current is None or prev is None or prev == 0:
        return "stable"
    pct = (current - prev) / abs(prev) * 100
    if pct > threshold_pct:
        return "up"
    if pct < -threshold_pct:
        return "down"
    return "stable"

def fmt(val, decimals=2, suffix=""):
    """소수 포맷"""
    if val is None:
        return None
    return f"{val:,.{decimals}f}{suffix}"

def fmt_int(val, suffix=""):
    if val is None:
        return None
    return f"{val:,.0f}{suffix}"

# ──────────────────────────────────────────────
# 각 branch별 fetcher
# ──────────────────────────────────────────────

def fetch_markets(fred_key):
    """금융시장 전체 — yfinance만으로 전부 처리"""
    results = {}

    # stock_index: S&P 500 + KOSPI
    sp, sp_p   = yf_get("^GSPC")
    ks, ks_p   = yf_get("^KS11")
    nq, nq_p   = yf_get("^IXIC")
    if sp:
        value = f"S&P 500: {fmt_int(sp)} / KOSPI: {fmt_int(ks)} / NASDAQ: {fmt_int(nq)}"
        trend = trend_from(sp, sp_p)
        results["stock_index"] = {"value": value, "trend": trend}

    # bond_yield: 미국 10년 / 2년
    t10, t10_p = yf_get("^TNX")
    t2,  t2_p  = yf_get("^IRX")   # 13주 T-bill (단기 근사값)
    if t10:
        value = f"미국 10년: {fmt(t10)}% / 단기(3M): {fmt(t2)}%"
        trend = trend_from(t10, t10_p)
        results["bond_yield"] = {"value": value, "trend": trend}

    # forex: USD/KRW, EUR/USD
    krw, krw_p = yf_get("USDKRW=X")
    eur, eur_p = yf_get("EURUSD=X")
    if krw:
        value = f"USD/KRW: {fmt_int(krw)} / EUR/USD: {fmt(eur, 3)}"
        trend = trend_from(krw, krw_p, threshold_pct=0.2)
        results["forex"] = {"value": value, "trend": trend}

    # commodities: WTI, 금
    oil, oil_p = yf_get("CL=F")
    gold, gp   = yf_get("GC=F")
    if oil:
        value = f"WTI 원유: ${fmt(oil)} / 금: ${fmt_int(gold)}/oz"
        trend = trend_from(oil, oil_p)
        results["commodities"] = {"value": value, "trend": trend}

    # crypto: BTC, ETH
    btc, btc_p = yf_get("BTC-USD")
    eth, eth_p = yf_get("ETH-USD")
    if btc:
        value = f"BTC: ${fmt_int(btc)} / ETH: ${fmt_int(eth)}"
        trend = trend_from(btc, btc_p, threshold_pct=1.0)
        results["crypto"] = {"value": value, "trend": trend}

    # volatility: VIX
    vix, vix_p = yf_get("^VIX")
    if vix:
        trend = trend_from(vix, vix_p, threshold_pct=2.0)
        results["volatility"] = {"value": f"VIX: {fmt(vix)}", "trend": trend}

    return results


def fetch_sectors():
    """산업섹터 — yfinance ETF 기반"""
    results = {}

    # tech: NASDAQ + SOX (반도체)
    nq, nq_p   = yf_get("^IXIC")
    sox, sox_p = yf_get("^SOX")
    if nq:
        value = f"NASDAQ: {fmt_int(nq)} / 반도체(SOX): {fmt_int(sox)}"
        results["tech"] = {"value": value, "trend": trend_from(nq, nq_p)}

    # energy
    xle, xle_p = yf_get("XLE")
    oil, oil_p = yf_get("CL=F")
    if xle:
        value = f"WTI: ${fmt(oil)} / 에너지 ETF(XLE): ${fmt(xle)}"
        results["energy"] = {"value": value, "trend": trend_from(xle, xle_p)}

    # healthcare
    xlv, xlv_p = yf_get("XLV")
    if xlv:
        results["healthcare"] = {"value": f"헬스케어 ETF(XLV): ${fmt(xlv)}", "trend": trend_from(xlv, xlv_p)}

    # financials: XLF + KB금융
    xlf, xlf_p = yf_get("XLF")
    kb,  kb_p  = yf_get("105560.KS")
    if xlf:
        value = f"금융 ETF(XLF): ${fmt(xlf)} / KB금융: {fmt_int(kb)}원"
        results["financials"] = {"value": value, "trend": trend_from(xlf, xlf_p)}

    # real_estate: KOSPI 부동산 간접 (직접 데이터 없음 → ETF)
    xlre, xlre_p = yf_get("XLRE")
    if xlre:
        results["real_estate"] = {"value": f"부동산 ETF(XLRE): ${fmt(xlre)}", "trend": trend_from(xlre, xlre_p)}

    # consumer
    xlp, xlp_p = yf_get("XLP")
    xly, xly_p = yf_get("XLY")
    if xlp:
        value = f"필수소비재(XLP): ${fmt(xlp)} / 임의소비재(XLY): ${fmt(xly)}"
        results["consumer"] = {"value": value, "trend": trend_from(xly, xly_p)}

    # industrial
    xli, xli_p = yf_get("XLI")
    djt, djt_p = yf_get("^DJT")
    if xli:
        value = f"산업재 ETF(XLI): ${fmt(xli)} / 운송지수(DJT): {fmt_int(djt)}"
        results["industrial"] = {"value": value, "trend": trend_from(xli, xli_p)}

    # materials
    xlb, xlb_p = yf_get("XLB")
    cu,  cu_p  = yf_get("HG=F")
    if xlb:
        value = f"소재 ETF(XLB): ${fmt(xlb)} / 구리: ${fmt(cu)}/lb"
        results["materials"] = {"value": value, "trend": trend_from(xlb, xlb_p)}

    return results


def fred_latest_recent(series_id, fred_key, max_age_days=400):
    """FRED 최신값 — max_age_days 이내 데이터만 사용"""
    try:
        from fredapi import Fred
        fred = Fred(api_key=fred_key)
        s = fred.get_series(series_id, observation_start="2023-01-01").dropna()
        if len(s) < 2:
            return None, None
        cutoff = datetime.datetime.now() - datetime.timedelta(days=max_age_days)
        if s.index[-1].to_pydatetime().replace(tzinfo=None) < cutoff:
            print(f"  [FRED] {series_id}: 데이터 오래됨 ({s.index[-1].date()}) → 스킵")
            return None, None
        return float(s.iloc[-1]), float(s.iloc[-2])
    except Exception as e:
        print(f"  [FRED] {series_id} 실패: {e}")
        return None, None


def fetch_macro(fred_key):
    """거시경제 — FRED 기반 (키 없으면 빈 dict 반환)"""
    if not fred_key:
        return {}
    results = {}

    # GDP: 한국 명목 GDP QoQ 성장률
    val, prev = fred_latest_recent("NGDPRSAXDCKRQ", fred_key)
    if val is not None and prev:
        pct = (val - prev) / abs(prev) * 100
        results["gdp"] = {
            "value": f"{fmt(pct, 2)}% (전분기 대비, 한국)",
            "trend": "up" if pct > 0 else ("down" if pct < 0 else "stable")
        }

    # CPI: 한국 소비자물가 (월별 전월대비 변화율, 데이터 오래되면 스킵)
    val, prev = fred_latest_recent("CPALTT01KRM657N", fred_key, max_age_days=400)
    if val is not None:
        results["cpi"] = {
            "value": f"{fmt(val, 2)}% (전년 동월 대비, 한국)",
            "trend": trend_from(val, prev, 0.05)
        }

    # 실업률: 한국 (OECD 인프라 연간 통계)
    val, prev = fred_latest_recent("LRUNTTTTKRM156S", fred_key)
    if val is not None:
        results["unemployment"] = {
            "value": f"{fmt(val, 1)}% (한국, 15세 이상)",
            "trend": trend_from(val, prev, 0.1)
        }

    # 소비자신뢰지수: 한국 (OECD)
    val, prev = fred_latest_recent("CSCICP02KRM066S", fred_key)
    if val is not None:
        results["consumer_conf"] = {
            "value": f"{fmt(val, 1)} (한국 소비자신뢰, OECD)",
            "trend": trend_from(val, prev, 0.5)
        }

    # 경기선행지수: 한국 (OECD CLI Normalized)
    val, prev = fred_latest_recent("KORLOLITONOSTSAM", fred_key, max_age_days=400)
    if val is not None:
        results["leading_index"] = {
            "value": f"{fmt(val, 2)} (OECD CLI 정규화, 한국)",
            "trend": trend_from(val, prev, 0.05)
        }

    # 기준금리: 한은 + Fed
    val_bok, prev_bok = fred_latest_recent("INTDSRKRM193N", fred_key)
    val_fed, prev_fed = fred_latest_recent("FEDFUNDS", fred_key)
    if val_fed is not None:
        bok_str = f"한은: {fmt(val_bok, 2)}% / " if val_bok is not None else ""
        results["central_bank"] = {
            "value": f"{bok_str}Fed: {fmt(val_fed, 2)}%",
            "trend": trend_from(val_bok or val_fed, prev_bok or prev_fed, 0.01)
        }
        results["interest_rate"] = {
            "value": f"{bok_str}Fed 기준금리: {fmt(val_fed, 2)}%",
            "trend": trend_from(val_fed, prev_fed, 0.01)
        }

    return results


# ──────────────────────────────────────────────
# economy.json 업데이트
# ──────────────────────────────────────────────

def update_economy():
    # 1. 기존 파일 읽기
    with open(ECON_FILE, encoding="utf-8") as f:
        data = json.load(f)

    fred_key = get_fred_key()
    if fred_key:
        print(f"[FRED] API 키 발견 → 거시경제 데이터 포함")
    else:
        print(f"[FRED] API 키 없음 → 시장/섹터 데이터만 업데이트")
        print(f"       (거시경제 추가하려면 config.json에 fred_api_key 추가)")

    # 2. 데이터 fetch
    print("\n[fetch] 시장 데이터...")
    market_data  = fetch_markets(fred_key)
    print(f"        → {len(market_data)}개 업데이트")

    print("[fetch] 섹터 데이터...")
    sector_data  = fetch_sectors()
    print(f"        → {len(sector_data)}개 업데이트")

    macro_data = {}
    if fred_key:
        print("[fetch] 거시경제 데이터 (FRED)...")
        macro_data = fetch_macro(fred_key)
        print(f"        → {len(macro_data)}개 업데이트")

    # ECOS (한국은행) 데이터
    ecos_data = {}
    ecos_key = get_ecos_key()
    if ecos_key:
        print("[fetch] 한국은행 ECOS 데이터...")
        try:
            from ecos_api import fetch_ecos_indicators
            ecos_data = fetch_ecos_indicators(ecos_key)
            print(f"        → {len(ecos_data)}개 업데이트")
        except ImportError:
            print("        [!] ecos_api.py 모듈을 찾을 수 없습니다")
        except Exception as e:
            print(f"        [!] ECOS 오류: {e}")
    else:
        print(f"[ECOS] API 키 없음 → 한국은행 데이터 스킵")
        print(f"       (추가하려면 config.json에 ecos_api_key 추가)")

    # 전체 updates 합치기
    all_updates = {}
    all_updates.update(market_data)
    all_updates.update(sector_data)
    all_updates.update(macro_data)
    all_updates.update(ecos_data)

    # 3. economy.json의 value/trend 필드만 업데이트 (나머지 보존)
    updated_count = 0
    skipped = []

    for cat in data.get("categories", []):
        for br in cat.get("branches", []):
            bid = br.get("id", "")
            if bid in all_updates:
                upd = all_updates[bid]
                old_val = br.get("value", "")
                br["value"] = upd["value"]
                br["trend"] = upd["trend"]
                updated_count += 1
                print(f"  ✅ [{bid}] {br['name_kr']}")
                print(f"     {old_val}")
                print(f"     → {upd['value']} ({upd['trend']})")
            else:
                skipped.append(bid)

    # lastUpdated 갱신
    data["lastUpdated"] = datetime.datetime.now().strftime("%Y-%m-%d")

    # 4. 원자적 쓰기 (tmp → rename)
    tmp_path = ECON_FILE.with_suffix(".json.tmp")
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    tmp_path.rename(ECON_FILE)

    print(f"\n✅ economy.json 업데이트 완료: {updated_count}개 지표")
    if skipped:
        print(f"⚠️  수동 유지 항목: {', '.join(skipped)}")
    print(f"   lastUpdated: {data['lastUpdated']}")


def get_interval_minutes():
    """config.json에서 economy_interval_min 읽기 (기본 30분)"""
    try:
        with open(CONFIG_FILE) as f:
            cfg = json.load(f)
        return int(cfg.get("auto_update", {}).get("economy_interval_min", 30))
    except Exception:
        return 30

def watch_mode():
    """주기적으로 반복 실행 (--watch 플래그)"""
    while True:
        interval = get_interval_minutes()
        print(f"\n{'='*50}")
        print(f"[{datetime.datetime.now().strftime('%H:%M:%S')}] economy.json 업데이트 시작")
        print(f"{'='*50}")
        try:
            update_economy()
        except Exception as e:
            print(f"[!] 오류: {e}")
        print(f"\n⏳ 다음 업데이트: {interval}분 후 ({datetime.datetime.now() + datetime.timedelta(minutes=interval):%H:%M:%S})")
        time.sleep(interval * 60)

if __name__ == "__main__":
    if "--watch" in sys.argv:
        interval = get_interval_minutes()
        print(f"[Economy] 자동 업데이트 시작 (주기: {interval}분)")
        print(f"          주기 변경: config.json → auto_update.economy_interval_min")
        print(f"          종료: Ctrl+C\n")
        watch_mode()
    else:
        update_economy()
