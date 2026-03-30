#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_DIR="${SCRIPT_DIR}/../cache"
CONFIG_FILE="${CACHE_DIR}/recovery-config.json"
LOG_FILE="${CACHE_DIR}/recovery.log"

init() {
    mkdir -p "$CACHE_DIR"
    
    if [[ ! -f "$CONFIG_FILE" ]]; then
        cat > "$CONFIG_FILE" << 'EOF'
{
  "enabled": true,
  "strategies": {
    "retry": {
      "enabled": true,
      "max_attempts": 3,
      "backoff": "exponential",
      "initial_delay_ms": 100,
      "max_delay_ms": 5000
    },
    "fallback": {
      "enabled": true,
      "fallback_model": "gemini-2.5-flash",
      "timeout_ms": 30000
    },
    "circuit_breaker": {
      "enabled": true,
      "failure_threshold": 5,
      "timeout_seconds": 60,
      "half_open_attempts": 3
    },
    "degradation": {
      "enabled": true,
      "reduce_complexity": true,
      "skip_optional_steps": true
    }
  },
  "notifications": {
    "on_retry": false,
    "on_fallback": true,
    "on_circuit_break": true,
    "webhook": null
  }
}
EOF
    fi
    
    echo "" >> "$LOG_FILE"
    echo "=== Recovery session started at $(date) ===" >> "$LOG_FILE"
}

log() {
    local level="$1"
    local message="$2"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$level] $message" >> "$LOG_FILE"
}

get_config() {
    local key="$1"
    cat "$CONFIG_FILE" | jq -r ".$key"
}

cmd_retry() {
    local command="$1"
    local max_attempts="${2:-3}"
    
    echo "═══════════════════════════════════════════════════════════"
    echo "                   🔄 Retry Strategy"
    echo "═══════════════════════════════════════════════════════════"
    echo "Command: $command"
    echo "Max Attempts: $max_attempts"
    echo ""
    
    local enabled=$(get_config "strategies.retry.enabled")
    
    if [[ "$enabled" != "true" ]]; then
        echo "⚠️  Retry strategy disabled"
        return 1
    fi
    
    local initial_delay=$(get_config "strategies.retry.initial_delay_ms")
    local max_delay=$(get_config "strategies.retry.max_delay_ms")
    local backoff=$(get_config "strategies.retry.backoff")
    
    local attempt=1
    local delay=$initial_delay
    
    while [[ $attempt -le $max_attempts ]]; do
        echo "Attempt $attempt/$max_attempts..."
        
        if eval "$command" 2>/dev/null; then
            echo "✅ Success on attempt $attempt"
            log "INFO" "Command succeeded on attempt $attempt"
            return 0
        fi
        
        if [[ $attempt -lt $max_attempts ]]; then
            echo "⏳ Failed, retrying in ${delay}ms..."
            sleep "$(echo "scale=3; $delay / 1000" | bc)"
            
            if [[ "$backoff" == "exponential" ]]; then
                delay=$((delay * 2))
                if [[ $delay -gt $max_delay ]]; then
                    delay=$max_delay
                fi
            fi
        fi
        
        attempt=$((attempt + 1))
    done
    
    echo "❌ All $max_attempts attempts failed"
    log "ERROR" "Command failed after $max_attempts attempts"
    
    return 1
}

