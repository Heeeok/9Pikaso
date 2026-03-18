#!/bin/bash
# start_updates.sh — economy + news 자동 업데이트 백그라운드 실행
#
# 사용법:
#   ./start_updates.sh          # 둘 다 시작
#   ./start_updates.sh economy  # economy만
#   ./start_updates.sh news     # news만
#   ./start_updates.sh stop     # 전부 종료
#   ./start_updates.sh status   # 상태 확인
#
# 주기 변경: config.json → auto_update
#   { "economy_interval_min": 30, "news_interval_min": 10 }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LOG_DIR="$SCRIPT_DIR/logs"
mkdir -p "$LOG_DIR"

ECON_PID="$LOG_DIR/economy_update.pid"
NEWS_PID="$LOG_DIR/news_update.pid"
ECON_LOG="$LOG_DIR/economy_update.log"
NEWS_LOG="$LOG_DIR/news_update.log"

start_economy() {
    if [ -f "$ECON_PID" ] && kill -0 "$(cat "$ECON_PID")" 2>/dev/null; then
        echo "⚠️  economy 업데이터가 이미 실행중 (PID: $(cat $ECON_PID))"
        return
    fi
    python3 "$SCRIPT_DIR/fetch_economy.py" --watch >> "$ECON_LOG" 2>&1 &
    echo $! > "$ECON_PID"
    echo "✅ economy 업데이터 시작 (PID: $!, 로그: logs/economy_update.log)"
}

start_news() {
    if [ -f "$NEWS_PID" ] && kill -0 "$(cat "$NEWS_PID")" 2>/dev/null; then
        echo "⚠️  news 업데이터가 이미 실행중 (PID: $(cat $NEWS_PID))"
        return
    fi
    python3 "$SCRIPT_DIR/fetch_news.py" --watch >> "$NEWS_LOG" 2>&1 &
    echo $! > "$NEWS_PID"
    echo "✅ news 업데이터 시작 (PID: $!, 로그: logs/news_update.log)"
}

stop_process() {
    local PID_FILE="$1"
    local NAME="$2"
    if [ -f "$PID_FILE" ]; then
        PID=$(cat "$PID_FILE")
        if kill -0 "$PID" 2>/dev/null; then
            kill "$PID"
            echo "🛑 $NAME 종료 (PID: $PID)"
        else
            echo "⚠️  $NAME: 프로세스 없음"
        fi
        rm -f "$PID_FILE"
    else
        echo "⚠️  $NAME: 실행된 적 없음"
    fi
}

show_status() {
    echo "─── 업데이터 상태 ───"
    if [ -f "$ECON_PID" ] && kill -0 "$(cat "$ECON_PID")" 2>/dev/null; then
        echo "  economy: ✅ 실행중 (PID: $(cat $ECON_PID))"
    else
        echo "  economy: ⏹️  중지됨"
    fi
    if [ -f "$NEWS_PID" ] && kill -0 "$(cat "$NEWS_PID")" 2>/dev/null; then
        echo "  news:    ✅ 실행중 (PID: $(cat $NEWS_PID))"
    else
        echo "  news:    ⏹️  중지됨"
    fi

    # config.json에서 현재 주기 읽기
    if command -v python3 &>/dev/null; then
        python3 -c "
import json
try:
    with open('$SCRIPT_DIR/config.json') as f:
        c = json.load(f).get('auto_update', {})
    print(f'  주기: economy={c.get(\"economy_interval_min\",30)}분, news={c.get(\"news_interval_min\",10)}분')
except: pass
"
    fi
}

case "${1:-all}" in
    economy)  start_economy ;;
    news)     start_news ;;
    stop)
        stop_process "$ECON_PID" "economy"
        stop_process "$NEWS_PID" "news"
        ;;
    status)   show_status ;;
    all|*)
        start_economy
        start_news
        echo ""
        show_status
        ;;
esac
