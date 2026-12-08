import contextlib
import io
import json
import shutil
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import benchlib  # noqa: E402
import compare  # noqa: E402
import run  # noqa: E402

FIXTURES = Path(__file__).resolve().parent / "fixtures"


def load(rel):
    return json.loads((FIXTURES / rel).read_text())


class MetricTests(unittest.TestCase):
    def test_single_ui_thread(self):
        r = load("metalgraphics/s4-scroll-n1000-w1-r1.json")
        self.assertAlmostEqual(benchlib.metric(r, "ui_cpu_median"), 0.30)
        self.assertAlmostEqual(benchlib.metric(r, "ui_cpu_p95"), 0.54)
        self.assertEqual(len(benchlib.ui_threads(r)), 1)
        self.assertEqual(len(benchlib.host_threads(r)), 1)

    def test_max_across_ui_threads_and_rates(self):
        r = load("metalgraphics/s8-windows-n500-w3-r1.json")
        self.assertEqual(len(benchlib.ui_threads(r)), 3)
        self.assertAlmostEqual(benchlib.metric(r, "ui_cpu_median"), 0.30)
        # lateTicks 2 + 3 + 1 over 8 s, per minute; the host thread does not count
        self.assertAlmostEqual(benchlib.metric(r, "late_ticks_per_min"), 45.0)
        self.assertAlmostEqual(benchlib.metric(r, "missed_ticks_per_min"), 45.0)

    def test_process_and_frame_metrics(self):
        r = load("metalgraphics/s4-scroll-n1000-w1-r1.json")
        self.assertEqual(benchlib.metric(r, "cpu_percent"), 12.0)
        self.assertEqual(benchlib.metric(r, "total_cpu_percent"), 15.0)
        self.assertEqual(benchlib.metric(r, "footprint_mb"), 120)
        self.assertEqual(benchlib.metric(r, "launch_ms"), 350)
        self.assertAlmostEqual(benchlib.metric(r, "frame_median"), 0.40)
        self.assertEqual(benchlib.metric(r, "frames_drawn"), 470)

    def test_missing_windowserver_and_frames(self):
        r = load("swiftui/s4-scroll-n10000-w1-r1.json")
        self.assertIsNone(benchlib.metric(r, "ws_cpu_percent"))
        self.assertTrue(benchlib.ws_missing(r))
        self.assertEqual(benchlib.metric(r, "total_cpu_percent"), 41.0)
        self.assertIsNone(benchlib.metric(r, "frame_median"))

    def test_config_key_and_machine_id(self):
        r = load("swiftui/s4-scroll-n10000-w1-list-r1.json")
        self.assertEqual(benchlib.config_key(r), ("s4-scroll", 10000, 1, "list"))
        self.assertEqual(benchlib.config_name(benchlib.config_key(r)), "s4-scroll-n10000-w1-list")
        self.assertEqual(benchlib.machine_id(r), "Mac15,9-60hz".replace(",", "_"))
        self.assertEqual(benchlib.machine_id({"machine": {"model": "a b/c", "displayHz": 120}}), "a_b_c-120hz")

    def test_load_results_skips_non_results(self):
        results = benchlib.load_results([FIXTURES])
        self.assertEqual(len(results), 11)  # meta.json has no "schema"
        self.assertTrue(all("_path" in r for r in results))


class AggregateTests(unittest.TestCase):
    def setUp(self):
        self.agg = benchlib.aggregate(benchlib.load_results([FIXTURES]))

    def test_median_min_max(self):
        e = self.agg[("metalgraphics", ("s4-scroll", 1000, 1, ""))]
        m = e["ui_cpu_median"]
        self.assertAlmostEqual(m["median"], 0.32)
        self.assertAlmostEqual(m["min"], 0.30)
        self.assertAlmostEqual(m["max"], 0.34)
        self.assertEqual(m["runs"], 2)
        self.assertEqual(e["invalid"], 0)

    def test_invalid_excluded_and_counted(self):
        e = self.agg[("swiftui", ("s4-scroll", 1000, 1, ""))]
        self.assertEqual(e["invalid"], 1)
        self.assertEqual(e["valid"], 1)
        self.assertAlmostEqual(e["ui_cpu_median"]["median"], 0.90)  # not dragged to 0.45 by the failed run
        self.assertEqual(e["ui_cpu_median"]["runs"], 1)

    def test_variants_are_separate_groups(self):
        self.assertIn(("swiftui", ("s4-scroll", 10000, 1, "list")), self.agg)
        self.assertIn(("swiftui", ("s4-scroll", 10000, 1, "")), self.agg)

    def test_ws_missing_counted(self):
        self.assertEqual(self.agg[("swiftui", ("s4-scroll", 10000, 1, ""))]["ws_missing"], 1)