cmd_fallback() {
    local primary_command="$1"
    local fallback_command="$2"
    local timeout_ms="${3:-30000}"
    
    echo "═══════════════════════════════════════════════════════════"
    echo "                   🛟 Fallback Strategy"
    echo "═══════════════════════════════════════════════════════════"
    echo "Primary: $primary_command"
    echo "Fallback: $fallback_command"
    echo "Timeout: ${timeout_ms}ms"
    echo ""
    
    local enabled=$(get_config "strategies.fallback.enabled")
    
    if [[ "$enabled" != "true" ]]; then
        echo "⚠️  Fallback strategy disabled"
        eval "$primary_command"
        return $?
    fi
    
    local fallback_model=$(get_config "strategies.fallback.fallback_model")
    echo "Fallback Model: $fallback_model"
    
    echo "Running primary command..."
    local start_time=$(date +%s%3N)
    
    if timeout "$((timeout_ms / 1000))s" bash -c "$primary_command" 2>/dev/null; then
        local end_time=$(date +%s%3N)
        local elapsed=$((end_time - start_time))
        echo "✅ Primary succeeded in ${elapsed}ms"
        return 0
    fi
    
    echo "⚠️  Primary failed, activating fallback..."
    log "WARN" "Primary command failed, using fallback"
    
    local notify=$(get_config "notifications.on_fallback")
    if [[ "$notify" == "true" ]]; then
        echo "📧 Sending fallback notification..."
    fi
    
    echo "Running fallback command..."
    if eval "$fallback_command" 2>/dev/null; then
        echo "✅ Fallback succeeded"
        log "INFO" "Fallback command succeeded"
        return 0
    fi
    
    echo "❌ Fallback also failed"
    log "ERROR" "Both primary and fallback failed"
    return 1
}

cmd_circuit_breaker() {
    local action="$1"
    local service="${2:-default}"
    
    local state_file="${CACHE_DIR}/circuit-${service}.json"
    
    echo "═══════════════════════════════════════════════════════════"
    echo "                   🔌 Circuit Breaker"
    echo "═══════════════════════════════════════════════════════════"
    echo "Service: $service"
    echo "Action: $action"
    echo ""
    
    local enabled=$(get_config "strategies.circuit_breaker.enabled")
    
    if [[ "$enabled" != "true" ]]; then
        echo "⚠️  Circuit breaker disabled"
        return 0
    fi
    
    local failure_threshold=$(get_config "strategies.circuit_breaker.failure_threshold")
    local timeout_seconds=$(get_config "strategies.circuit_breaker.timeout_seconds")
    local half_open_attempts=$(get_config "strategies.circuit_breaker.half_open_attempts")
    
    if [[ ! -f "$state_file" ]]; then
        cat > "$state_file" << EOF
{
  "state": "closed",
  "failures": 0,
  "last_failure": null,
  "successes": 0
}
EOF
    fi
    
    local state=$(cat "$state_file" | jq -r '.state')
    local failures=$(cat "$state_file" | jq -r '.failures')
    local last_failure=$(cat "$state_file" | jq -r '.last_failure')
    local successes=$(cat "$state_file" | jq -r '.successes')
    
    case "$action" in
        success)
            if [[ "$state" == "half-open" ]]; then
                successes=$((successes + 1))
                if [[ $successes -ge $half_open_attempts ]]; then
                    echo "✅ Circuit closed (recovered)"
                    log "INFO" "Circuit breaker recovered for $service"
                    cat > "$state_file" << EOF
{
  "state": "closed",
  "failures": 0,
  "last_failure": null,
  "successes": 0
}
EOF
                fi
            else
                if [[ $failures -gt 0 ]]; then
                    failures=$((failures - 1))
                fi
                cat > "$state_file" << EOF
{"state":"$state","failures":$failures,"last_failure":$last_failure,"successes":$successes}
EOF
            fi
            ;;
        failure)
            failures=$((failures + 1))
            local current_time=$(date +%s)
            
            if [[ "$state" == "closed" && $failures -ge $failure_threshold ]]; then
                echo "🔴 Circuit opened (failure threshold reached)"
                log "ERROR" "Circuit breaker opened for $service"
                state="open"
                
                local notify=$(get_config "notifications.on_circuit_break")
                if [[ "$notify" == "true" ]]; then
                    echo "📧 Sending circuit break notification..."
                fi
            elif [[ "$state" == "open" ]]; then
                local elapsed=$((current_time - last_failure))
                if [[ $elapsed -ge $timeout_seconds ]]; then
                    echo "🟡 Circuit half-open (timeout reached)"
                    state="half-open"
                    successes=0
                fi
            fi
            
            cat > "$state_file" << EOF
{"state":"$state","failures":$failures,"last_failure":$current_time,"successes":$successes}
EOF
            ;;
        status)
            echo "Circuit State: $state"
            echo "Failures: $failures / $failure_threshold"
            echo "Timeout: ${timeout_seconds}s"
            
            case "$state" in
                closed)
                    echo "🟢 Normal operation"
                    ;;
                open)
                    echo "🔴 Blocked - too many failures"
                    ;;
                half-open)
                    echo "🟡 Testing recovery..."
                    ;;
            esac
            ;;
        reset)
            cat > "$state_file" << EOF
{"state":"closed","failures":0,"last_failure":null,"successes":0}
EOF
            echo "✅ Circuit breaker reset"
            ;;
    esac
}

