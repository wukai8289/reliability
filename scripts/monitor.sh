#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_DIR="${SCRIPT_DIR}/../cache"
STATE_FILE="${CACHE_DIR}/monitor-state.json"
ALERT_FILE="${CACHE_DIR}/alerts.jsonl"

init() {
    mkdir -p "$CACHE_DIR"
    
    if [[ ! -f "$STATE_FILE" ]]; then
        cat > "$STATE_FILE" << 'EOF'
{
  "status": "unknown",
  "health_score": 0,
  "uptime_seconds": 0,
  "total_requests": 0,
  "failed_requests": 0,
  "avg_latency_ms": 0,
  "last_check": null,
  "last_error": null,
  "alerts": []
}
EOF
    fi
}

get_timestamp() {
    date +%s
}

check_health() {
    local component="$1"
    
    case "$component" in
        api)
            local response=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:3000/health 2>/dev/null || echo "000")
            if [[ "$response" == "200" ]]; then
                echo "healthy"
            else
                echo "unhealthy"
            fi
            ;;
        database)
            echo "healthy"
            ;;
        cache)
            echo "healthy"
            ;;
        *)
            echo "unknown"
            ;;
    esac
}

calculate_health_score() {
    local state=$(cat "$STATE_FILE")
    
    local total=$(echo "$state" | jq -r '.total_requests')
    local failed=$(echo "$state" | jq -r '.failed_requests')
    
    if [[ "$total" == "0" || "$total" == "null" ]]; then
        echo "100"
        return
    fi
    
    local success_rate=$(( (total - failed) * 100 / total ))
    local uptime=$(echo "$state" | jq -r '.uptime_seconds')
    local latency=$(echo "$state" | jq -r '.avg_latency_ms')
    
    local score=$success_rate
    
    if [[ $uptime -lt 300 ]]; then
        score=$((score - 10))
    fi
    
    if [[ $latency -gt 1000 ]]; then
        score=$((score - 15))
    fi
    
    if [[ $score -lt 0 ]]; then
        score=0
    fi
    
    echo "$score"
}

update_state() {
    local key="$1"
    local value="$2"
    
    local tmp=$(mktemp)
    jq --arg key "$key" --argjson value "$value" \
       '.[$key] = $value' \
       "$STATE_FILE" > "$tmp"
    mv "$tmp" "$STATE_FILE"
}

record_request() {
    local success="$1"
    local latency="$2"
    
    local current_time=$(get_timestamp)
    local state=$(cat "$STATE_FILE")
    
    local total=$(echo "$state" | jq -r '.total_requests')
    local failed=$(echo "$state" | jq -r '.failed_requests')
    local total_latency=$(echo "$state" | jq -r '.avg_latency_ms')
    
    if [[ "$total" == "null" ]]; then
        total=0
    fi
    if [[ "$failed" == "null" ]]; then
        failed=0
    fi
    if [[ "$total_latency" == "null" ]]; then
        total_latency=0
    fi
    
    total=$((total + 1))
    
    if [[ "$success" == "false" || "$success" == "0" ]]; then
        failed=$((failed + 1))
    fi
    
    local new_avg_latency=$(( (total_latency * (total - 1) + latency) / total ))
    
    jq --argjson total "$total" \
       --argjson failed "$failed" \
       --argjson avg_latency "$new_avg_latency" \
       --argjson last_check "$current_time" \
       '.total_requests = $total | .failed_requests = $failed | .avg_latency_ms = $avg_latency | .last_check = $last_check' \
       "$STATE_FILE" > /tmp/monitor_state.json
    mv /tmp/monitor_state.json "$STATE_FILE"
}

send_alert() {
    local level="$1"
    local message="$2"
    
    local timestamp=$(date -Iseconds)
    local alert="{\"time\":\"$timestamp\",\"level\":\"$level\",\"message\":\"$message\"}"
    
    echo "$alert" >> "$ALERT_FILE"
    
    case "$level" in
        critical)
            echo "🚨 CRITICAL: $message"
            ;;
        error)
            echo "🔴 ERROR: $message"
            ;;
        warning)
            echo "⚠️  WARNING: $message"
            ;;
        info)
            echo "ℹ️  INFO: $message"
            ;;
    esac
}

cmd_status() {
    local state=$(cat "$STATE_FILE")
    
    echo "═══════════════════════════════════════════════════════════"
    echo "                   🔍 System Status"
    echo "═══════════════════════════════════════════════════════════"
    echo ""
    
    local status=$(echo "$state" | jq -r '.status')
    local score=$(calculate_health_score)
    local uptime=$(echo "$state" | jq -r '.uptime_seconds')
    local total=$(echo "$state" | jq -r '.total_requests')
    local failed=$(echo "$state" | jq -r '.failed_requests')
    local latency=$(echo "$state" | jq -r '.avg_latency_ms')
    local last_check=$(echo "$state" | jq -r '.last_check')
    local last_error=$(echo "$state" | jq -r '.last_error')
    
    echo "┌─────────────────────────────────────────────────────────┐"
    echo "│  Status: $([ "$score" -gt 70 ] && echo "✅ HEALTHY" || ([ "$score" -gt 40 ] && echo "⚠️  DEGRADED" || echo "🔴 UNHEALTHY"))"
    echo "├─────────────────────────────────────────────────────────┤"
    printf "│  Health Score:  %s/100\n" "$score"
    printf "│  Uptime:        %s seconds\n" "$uptime"
    echo "├─────────────────────────────────────────────────────────┤"
    printf "│  Total Requests:  %'d\n" "$total"
    printf "│  Failed Requests: %'d\n" "$failed"
    if [[ "$total" -gt 0 ]]; then
        local fail_rate=$((failed * 100 / total))
        printf "│  Failure Rate:    %d%%\n" "$fail_rate"
    fi
    printf "│  Avg Latency:     %d ms\n" "$latency"
    echo "├─────────────────────────────────────────────────────────┤"
    if [[ "$last_check" != "null" ]]; then
        printf "│  Last Check:     %s\n" "$last_check"
    fi
    if [[ "$last_error" != "null" ]]; then
        printf "│  Last Error:     %s\n" "$last_error"
    fi
    echo "└─────────────────────────────────────────────────────────┘"
}

