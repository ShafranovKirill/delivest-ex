#!/usr/bin/env python3
"""Exact legacy exceptions for server context dependencies."""
import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "scripts/athena_graph_exceptions.json"
MODULE = re.compile(r"\bdefmodule\s+(Delivest(?:Web)?(?:\.[A-Za-z0-9_]+)+)")
FULL = re.compile(r"\bDelivest(?:Web)?(?:\.[A-Z][A-Za-z0-9_]+)+")
ALIAS = re.compile(r"\balias\s+(Delivest(?:Web)?(?:\.[A-Z][A-Za-z0-9_]+)+)(?:\s*,\s*as:\s*([A-Z][A-Za-z0-9_]*))?")
CALL = re.compile(r"\b([A-Z][A-Za-z0-9_]*)\s*\.")
DOT = re.compile(r'^  "([^"]+)" -> "([^"]+)"(?: \[label="\(([^)]+)\)"\])?', re.M)


# D08 transaction participants are private to the named coordinators.
DELIVERY_PORTS = {
    "lib/delivest/couriers/manual_delivery.ex": {"lib/delivest/oms/orders/status_change.ex"},
    "lib/delivest/couriers/delivery_evidence.ex": {"lib/delivest/delivery_measurement.ex"},
    "lib/delivest/oms/orders/delivery_facts.ex": {"lib/delivest/delivery_measurement.ex"},
    "lib/delivest/completion_lock.ex": {"lib/delivest/marketing.ex", "lib/delivest/oms/orders/status_change.ex"},
}

# D09 handlers are registered outside Events. Neither delivery nor registry
# may depend on a concrete subscriber, capture implementation, or OMS notifier.
EVENT_HANDLER_INTERNALS = {
    "lib/delivest/payments/capture_attempt.ex",
    "lib/delivest/oms/orders/notifier.ex",
    "lib/delivest/oms/order.ex",
    "lib/delivest/couriers/order_subscriber.ex",
    "lib/delivest/fiscal/order_subscriber.ex",
    "lib/delivest/integrations/crm/order_subscriber.ex",
    "lib/delivest/loyalty/order_subscriber.ex",
    "lib/delivest/oms/kitchen/order_subscriber.ex",
    "lib/delivest/payments/order_subscriber.ex",
    "lib/delivest/push/order_subscriber.ex",
}


# Public D12 adapters. Exact callers only. The DDD contract also binds the
# module, operation, arity, expression and maximum number of occurrences.
CLIENT_CART = "lib/delivest_web/controllers/client/cart/cart_controller.ex"
D12_PORTS = {
    ("lib/delivest/oms/cart/client_commands.ex", CLIENT_CART),
    ("lib/delivest/oms/checkout/preview.ex", CLIENT_CART),
    ("lib/delivest/oms/order_history.ex", "lib/delivest_web/controllers/client/order/order_controller.ex"),
    ("lib/delivest/analytics/staff_reports.ex", "lib/delivest_web/live/staff/statistics_live/index.ex"),
    ("lib/delivest/oms/cart/commands.ex", "lib/delivest_web/live/staff/order_live/order_form.ex"),
    ("lib/delivest/loyalty/redeem.ex", "lib/delivest/oms/checkout/preview.ex"),
    ("lib/delivest/loyalty/rewards.ex", "lib/delivest/oms/checkout/preview.ex"),
}


# Operators enter through named CLI commands or the trusted release RPC.
# Apply this before the public-facade shortcut, including indirect core callers.
RELEASE = "lib/delivest/release.ex"
SEED = "lib/delivest/example_seed.ex"
MAINTENANCE = "lib/delivest/maintenance_task.ex"
OPS_CALLERS = {
    RELEASE: {"lib/mix/tasks/delivest/create_admin.ex"},
    SEED: {f"lib/mix/tasks/delivest/seed_{part}.ex" for part in ("branch", "catalog", "stocks")},
    "lib/delivest/managed_storage.ex": {RELEASE},
    MAINTENANCE: {RELEASE, SEED},
}