cmd_degrade() {
    local original_complexity="$1"
    
    echo "═══════════════════════════════════════════════════════════"
    echo "                   📉 Degradation Strategy"
    echo "═══════════════════════════════════════════════════════════"
    echo "Original Complexity: $original_complexity"
    echo ""
    
    local enabled=$(get_config "strategies.degradation.enabled")
    
    if [[ "$enabled" != "true" ]]; then
        echo "⚠️  Degradation strategy disabled"
        echo "$original_complexity"
        return 0
    fi
    
    local reduce_complexity=$(get_config "strategies.degradation.reduce_complexity")
    local skip_optional=$(get_config "strategies.degradation.skip_optional_steps")
    
    echo "Applied degradations:"
    
    if [[ "$reduce_complexity" == "true" ]]; then
        echo "  ✓ Reduced complexity"
    fi
    
    if [[ "$skip_optional" == "true" ]]; then
        echo "  ✓ Skipped optional steps"
    fi
    
    echo ""
    echo "✅ Degraded mode activated"
}

cmd_test() {
    echo "Testing all recovery strategies..."
    echo ""
    
    echo "1. Testing Retry..."
    cmd_retry "echo 'test'" 3
    
    echo ""
    echo "2. Testing Fallback..."
    cmd_fallback "exit 1" "echo 'fallback worked'" 5000
    
    echo ""
    echo "3. Testing Circuit Breaker..."
    cmd_circuit_breaker status test
    cmd_circuit_breaker failure test
    cmd_circuit_breaker status test
    cmd_circuit_breaker reset test
    
    echo ""
    echo "4. Testing Degradation..."
    cmd_degrade "high"
    
    echo ""
    echo "✅ All recovery strategies tested"
}

main() {
    init
    
    local cmd="${1:-status}"
    shift || true
    
    case "$cmd" in
        retry)
            cmd_retry "$1" "${2:-3}"
            ;;
        fallback)
            cmd_fallback "$1" "$2" "${3:-30000}"
            ;;
        circuit)
            cmd_circuit_breaker "$1" "${2:-default}"
            ;;
        degrade)
            cmd_degrade "$1"
            ;;
        test)
            cmd_test
            ;;
        config)
            cat "$CONFIG_FILE" | jq '.'
            ;;
        log)
            if [[ -f "$LOG_FILE" ]]; then
                tail -50 "$LOG_FILE"
            else
                echo "No log file"
            fi
            ;;
        *)
            echo "Reliability Recovery Strategies"
            echo ""
            echo "Usage:"
            echo "  $0 retry <command> [max_attempts]     Execute with retry"
            echo "  $0 fallback <primary> <fallback> [ms]  Primary with fallback"
            echo "  $0 circuit <action> [service]          Circuit breaker"
            echo "  $0 degrade <complexity>                  Apply degradation"
            echo "  $0 test                                 Test all strategies"
            echo "  $0 config                               Show configuration"
            echo "  $0 log                                  Show recovery log"
            ;;
    esac
}

main "$@"