class EvaluateTests(unittest.TestCase):
    BASE = {"s4-scroll-n10000-w1": {"frame_median": 0.40, "frame_p95": 0.80, "ui_cpu_median": 0.30,
                                    "footprint_mb": 100.0, "quiet_cpu_percent": 0.1}}

    def verdict(self, now, base=None):
        rows = run.evaluate(base or self.BASE, {"s4-scroll-n10000-w1": now})
        return rows, run.failing_configs(rows)

    def test_pass(self):
        rows, failing = self.verdict({"frame_median": 0.41, "frame_p95": 0.85, "ui_cpu_median": 0.31,
                                      "footprint_mb": 105.0, "quiet_cpu_percent": 0.1})
        self.assertEqual(failing, [])
        self.assertTrue(all(r["status"] == "PASS" for r in rows))
        self.assertEqual(len(rows), 5)

    def test_frame_median_fails_at_plus_20_percent(self):
        rows, failing = self.verdict({"frame_median": 0.48, "frame_p95": 0.80, "ui_cpu_median": 0.30,
                                      "footprint_mb": 100.0, "quiet_cpu_percent": 0.1})
        self.assertEqual(failing, ["s4-scroll-n10000-w1"])
        bad = [r for r in rows if r["status"] == "FAIL"]
        self.assertEqual([r["metric"] for r in bad], ["frame_median"])
        self.assertAlmostEqual(bad[0]["change"], 20.0)

    def test_p95_and_footprint_limits(self):
        _, failing = self.verdict({"frame_p95": 1.05})  # +31 % > 25 %
        self.assertTrue(failing)
        _, failing = self.verdict({"frame_p95": 0.95})  # +19 % < 25 %
        self.assertFalse(failing)
        _, failing = self.verdict({"footprint_mb": 125.0})  # +25 % > 20 %
        self.assertTrue(failing)

    def test_floor_ignores_tiny_baselines(self):
        base = {"s4-scroll-n10000-w1": {"frame_median": 0.02, "ui_cpu_median": 0.02, "footprint_mb": 0.5}}
        # +100 % but only 0.02 ms / 0.5 MB in absolute terms: noise
        _, failing = self.verdict({"frame_median": 0.04, "ui_cpu_median": 0.04, "footprint_mb": 1.0}, base)
        self.assertEqual(failing, [])
        # past the floor too
        _, failing = self.verdict({"frame_median": 0.08}, base)
        self.assertTrue(failing)

    def test_quiet_rule_is_absolute_and_scenario_bound(self):
        _, failing = self.verdict({"quiet_cpu_percent": 0.6})
        self.assertTrue(failing)
        _, failing = self.verdict({"quiet_cpu_percent": 0.5})
        self.assertFalse(failing)
        # s2-redraw animates forever, so the rule does not apply
        rows = run.evaluate({"s2-redraw-n500-w1": {"quiet_cpu_percent": 5.0}},
                            {"s2-redraw-n500-w1": {"quiet_cpu_percent": 5.0}})
        self.assertEqual(run.failing_configs(rows), [])

    def test_quiet_rule_without_baseline_entry(self):
        rows = run.evaluate({}, {"s1-static-n1000-w1": {"quiet_cpu_percent": 2.0}})
        self.assertEqual(run.failing_configs(rows), ["s1-static-n1000-w1"])

    def test_no_valid_run_fails_and_unknown_config_skips(self):
        rows = run.evaluate(self.BASE, {"s4-scroll-n10000-w1": {}})
        self.assertEqual(run.failing_configs(rows), ["s4-scroll-n10000-w1"])
        rows = run.evaluate({}, {"s5-edits-n1000-w1": {"frame_median": 9.0}})
        self.assertEqual([r["status"] for r in rows], ["SKIP"])

    def test_summarize_and_baseline_roundtrip(self):
        agg = benchlib.aggregate(benchlib.load_results([FIXTURES]))
        cur = run.summarize(agg)
        self.assertAlmostEqual(cur["s4-scroll-n1000-w1"]["frame_median"], 0.42)
        self.assertNotIn("swiftui", json.dumps(cur))
        self.assertEqual(run.failing_configs(run.evaluate(cur, cur)), [])