def kind(source, target):
    if target in OPS_CALLERS:
        if target == MAINTENANCE and source.startswith("lib/mix/tasks/"):
            return None  # The macro verifies the task module and operation.
        return None if source in OPS_CALLERS[target] else "privileged_operation"
    if target.startswith("lib/mix/tasks/") and source.startswith("lib/delivest") and source != MAINTENANCE:
        return "privileged_operation"
    if (target, source) in D12_PORTS:
        return None
    # D11 providers are selected in the application assembly, never from their
    # former consumer's private implementation.
    if (source == "lib/delivest/background.ex" or source.startswith("lib/delivest/background/")) and (
        target in {"lib/delivest/analytics.ex", "lib/delivest/segments.ex",
                   "lib/delivest/marketing.ex", "lib/delivest/notifications.ex"}
        or target.startswith(("lib/delivest/analytics/", "lib/delivest/segments/",
                              "lib/delivest/marketing/", "lib/delivest/notifications/"))
    ):
        return "background_provider_internal"
    if source == "lib/delivest/maintenance/registry.ex" and target.startswith("lib/delivest/integrations/"):
        return "maintenance_provider_internal"
    if source == "lib/delivest/oms/order_events.ex" and target == "lib/delivest/integrations/yandex_ads.ex":
        return "order_event_attribution_internal"
    if source == "lib/delivest/analytics.ex" and target == "lib/delivest/oms/order_scopes.ex":
        return "analytics_order_scope_internal"
    if (source == "lib/delivest/segments.ex" or source.startswith("lib/delivest/segments/")) and (target == "lib/delivest/marketing.ex" or target.startswith("lib/delivest/marketing/")):
        return "segments_marketing_internal"
    if (source == "lib/delivest/notifications.ex" or source.startswith("lib/delivest/notifications/")) and (target == "lib/delivest/marketing.ex" or target.startswith("lib/delivest/marketing/")):
        return "notifications_marketing_internal"
    if source == "lib/delivest/marketing.ex" and target == "lib/delivest/promo/issuing.ex":
        return "marketing_promo_issuing_internal"
    if source.startswith("lib/delivest/HTTP/") and (
        target == "lib/delivest/integrations.ex" or target.startswith("lib/delivest/integrations/")
    ):
        return "transport_to_integrations"
    if source in {"lib/delivest/net/catalogs.ex", "lib/delivest/net/stops.ex"} and (
        target == "lib/delivest/integrations/channels.ex" or target.startswith("lib/delivest/integrations/channels/")
    ):
        return "catalog_to_channels"
    if source.startswith("lib/delivest/events/") and target in EVENT_HANDLER_INTERNALS:
        return "event_handler_internal"
    if ((source.startswith("lib/delivest/oms/") and target.startswith("lib/delivest/payments/")
         and target != "lib/delivest/payments/payment.ex")
        or (source.startswith("lib/delivest/payments/") and target.startswith("lib/delivest/oms/orders/"))):
        return "payment_command_internal"
    if target in DELIVERY_PORTS:
        return None if source in DELIVERY_PORTS[target] else "delivery_internal"
    if source == "lib/delivest_web.ex" or source.startswith("lib/delivest_web/"):
        if target == "lib/delivest/repo.ex":
            return "web_repo"
        if target.startswith("lib/delivest/") and target.count("/") > 2:
            return "web_internal"
        return None
    if source.startswith("lib/mix/tasks/"):
        if target.startswith("lib/delivest/") and target.count("/") > 2:
            return "task_internal"
        return None
    if not source.startswith("lib/delivest/"):
        return None
    if target == "lib/delivest_web.ex" or target.startswith("lib/delivest_web/"):
        return "core_to_web"
    if not target.startswith("lib/delivest/"):
        return None
    if target == "lib/delivest/oms/checkout/transaction.ex" and source not in {
        "lib/delivest/oms/order_service.ex",
        "lib/delivest/oms/orders.ex",
    }:
        return "checkout_internal"
    if target == "lib/delivest/oms/orders/create.ex" and source != "lib/delivest/oms/checkout/transaction.ex":
        return "checkout_owner"
    src = source.split("/")[2].split(".")[0]
    dst = target.split("/")[2].split(".")[0]
    if source in {"lib/delivest/oms/cart/read.ex", "lib/delivest/oms/cart/commands.ex"} and (
        target.startswith("lib/delivest/oms/orders/")
        or target.startswith("lib/delivest/orders/")
    ):
        return "cart_orders_internal"
    # D05 also covers top-level facades, which internal_context normally allows.
    if src in {"net", "menu_cache"} and dst in {"popular", "popular_selection", "storefront"}:
        return "catalog_composition"
    return "internal_context" if src != dst and target.count("/") > 2 else None


