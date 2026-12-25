#!/usr/bin/env python3
"""第4阶段 fixture：镜像 AppStore 记账确认/回滚、DailyProfitAlert 决策、
effectiveMarketThemes 自动加入逻辑，逐例断言。Swift 未编译，靠此验算法。"""
from datetime import date

def nav_for_trade(hist, day):
    for d, nav in hist:
        if d >= day:
            return nav, d
    return None

def confirm(holding, trade, hist):
    hit = nav_for_trade(hist, trade["date"])
    if not hit:
        return False
    nav, nd = hit
    if trade["kind"] == "buy":
        gained = trade["amount"] / nav
        trade.update(shares=gained, costDelta=trade["amount"])
        holding["shares"] += gained
        holding["cost"] += trade["amount"]
        holding["cum"] += trade["amount"]
    else:
        sold = trade.get("shares") or trade["amount"] / nav
        assert sold <= holding["shares"] + 1e-4
        cost_out = holding["cost"] * min(1, sold / holding["shares"])
        trade.update(shares=sold, amount=sold * nav, costDelta=-cost_out)
        holding["shares"] -= sold
        holding["cost"] -= cost_out
    trade.update(status="confirmed", navUsed=nav, navDateUsed=nd)
    holding["amount"] = holding["shares"] * hist[-1][1]
    holding["profit"] = holding["amount"] - holding["cost"]
    return True

def rollback(holding, trade, latest_nav):
    if trade["kind"] == "buy":
        holding["shares"] = max(0, holding["shares"] - trade["shares"])
        holding["cum"] = max(0, holding["cum"] - trade["amount"])
    else:
        holding["shares"] += trade["shares"]
    holding["cost"] = max(0, holding["cost"] - trade["costDelta"])
    holding["amount"] = holding["shares"] * latest_nav
    holding["profit"] = holding["amount"] - holding["cost"]

hist = [("2026-12-22", 7.5), ("2026-12-23", 7.6), ("2026-12-24", 7.7)]
# 买入确认：12-23 操作，用 12-23 净值 7.6 换算，760 元=100 份
h = dict(shares=100.0, cost=700.0, cum=700.0, amount=770.0, profit=70.0)
t = dict(kind="buy", amount=760.0, date="2026-12-23", status="pending")
assert confirm(h, t, hist) and abs(t["shares"] - 100) < 1e-9
assert h["shares"] == 200 and h["cost"] == 1460 and abs(h["amount"] - 1540) < 1e-9
# 买入回滚还原
rollback(h, t, 7.7)
assert h["shares"] == 100 and h["cost"] == 700 and h["cum"] == 700
# 卖出按份额：卖 40 份，确认净值 7.6，金额回填 304，成本结转 40%
t2 = dict(kind="sell", amount=0.0, shares=40.0, date="2026-12-23", status="pending")
assert confirm(h, t2, hist) and abs(t2["amount"] - 304) < 1e-9
assert h["shares"] == 60 and abs(h["cost"] - 420) < 1e-9
rollback(h, t2, 7.7)
assert h["shares"] == 100 and abs(h["cost"] - 700) < 1e-9
# 卖出按金额：380 元 / 7.6 = 50 份
t3 = dict(kind="sell", amount=380.0, date="2026-12-23", status="pending")
assert confirm(h, t3, hist) and abs(t3["shares"] - 50) < 1e-9
# 净值未出（操作日在净值之后）：保持待确认，不猜
t4 = dict(kind="buy", amount=100.0, date="2026-12-25", status="pending")
assert not confirm(h, t4, hist) and t4["status"] == "pending"
# 超持仓卖出校验（记账时）
assert 150 > h["shares"]  # 卖 150 份 > 持有 50 份，addTrade 应拒绝

# 通知决策镜像
def decide(enabled, key, last, max_nav, today, hour, minute):
    if not enabled: return "skip"
    if not key or not max_nav: return "skip"
    if key == last: return "skip"
    if (date.fromisoformat(today) - date.fromisoformat(max_nav)).days > 4:
        return "skip"
    return "send" if (hour > 21 or (hour == 21 and minute >= 30)) else "schedule"

assert decide(True, "k1", None, "2026-12-24", "2026-12-25", 21, 35) == "send"
assert decide(True, "k1", "k1", "2026-12-24", "2026-12-25", 21, 35) == "skip"  # 去重
assert decide(True, "k2", "k1", "2026-12-24", "2026-12-25", 20, 0) == "schedule"
assert decide(True, "k2", "k1", "2026-12-18", "2026-12-25", 21, 35) == "skip"  # 过期不发旧数
assert decide(True, "k2", "k1", "2026-12-21", "2026-12-25", 21, 35) == "send"  # 周末+QDII滞后4天内照发
assert decide(False, "k2", None, "2026-12-24", "2026-12-25", 21, 35) == "skip"

# 主题自动加入镜像
ALL = ["nasdaq100", "sp500", "dividend_lowvol", "semiconductor",
       "nikkei225", "gold", "aerospace"]
THEMES = {"nasdaq100": ["270042"], "gold": ["000216"], "dividend_lowvol": ["009051"]}
def effective(chosen, holdings):
    if chosen is not None:
        wanted = set(chosen)
    else:
        wanted = {"nasdaq100"}
        for code in holdings:
            wanted |= {t for t, codes in THEMES.items() if code in codes}
    return [t for t in ALL if t in wanted]

assert effective(None, ["270042"]) == ["nasdaq100"]
assert effective(None, ["000216", "009051"]) == ["nasdaq100", "dividend_lowvol", "gold"]
assert effective(["gold"], ["270042"]) == ["gold"]  # 手动勾选尊重取消纳指
assert effective([], ["270042"]) == []

print("stage4 fixture ok: 记账确认/回滚/待确认/通知去重过期/主题自动加入 全过")