class CompareTests(unittest.TestCase):
    def test_report_and_charts(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, True)
        md_path = tmp / "docs" / "Benchmarks.md"
        charts = tmp / "docs" / "benchmarks"
        with contextlib.redirect_stdout(io.StringIO()):
            compare.main([str(FIXTURES), "--write", str(md_path), "--charts-dir", str(charts)])
        text = md_path.read_text()
        self.assertIn("## Summary", text)
        self.assertIn("| scenario | n | windows | MG UI CPU ms | SwiftUI UI CPU ms | ratio |", text)
        self.assertIn("2.8×", text)  # 0.90 / 0.32
        self.assertIn("## s4-scroll", text)
        self.assertIn("swiftui (list)", text)
        self.assertIn("0.32 (0.30–0.34)", text)
        self.assertIn("![](benchmarks/s4-scroll.svg)", text)
        self.assertIn("Not measured here", text)
        self.assertIn("timeout after 101s", text)
        for name in ("s4-scroll.svg", "s8-windows.svg"):
            root = ET.parse(charts / name).getroot()
            self.assertTrue(root.tag.endswith("svg"))
            self.assertEqual(root.get("width"), "640")
            self.assertEqual(root.get("height"), "320")

    def test_three_columns(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, True)
        for app, ui in (("metalgraphics", 0.50), ("swiftui", 1.00), ("immediate", 0.25)):
            for n in (100, 1000):
                d = tmp / app
                d.mkdir(exist_ok=True)
                (d / ("s1-static-n%d-w1-r1.json" % n)).write_text(json.dumps({
                    "schema": 1, "app": app, "scenario": "s1-static", "n": n, "windows": 1, "variant": "",
                    "duration": 4, "valid": True, "process": {"cpuPercent": 1.0},
                    "threads": [{"name": "main", "role": "ui", "ticks": 240, "lateTicks": 0, "missedTicks": 0,
                                 "cpuPerTickMs": {"median": ui, "p95": ui, "p99": ui},
                                 "busyPerTickMs": {"median": ui, "p95": ui}}]}))
        # a point only the immediate app has: the others show a dash
        (tmp / "immediate" / "s1-static-n1000-w1-continuous-r1.json").write_text(json.dumps({
            "schema": 1, "app": "immediate", "scenario": "s1-static", "n": 1000, "windows": 1,
            "variant": "continuous", "duration": 4, "valid": True}))
        text, charts = compare.build_report([tmp])
        self.assertIn("# MetalGraphics vs SwiftUI vs immediate-mode benchmarks", text)
        self.assertIn("| scenario | n | windows | MG UI CPU ms | SwiftUI UI CPU ms | Immediate UI CPU ms | "
                      "SwiftUI / MG | Immediate / MG |", text)
        self.assertIn("| s1-static | 100 | 1 | 0.50 | 1.00 | 0.25 | 2.0× | 0.5× |", text)
        self.assertIn("immediate (continuous)", text)
        self.assertIn("immediate", charts["s1-static"])
        ET.fromstring(charts["s1-static"])

    def test_two_apps_keep_two_column_layout(self):
        text, _ = compare.build_report([FIXTURES])
        self.assertNotIn("Immediate UI CPU ms", text)
        self.assertIn("| MG UI CPU ms | SwiftUI UI CPU ms | ratio |", text)

    def test_stdout_without_write(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            compare.main([str(FIXTURES)])
        self.assertIn("# MetalGraphics vs SwiftUI benchmarks", buf.getvalue())

    def test_no_chart_for_single_point(self):
        text, charts = compare.build_report([FIXTURES / "metalgraphics" / "s4-scroll-n1000-w1-r1.json"])
        self.assertEqual(charts, {})

    def test_log_axis_when_spanning_100x(self):
        svg = compare.svg_chart("t", "n", [("a", [(100, 1.0), (10000, 2.0)])], True)
        self.assertIn("log scale", svg)
        ET.fromstring(svg)


class MatrixTests(unittest.TestCase):
    def test_quick_is_ten_configs(self):
        q = run.build_matrix("quick")
        self.assertEqual(len(q), 10)
        self.assertEqual([c.n for c in q], [1000, 500, 100, 10000, 1000, 100, 200, 500, 5, 200])
        self.assertEqual(q[7].windows, 3)
        self.assertTrue(all(c.variant == "" and c.apps == run.ALL for c in q))

    def test_full_counts(self):
        f = run.build_matrix("full")
        self.assertEqual(len(f), 49)
        by = lambda s: [c for c in f if c.scenario == s]
        self.assertEqual(len(by("s1-static")), 6)
        self.assertEqual(len(by("s2-redraw")), 12)
        self.assertEqual(len(by("s6-fanout")), 6)
        self.assertEqual(len(by("s8-windows")), 3)
        self.assertEqual([c.n for c in by("s10-rich")], [200, 1000])
        self.assertEqual({c.windows for c in by("s8-windows")}, {1, 3, 6})

    def test_variant_app_filtering(self):
        f = run.build_matrix("full")
        planned = run.plan_runs(f, run.ALL, 1)
        for p in planned:
            if p.config.variant in ("full",):
                self.assertIn(p.app, ("metalgraphics", "immediate"))
            if p.config.variant in ("tuned", "list", "material"):
                self.assertEqual(p.app, "swiftui")
            if p.config.variant == "continuous":
                self.assertEqual(p.app, "immediate")
        lazy = [p for p in planned if p.config.variant == "lazy"]
        self.assertEqual({p.app for p in lazy}, {"metalgraphics", "swiftui", "immediate"})
        full = [p for p in planned if p.config.variant == "full"]
        self.assertEqual({p.app for p in full}, {"metalgraphics", "immediate"})
        only_mg = run.plan_runs(f, ("metalgraphics",), 1)
        self.assertTrue(all(p.app == "metalgraphics" for p in only_mg))

    def test_scenario_filter(self):
        f = run.build_matrix("full", ["s4-scroll"])
        self.assertEqual({c.scenario for c in f}, {"s4-scroll"})
        self.assertEqual(len(f), 6)

    def test_continuous_variant_is_immediate_only(self):
        f = run.build_matrix("full")
        cont = [c for c in f if c.variant == "continuous"]
        self.assertEqual({(c.scenario, c.n) for c in cont},
                         {("s1-static", 1000), ("s1-static", 10000), ("s2-redraw", 0), ("s2-redraw", 100),
                          ("s2-redraw", 500), ("s6-fanout", 10), ("s6-fanout", 100), ("s6-fanout", 1000)})
        self.assertTrue(all(c.apps == (run.IM,) for c in cont))

    def test_matrix_contains_immediate(self):
        self.assertIn("immediate", run.PRODUCTS)
        self.assertEqual(run.PRODUCTS["immediate"], "BenchImmediate")
        for kind in ("quick", "full"):
            self.assertTrue(any("immediate" in c.apps for c in run.build_matrix(kind)))
        self.assertTrue(all("immediate" in c.apps for c in run.CHECK_CONFIGS))
        self.assertTrue(all("metalgraphics" in c.apps for c in run.CHECK_CONFIGS))

    def test_rotating_order_three_apps(self):
        cfgs = run.build_matrix("quick", ["s1-static"])
        planned = run.plan_runs(cfgs, run.ALL, 3)
        self.assertEqual([(p.r, p.app) for p in planned],
                         [(1, "metalgraphics"), (1, "swiftui"), (1, "immediate"),
                          (2, "swiftui"), (2, "immediate"), (2, "metalgraphics"),
                          (3, "immediate"), (3, "metalgraphics"), (3, "swiftui")])

    def test_alternating_order_two_apps(self):
        cfgs = run.build_matrix("quick", ["s1-static"])
        planned = run.plan_runs(cfgs, (run.MG, run.SW), 2)
        self.assertEqual([(p.r, p.app) for p in planned],
                         [(1, "metalgraphics"), (1, "swiftui"), (2, "swiftui"), (2, "metalgraphics")])

    def test_unknown_app_is_refused(self):
        with self.assertRaises(SystemExit):
            run.parse_apps("metalgraphics,nope", "--apps")

    def test_baseline_keys(self):
        old = {"configs": {"a": {"x": 1}}}
        self.assertEqual(run.stored_configs(old, "metalgraphics"), {"a": {"x": 1}})
        self.assertEqual(run.stored_configs(old, "immediate"), {})
        new = {"configs": {"a": 1}, "apps": {"immediate": {"configs": {"b": 2}}}}
        self.assertEqual(run.stored_configs(new, "immediate"), {"b": 2})

    def test_paths_and_args(self):
        cfg = run.Config("s4-scroll", 1000, 1, "list", ("swiftui",))
        r = run.Run(2, cfg, "swiftui")
        self.assertEqual(run.result_path("out", r).as_posix(), "out/swiftui/s4-scroll-n1000-w1-list-r2.json")
        args = run.app_args(r, 8.0, 3.0, "x.json")
        self.assertIn("--variant", args)
        self.assertEqual(args[-2:], ["--out", "x.json"])

    def test_dry_run_launches_nothing(self):
        buf = io.StringIO()
        with mock.patch.object(run.subprocess, "run") as sub, mock.patch.object(run.subprocess, "Popen") as popen, \
                contextlib.redirect_stdout(buf):
            code = run.main(["--dry-run", "--matrix", "quick"])
        self.assertEqual(code, 0)
        sub.assert_not_called()
        popen.assert_not_called()
        out = buf.getvalue()
        self.assertIn("60 runs over 10 configs", out)  # 10 configs x 3 apps x 2 runs, before any third
        self.assertIn("  immediate     s1-static", out)

    def test_failed_run_writes_error_result(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, True)
        cfg = run.Config("s1-static", 100, 1, "", ("metalgraphics",))
        r = run.Run(1, cfg, "metalgraphics")
        failed = mock.Mock(returncode=3, stdout="", stderr="boom")
        with mock.patch.object(run.subprocess, "run", return_value=failed):
            result = run.run_one(r, tmp, 2.0, 1.0)
        self.assertFalse(result["valid"])
        self.assertIn("exit code 3", result["error"])
        self.assertEqual(len(benchlib.load_results([tmp])), 1)
        agg = benchlib.aggregate(benchlib.load_results([tmp]))
        self.assertEqual(list(agg.values())[0]["invalid"], 1)

    def test_timeout_writes_error_result(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, True)
        r = run.Run(1, run.Config("s1-static", 100, 1, "", ("swiftui",)), "swiftui")
        with mock.patch.object(run, "windowserver_idle_percent", return_value=None), \
                mock.patch.object(run.subprocess, "run", side_effect=run.subprocess.TimeoutExpired("x", 1)):
            result = run.run_one(r, tmp, 2.0, 1.0)
        self.assertIn("timeout", result["error"])

    def test_check_refuses_on_battery(self):
        buf = io.StringIO()
        with mock.patch.object(run, "on_ac_power", return_value=False), \
                mock.patch.object(run.subprocess, "run") as sub, contextlib.redirect_stdout(buf):
            code = run.main(["--check"])
        self.assertEqual(code, 2)
        sub.assert_not_called()



class EfficiencyCoreRetryTests(unittest.TestCase):
    """Runs macOS kept on the efficiency cores are run again, and each retry replaces the last."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.cfg = run.Config("s2-redraw", 500, 1, "", run.BOTH)

    def write(self, r, stuck):
        result = {"schema": 1, "app": r.app, "scenario": "s2-redraw", "n": 500, "windows": 1, "variant": "",
                  "valid": not stuck, "notes": ["ran mostly on the efficiency cores: 5%"] if stuck else []}
        path = run.result_path(self.tmp, r)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(result))

    def test_a_retry_on_the_performance_cores_replaces_the_run(self):
        first = run.Run(1, self.cfg, "metalgraphics")
        fine = run.Run(1, self.cfg, "swiftui")
        self.write(first, stuck=True)
        self.write(fine, stuck=False)
        calls = []

        def fake_execute(planned, out_dir, duration, warmup, trace=None):
            calls.append([r.r for r in planned])
            for r in planned:
                self.write(r, stuck=False)

        with mock.patch.object(run, "execute", side_effect=fake_execute), contextlib.redirect_stdout(io.StringIO()):
            run.retry_efficiency_runs([first, fine], self.tmp, 1, 1)
        self.assertEqual(calls, [[101]])
        results = benchlib.load_results([self.tmp])
        self.assertEqual(sorted((r["app"], r["valid"]) for r in results),
                         [("metalgraphics", True), ("swiftui", True)])
        self.assertTrue(run.result_path(self.tmp, first).with_suffix(".json.superseded").exists())

    def test_a_run_stuck_on_the_efficiency_cores_is_tried_a_bounded_number_of_times(self):
        first = run.Run(2, self.cfg, "swiftui")
        self.write(first, stuck=True)
        calls = []

        def fake_execute(planned, out_dir, duration, warmup, trace=None):
            calls.append([r.r for r in planned])
            for r in planned:
                self.write(r, stuck=True)

        with mock.patch.object(run, "execute", side_effect=fake_execute), contextlib.redirect_stdout(io.StringIO()):
            run.retry_efficiency_runs([first], self.tmp, 1, 1)
        self.assertEqual(calls, [[102], [202], [302]])
        results = benchlib.load_results([self.tmp])
        self.assertEqual(len(results), 1, "only the last attempt is kept")
        self.assertTrue(run.on_efficiency_cores(results[0]))

    def test_other_invalid_runs_are_not_retried(self):
        hidden = run.Run(1, self.cfg, "metalgraphics")
        self.write(hidden, stuck=False)
        path = run.result_path(self.tmp, hidden)
        result = json.loads(path.read_text())
        result.update(valid=False, notes=["a window was hidden for 3 s while measuring"])
        path.write_text(json.dumps(result))
        with mock.patch.object(run, "execute") as execute:
            run.retry_efficiency_runs([hidden], self.tmp, 1, 1)
        execute.assert_not_called()

if __name__ == "__main__":
    unittest.main()


class WindowServerIdleTests(unittest.TestCase):
    def test_idle_is_taken_off(self):
        r = {"process": {"cpuPercent": 10.0, "windowServerCpuPercent": 40.0, "windowServerIdlePercent": 28.0}}
        self.assertAlmostEqual(benchlib.metric(r, "ws_cpu_percent"), 12.0)
        self.assertAlmostEqual(benchlib.metric(r, "ws_raw_percent"), 40.0)
        self.assertAlmostEqual(benchlib.metric(r, "total_cpu_percent"), 22.0)

    def test_never_below_zero_and_raw_without_idle(self):
        r = {"process": {"cpuPercent": 1.0, "windowServerCpuPercent": 20.0, "windowServerIdlePercent": 25.0}}
        self.assertEqual(benchlib.metric(r, "ws_cpu_percent"), 0.0)
        r = {"process": {"cpuPercent": 1.0, "windowServerCpuPercent": 20.0}}
        self.assertEqual(benchlib.metric(r, "ws_cpu_percent"), 20.0)



class AdaptiveRunTests(unittest.TestCase):
    def result(self, ui, cpu=30.0, valid=True, app="swiftui"):
        return {"schema": 1, "app": app, "scenario": "s4-scroll", "n": 10000, "windows": 1, "variant": "",
                "duration": 4, "valid": valid,
                "process": {"cpuPercent": cpu},
                "threads": [{"name": "main", "role": "ui", "ticks": 240, "lateTicks": 0, "missedTicks": 0,
                             "cpuPerTickMs": {"median": ui, "p95": ui, "p99": ui},
                             "busyPerTickMs": {"median": ui, "p95": ui}}]}

    def test_agreeing_runs_are_settled(self):
        self.assertEqual(run.unsettled([self.result(4.0), self.result(4.2)]), set())

    def test_disagreeing_or_invalid_runs_get_a_third(self):
        key = ("swiftui", ("s4-scroll", 10000, 1, ""))
        self.assertEqual(run.unsettled([self.result(4.0), self.result(4.8)]), {key})
        self.assertEqual(run.unsettled([self.result(4.0, cpu=20), self.result(4.0, cpu=30)]), {key})
        self.assertEqual(run.unsettled([self.result(4.0), self.result(4.0, valid=False)]), {key})

    def test_tiny_values_are_not_noise(self):
        self.assertEqual(run.unsettled([self.result(0.01), self.result(0.03)]), set())