def collect():
    paths = sorted(p for p in (ROOT / "lib").rglob("*") if p.suffix in {".ex", ".heex"})
    modules = {m.group(1): p.relative_to(ROOT).as_posix() for p in paths if p.suffix == ".ex"
               for m in MODULE.finditer(p.read_text())}
    edges = set()
    for path in paths:
        src = path.relative_to(ROOT).as_posix()
        data = path.read_text()
        for m in FULL.finditer(data):
            name = m.group()
            while name and name not in modules:
                name = name.rpartition(".")[0]
            if name in modules:
                edges.add((src, modules[name], "static"))
        aliases = {m.group(2) or m.group(1).split(".")[-1]: m.group(1) for m in ALIAS.finditer(data)}
        for m in CALL.finditer(data):
            if aliases.get(m.group(1)) in modules:
                edges.add((src, modules[aliases[m.group(1)]], "alias"))
    with tempfile.TemporaryDirectory() as directory:
        output = Path(directory) / "xref.dot"
        proc = subprocess.run(["mix", "xref", "graph", "--format", "dot", "--no-compile", "--output", str(output)], cwd=ROOT, capture_output=True, text=True)
        if proc.returncode:
            raise RuntimeError(proc.stderr)
        xref = DOT.findall(output.read_text())
        if not xref:
            raise RuntimeError("Mix xref graph contains no edges")
        edges.update((a, b, "xref:" + (label or "runtime")) for a, b, label in xref)
    result = {}
    for src, dst, evidence in edges:
        if src == dst:
            continue
        reason = kind(src, dst)
        if reason:
            result.setdefault((src, dst, reason), set()).add(evidence)
    return edges, result


def inventory(edges):
    patterns = {"dynamic_apply": r"\bapply\s*\(", "module_concat": r"\bModule\.concat\s*\(",
                "task_oban": r"\b(?:Task\.|Oban\.|use\s+Oban\.Worker)",
                "macro_use": r"\b(?:use|require|import)\s+[A-Z]", "schema": r"\b(?:schema|embedded_schema)\b",
                "repo_preload": r"\bRepo\.(?:preload|all|one|insert|update|delete|get|get_by)\b"}
    found = {name: [] for name in patterns}
    for path in sorted((ROOT / "lib").rglob("*")):
        if path.suffix not in {".ex", ".heex"}:
            continue
        data = path.read_text()
        for name, pattern in patterns.items():
            for match in re.finditer(pattern, data):
                found[name].append(f"{path.relative_to(ROOT)}:{data.count(chr(10), 0, match.start()) + 1}")
    reverse = sorted((a, b, label) for a, b, label in edges
                     if a.startswith("lib/delivest/") and b.startswith("lib/delivest/")
                     and a.split("/")[2].split(".")[0] == b.split("/")[2].split(".")[0]
                     and a.count("/") > 2 and b.count("/") == 2)
    return found, reverse


def cycle_edges(edges):
    def context(path):
        if path.startswith("lib/delivest_web"):
            return "Web"
        if path.startswith("lib/delivest/"):
            return path.split("/")[2].split(".")[0]
        return None
    links = {(context(a), context(b)) for a, b, _ in edges}
    links = {(a, b) for a, b in links if a and b and a != b}
    nodes = set().union(*(set(pair) for pair in links)) if links else set()
    reach = {node: {node} for node in nodes}
    for a, b in links:
        reach[a].add(b)
    for pivot in nodes:
        for node in nodes:
            if pivot in reach[node]:
                reach[node].update(reach[pivot])
    return sorted([a, b] for a, b in links if a in reach[b])