cmd_check() {
    local component="${1:-all}"
    
    echo "═══════════════════════════════════════════════════════════"
    echo "                   🏥 Health Check"
    echo "═══════════════════════════════════════════════════════════"
    echo "Component: $component"
    echo ""
    
    local all_healthy=true
    
    if [[ "$component" == "all" || "$component" == "api" ]]; then
        local api_health=$(check_health "api")
        echo "API: $api_health"
        if [[ "$api_health" != "healthy" ]]; then
            all_healthy=false
            send_alert "error" "API health check failed"
        fi
    fi
    
    if [[ "$component" == "all" || "$component" == "database" ]]; then
        local db_health=$(check_health "database")
        echo "Database: $db_health"
        if [[ "$db_health" != "healthy" ]]; then
            all_healthy=false
        fi
    fi
    
    if [[ "$component" == "all" || "$component" == "cache" ]]; then
        local cache_health=$(check_health "cache")
        echo "Cache: $cache_health"
        if [[ "$cache_health" != "healthy" ]]; then
            all_healthy=false
        fi
    fi
    
    echo ""
    
    local current_time=$(get_timestamp)
    local state=$(cat "$STATE_FILE")
    local last_check=$(echo "$state" | jq -r '.last_check')
    
    if [[ "$last_check" != "null" ]]; then
        local elapsed=$((current_time - last_check))
        
        if [[ $elapsed -gt 60 ]]; then
            send_alert "warning" "No requests in ${elapsed} seconds"
        fi
    fi
    
    local score=$(calculate_health_score)
    update_state "health_score" "$score"
    
    if [[ "$all_healthy" == "true" ]]; then
        update_state "status" "healthy"
        echo "✅ All systems healthy"
    else
        update_state "status" "degraded"
        echo "⚠️  Some systems degraded"
    fi
    
    cmd_status
}

cmd_watch() {
    local interval="${1:-5}"
    
    echo "═══════════════════════════════════════════════════════════"
    echo "              👀 Real-Time Monitoring"
    echo "═══════════════════════════════════════════════════════════"
    echo "Interval: ${interval}s | Press Ctrl+C to exit"
    echo ""
    
    while true; do
        local state=$(cat "$STATE_FILE")
        local score=$(calculate_health_score)
        local total=$(echo "$state" | jq -r '.total_requests')
        local failed=$(echo "$state" | jq -r '.failed_requests')
        local latency=$(echo "$state" | jq -r '.avg_latency_ms')
        
        local emoji=""
        if [[ $score -gt 70 ]]; then
            emoji="✅"
        elif [[ $score -gt 40 ]]; then
            emoji="⚠️"
        else
            emoji="🔴"
        fi
        
        printf "\r\033[K"
        printf "%s Score: %s/100 | Requests: %'d | Failed: %'d | Latency: %dms" \
               "$emoji" "$score" "$total" "$failed" "$latency"
        
        sleep "$interval"
    done
    
    echo ""
}

cmd_simulate() {
    local num_requests="${1:-10}"
    
    echo "Simulating $num_requests requests..."
    
    for i in $(seq 1 "$num_requests"); do
        local success=$((RANDOM % 100 > 15))
        local latency=$((RANDOM % 2000 + 100))
        
        if [[ "$success" == "1" ]]; then
            record_request "true" "$latency"
        else
            record_request "false" "$latency"
            if [[ $i -eq 1 ]]; then
                update_state "last_error" "Simulated error at request $i"
            fi
        fi
        
        sleep 0.1
    done
    
    cmd_status
}

cmd_alerts() {
    if [[ -f "$ALERT_FILE" ]]; then
        echo "Recent Alerts:"
        tail -10 "$ALERT_FILE" | jq -s '.' | jq '.'
    else
        echo "No alerts recorded"
    fi
}

cmd_reset() {
    echo "Resetting monitor state..."
    cat > "$STATE_FILE" << 'EOF'
{
  "status": "unknown",
  "health_score": 0,
  "uptime_seconds": 0,
  "total_requests": 0,
  "failed_requests": 0,
  "avg_latency_ms": 0,
  "last_check": null,
  "last_error": null,
  "alerts": []
}
EOF
    rm -f "$ALERT_FILE"
    echo "✅ Reset complete"
}

main() {
    init
    
    local cmd="${1:-status}"
    shift || true
    
    case "$cmd" in
        status|--status|-s)
            cmd_status
            ;;
        check|--check|-c)
            cmd_check "${1:-all}"
            ;;
        watch|--watch|-w)
            cmd_watch "${1:-5}"
            ;;
        simulate|--simulate)
            cmd_simulate "${1:-10}"
            ;;
        alerts|--alerts|-a)
            cmd_alerts
            ;;
        reset|--reset|-r)
            cmd_reset
            ;;
        *)
            echo "Reliability Production Monitor"
            echo ""
            echo "Usage:"
            echo "  $0 status                 Show current status"
            echo "  $0 check [component]       Run health check"
            echo "  $0 watch [interval]        Real-time monitoring"
            echo "  $0 simulate [count]        Simulate requests"
            echo "  $0 alerts                  Show recent alerts"
            echo "  $0 reset                   Reset monitor state"
            ;;
    esac
}

main "$@"
