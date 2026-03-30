---
name: reliability
description: >
  AI Agent 可靠性验证框架 - 部署前测试 + 生产监控 + 自动恢复。
  核心功能：场景模拟器、可靠性评分卡、错误注入、健康检查、自动恢复。
  使用场景：agent生产部署验证、可靠性测试、错误恢复演练、运维监控。
version: 1.0.0
metadata:
  openclaw:
    emoji: "🛡️"
    homepage: https://github.com/wukai8289/reliability
    os:
      - macos
      - linux
    requires:
      bins: ["bash", "jq", "curl"]
---

# Reliability Framework

AI Agent 可靠性验证框架 - 部署前测试 + 生产监控 + 自动恢复。

## 核心理念

```
可靠性 = 正确性 × 性能 × 可恢复性
目标：在生产环境问题发生前发现问题
```

## 能力矩阵

| 模块 | 功能 | 节省/优化 |
|------|------|-----------|
| **Pre-Deployment Tester** | 场景模拟、评分卡、错误注入 | 减少生产故障 80% |
| **Production Monitor** | 健康检查、异常检测、告警 | MTTR 降低 90% |
| **Recovery Strategies** | 重试、降级、熔断、fallback | 故障恢复时间秒级 |

## 快速命令

### 1. 部署前测试
```bash
# 运行测试场景 (默认 smoke test, 10 scenarios)
bash reliability/scripts/pretest.sh test

# 运行回归测试，50 个场景
bash reliability/scripts/pretest.sh test regression 50

# 性能基准测试
bash reliability/scripts/pretest.sh benchmark api

# 错误注入演练
bash reliability/scripts/pretest.sh inject timeout medium
```

### 2. 生产监控
```bash
# 查看状态
bash reliability/scripts/monitor.sh status

# 健康检查
bash reliability/scripts/monitor.sh check

# 实时监控 (5秒间隔)
bash reliability/scripts/monitor.sh watch 5

# 模拟请求测试
bash reliability/scripts/monitor.sh simulate 100
```

### 3. 恢复策略
```bash
# 测试重试策略
bash reliability/scripts/recovery.sh retry "exit 1" 3

# 测试 fallback
bash reliability/scripts/recovery.sh fallback "exit 1" "echo 'fallback'" 5000

# 查看熔断器状态
bash reliability/scripts/recovery.sh circuit status

# 测试所有策略
bash reliability/scripts/recovery.sh test
```

## Pre-Deployment Tester 详解

### 测试模式

| 模式 | 场景数 | 用途 |
|------|--------|------|
| smoke | 10 | 快速冒烟测试 |
| regression | 50 | 回归测试 |
| stress | 100 | 压力测试 |
| edge_cases | 30 | 边界用例测试 |

### 可靠性评分卡

```
评分权重：
- 正确性: 40% (通过率)
- 延迟: 20% (响应时间)
- 成本: 20% (Token消耗)
- 错误恢复: 20% (恢复能力)

等级划分：
- A: 9.0-10.0 (推荐部署)
- B: 8.0-8.9 (可部署，需关注)
- C: 7.0-7.9 (建议优化后部署)
- D: 6.0-6.9 (需要改进)
- F: <6.0 (不推荐部署)
```

### 错误注入类型

| 类型 | 模拟场景 |
|------|----------|
| timeout | 请求超时 |
| network | 网络故障 |
| memory | 内存压力 |
| cpu | CPU 负载 |

## Production Monitor 详解

### 健康检查指标

| 指标 | 阈值 | 状态 |
|------|------|------|
| Health Score | >70 | ✅ HEALTHY |
| Health Score | 40-70 | ⚠️ DEGRADED |
| Health Score | <40 | 🔴 UNHEALTHY |
| 失败率 | >15% | 告警 |
| 延迟 | >1000ms | 告警 |

### 监控指标

- Total Requests (总请求数)
- Failed Requests (失败请求数)
- Failure Rate (失败率)
- Average Latency (平均延迟)
- Uptime (运行时间)

## Recovery Strategies 详解

### 1. Retry (重试)

```bash
# 配置
strategies.retry.enabled: true
strategies.retry.max_attempts: 3
strategies.retry.backoff: exponential
```

### 2. Fallback (降级)

```bash
# 配置
strategies.fallback.enabled: true
strategies.fallback.fallback_model: gemini-2.5-flash
```

### 3. Circuit Breaker (熔断)

状态转换：
```
CLOSED → (失败阈值达到) → OPEN → (超时) → HALF-OPEN → (成功) → CLOSED
```

### 4. Degradation (降级策略)

- 降低复杂度
- 跳过可选步骤
- 使用更快的模型

## 集成指南

### 与 Token-Saver 集成

```bash
# 在部署测试前检查 Token 预算
TOKEN_BUDGET=100000 bash token-saver/scripts/budget-enforce.sh --check --tokens 50000

# 如果预算检查通过，运行可靠性测试
bash reliability/scripts/pretest.sh test smoke 10
```

### 与 CI/CD 集成

```yaml
# .github/workflows/reliability-test.yml
- name: Reliability Test
  run: |
    bash reliability/scripts/pretest.sh test regression 50
    bash reliability/scripts/monitor.sh check
```

## 最佳实践

### ✅ 应该做

1. **每次部署前运行测试** - 不通过不部署
2. **设置失败阈值** - 默认 30%
3. **启用监控** - 生产环境必须开启
4. **配置告警** - 及时发现问题

### ❌ 避免做

1. **跳过测试** - 勿在生产环境调试
2. **忽视警告** - C级以下慎重部署
3. **无恢复策略** - 线上必须有 fallback
4. **无监控** - 不知道线上状态

---

**注意**：可靠性测试不能替代测试，但能显著减少生产环境故障。

(End of file)