def compare(now, old):
    expected = {(e["consumer"], e["target"], e["reason"]) for e in old}
    return sorted(set(now) - expected), sorted(expected - set(now))


def validate(old):
    keys = set()
    for row in old:
        if not all(isinstance(row.get(field), str) and row[field].strip()
                   for field in ("consumer", "target", "reason", "owner", "remove_when")):
            raise ValueError(f"incomplete graph exception: {row}")
        if row["reason"] in {"task_internal", "core_to_web"} or row["consumer"] in {RELEASE, SEED}:
            for field in ("justification", "target_stage", "review_date", "rejection_example"):
                if not row.get(field):
                    raise ValueError(f"unreviewed technical exception ({field}): {row}")
        key = (row["consumer"], row["target"], row["reason"])
        if key in keys:
            raise ValueError(f"duplicate graph exception: {key}")
        keys.add(key)


def cycle_exceptions(cycles):
    return {(source, target, "context_cycle"): {"cycle"} for source, target in cycles}


def owner(source):
    if source.startswith("lib/delivest_web"):
        return "Web"
    if source.startswith("lib/mix/tasks/"):
        return "Mix.Tasks"
    if source.startswith("lib/delivest/"):
        return source.split("/")[2].split(".")[0]
    return source


def selftest():
    for target, callers in OPS_CALLERS.items():
        for caller in callers:
            assert kind(caller, target) is None
        for caller in (CLIENT_CART, "lib/delivest/oms.ex"):
            assert kind(caller, target) == "privileged_operation"
    assert kind(CLIENT_CART, "lib/mix/tasks/delivest/events.ex") == "privileged_operation"
    for target, caller in D12_PORTS:
        assert kind(caller, target) is None
        assert kind(caller + ".other", target) in {"web_internal", "internal_context"}
    assert kind(CLIENT_CART, "lib/delivest/oms/cart_promo.ex") == "web_internal"
    assert kind(CLIENT_CART, "lib/delivest/oms/cart/commands.ex") == "web_internal"
    for source, target, reason in (
        ("background.ex", "analytics/reports/refresh.ex", "background_provider_internal"),
        ("background/registry.ex", "analytics.ex", "background_provider_internal"),
        ("background/worker.ex", "notifications.ex", "background_provider_internal"),
        ("background.ex", "segments/refresh.ex", "background_provider_internal"),
        ("background.ex", "marketing/worker.ex", "background_provider_internal"),
        ("background.ex", "notifications/source_registry.ex", "background_provider_internal"),
        ("maintenance/registry.ex", "integrations/crm/frontpad_stop_refresh.ex", "maintenance_provider_internal"),
        ("oms/order_events.ex", "integrations/yandex_ads.ex", "order_event_attribution_internal"),
        ("analytics.ex", "oms/order_scopes.ex", "analytics_order_scope_internal"),
        ("segments/registry.ex", "marketing/segment_impact.ex", "segments_marketing_internal"),
        ("segments.ex", "marketing.ex", "segments_marketing_internal"),
        ("notifications/source_registry.ex", "marketing.ex", "notifications_marketing_internal"),
        ("notifications.ex", "marketing.ex", "notifications_marketing_internal"),
        ("marketing.ex", "promo/issuing.ex", "marketing_promo_issuing_internal"),
    ):
        assert kind("lib/delivest/" + source, "lib/delivest/" + target) == reason
    assert kind("lib/delivest/notifications/source_registry.ex",
                "lib/delivest/marketing/segment_impact.ex") == "notifications_marketing_internal"
    assert kind("config/config.exs", "lib/delivest/analytics/reports/refresh.ex") is None
    for target in ("integrations.ex", "integrations/journal.ex", "integrations/journal/mask.ex"):
        assert kind("lib/delivest/HTTP/client.ex", "lib/delivest/" + target) == "transport_to_integrations"
    for source in ("catalogs.ex", "stops.ex"):
        assert kind("lib/delivest/net/" + source, "lib/delivest/integrations/channels.ex") == "catalog_to_channels"
    assert kind("lib/delivest/integrations/assembly.ex", "lib/delivest_web/endpoint.ex") == "core_to_web"
    assert kind("config/config.exs", "lib/delivest/integrations/journal.ex") is None
    for source in ("lib/delivest/events/deliver_worker.ex", "lib/delivest/events/registry.ex"):
        for target in EVENT_HANDLER_INTERNALS:
            assert kind(source, target) == "event_handler_internal"
    assert kind("config/config.exs", "lib/delivest/payments/order_subscriber.ex") is None
    assert kind("lib/delivest/oms/checkout/transaction.ex",
                "lib/delivest/payments/online/response.ex") == "payment_command_internal"
    assert kind("lib/delivest/payments/online.ex",
                "lib/delivest/oms/orders/status_change.ex") == "payment_command_internal"
    assert kind("lib/delivest/oms/orders/status_change.ex",
                "lib/delivest/payments/payment.ex") == "internal_context"
    assert kind("lib/delivest/payments/order_subscriber.ex",
                "lib/delivest/oms/order.ex") == "internal_context"
    for target, coordinators in DELIVERY_PORTS.items():
        for source in coordinators:
            assert kind(source, target) is None
        for source in ("lib/delivest/oms.ex", "lib/delivest/couriers.ex",
                       "lib/delivest_web/live/order.ex", "lib/mix/tasks/order.ex"):
            assert kind(source, target) == "delivery_internal"
    transaction = "lib/delivest/oms/checkout/transaction.ex"
    create = "lib/delivest/oms/orders/create.ex"
    for source in ("lib/delivest/oms/order_service.ex", "lib/delivest/oms/orders.ex"):
        assert kind(source, transaction) != "checkout_internal"
    assert kind(transaction, create) != "checkout_owner"
    for source in ("lib/delivest/oms.ex", "lib/delivest/oms/cart/commands.ex", create):
        assert kind(source, transaction) == "checkout_internal"
    for source in ("lib/delivest/oms/orders.ex", "lib/delivest/oms/order_service.ex",
                   "lib/delivest/oms/cart/commands.ex"):
        assert kind(source, create) == "checkout_owner"
    assert kind("lib/delivest_web/live/staff/order.ex", transaction) == "web_internal"
    assert kind("lib/mix/tasks/order.ex", transaction) == "task_internal"
    for source in ("oms/cart/read.ex", "oms/cart/commands.ex"):
        for target in ("oms/orders/create.ex", "orders/create.ex"):
            expected = "checkout_owner" if target == "oms/orders/create.ex" else "cart_orders_internal"
            assert kind("lib/delivest/" + source, "lib/delivest/" + target) == expected
        assert kind("lib/delivest/" + source, "lib/delivest/oms/orders.ex") != "cart_orders_internal"
    for source in ("net.ex", "net/catalogs.ex", "net/public_offers.ex", "menu_cache.ex"):
        for target in ("popular.ex", "popular_selection.ex", "storefront.ex", "storefront/menu.ex"):
            assert kind("lib/delivest/" + source, "lib/delivest/" + target) == "catalog_composition"
    assert kind("lib/delivest/storefront/menu.ex", "lib/delivest/popular_selection.ex") is None
    a = ("lib/delivest/payments.ex", "lib/delivest_web/components/staff/pagination_policy.ex", "core_to_web")
    b = ("lib/delivest/fiscal.ex", "lib/delivest_web/components/staff/pagination_policy.ex", "core_to_web")
    exception = [{"consumer": a[0], "target": a[1], "reason": a[2]}]
    assert compare({a: {"alias"}}, exception) == ([], [])
    assert compare({a: {"alias"}, b: {"xref"}}, exception)[0] == [b]
    assert compare({}, exception)[1] == [a]
    assert compare({a: {"static"}}, [])[0] == [a]
    assert kind(a[0], a[1]) == "core_to_web"
    assert kind("lib/delivest_web/live/example.ex", "lib/delivest/repo.ex") == "web_repo"
    assert kind("lib/delivest_web.ex", "lib/delivest/repo.ex") == "web_repo"
    assert kind("lib/delivest/health.ex", "lib/delivest_web.ex") == "core_to_web"
    assert cycle_edges({("lib/delivest/payments.ex", "lib/delivest/fiscal.ex", "xref:runtime")}) == []
    assert len(cycle_edges({("lib/delivest/payments.ex", "lib/delivest/fiscal.ex", "xref:runtime"), ("lib/delivest/fiscal.ex", "lib/delivest/payments.ex", "xref:runtime")})) == 2
    assert compare(cycle_exceptions([["Fiscal", "Payments"]]), [
        {"consumer": "Fiscal", "target": "Payments", "reason": "context_cycle"}]) == ([], [])
    complete = [{**exception[0], "owner": "payments", "remove_when": "move policy"}]
    try:
        validate(complete)
    except ValueError as exc:
        assert "unreviewed technical exception" in str(exc)
    else:
        raise AssertionError("technical edge without review accepted")
    complete[0].update(justification="fixture", target_stage="D14", review_date="2027-01-01",
                       rejection_example="extra occurrence")
    validate(complete)
    try:
        validate(complete + complete)
    except ValueError:
        pass
    else:
        raise AssertionError("duplicate exception accepted")
    # Exercise the actual collector, including alias resolution, against a temporary file.
    fixture = ROOT / "lib/delivest_web/athena_graph_probe.ex"
    if fixture.exists():
        raise RuntimeError(f"fixture path occupied: {fixture}")
    try:
        fixture.write_text("defmodule DelivestWeb.AthenaGraphProbe do\n  alias Delivest.Repo\n  def probe, do: Repo.all([])\nend\n")
        _edges, observed = collect()
        candidate = ("lib/delivest_web/athena_graph_probe.ex", "lib/delivest/repo.ex", "web_repo")
        assert candidate in observed and "alias" in observed[candidate]
        assert compare({candidate: observed[candidate]}, [])[0] == [candidate]
    finally:
        fixture.unlink(missing_ok=True)
    print("athena graph selftest: pass")


def main():
    parser = argparse.ArgumentParser()
    for option in ("report", "baseline", "check", "selftest"):
        parser.add_argument("--" + option, action="store_true")
    args = parser.parse_args()
    if args.selftest:
        selftest()
        return 0
    edges, now = collect()
    cycles = cycle_edges(edges)
    now.update(cycle_exceptions(cycles))
    if args.report:
        markers, reverse = inventory(edges)
        print(json.dumps({"edges": sorted(edges), "cycle_edges": cycles, "violations": [{"consumer": a, "target": b, "reason": c, "evidence": sorted(v)} for (a, b, c), v in sorted(now.items())], "markers": markers, "reverse_facade_edges": reverse}, indent=2))
        return 0
    if args.baseline:
        data = [{"consumer": a, "target": b, "reason": c,
                 "owner": a if c == "context_cycle" else owner(a),
                 "remove_when": "break cycle or remove direction" if c == "context_cycle" else "consumer uses the target context facade or shared policy"}
                for a, b, c in sorted(now)]
        validate(data)
        BASE.write_text(json.dumps(data, indent=2) + "\n")
        print("recorded", len(data), "exact exceptions")
        return 0
    old = json.loads(BASE.read_text())
    validate(old)
    added, stale = compare(now, old)
    print(f"athena graph: edges={len(edges)} violations={len(now)} exceptions={len(old)} new={len(added)} stale={len(stale)}")
    for label, rows in (("NEW", added), ("STALE", stale)):
        for row in rows:
            print(label, *row)
    return bool(added or stale)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError) as error:
        print(error, file=sys.stderr)
        sys.exit(2)
