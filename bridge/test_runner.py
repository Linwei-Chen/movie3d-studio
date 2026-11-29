#!/usr/bin/env python3
"""runner.py 中不依赖 iw3 的纯函数测试。运行：cd bridge && python3 test_runner.py"""
import unittest

import runner


class ParseClockTests(unittest.TestCase):
    def test_seconds(self):
        self.assertEqual(runner.parse_clock("90"), 90.0)

    def test_colon_formats(self):
        self.assertEqual(runner.parse_clock("01:30"), 90.0)
        self.assertEqual(runner.parse_clock("01:02:03"), 3723.0)

    def test_invalid(self):
        self.assertIsNone(runner.parse_clock(""))
        self.assertIsNone(runner.parse_clock(None))
        self.assertIsNone(runner.parse_clock("abc"))


class ExpectedDurationTests(unittest.TestCase):
    def test_full_film(self):
        self.assertEqual(runner.expected_duration({"duration": 7200, "args": []}), 7200.0)

    def test_start_and_end(self):
        job = {"duration": 7200,
               "args": ["--start-time", "01:00:00", "--end-time", "01:30:00"]}
        self.assertEqual(runner.expected_duration(job), 1800.0)

    def test_equals_form(self):
        job = {"duration": 7200,
               "args": ["--start-time=600", "--end-time=900"]}
        self.assertEqual(runner.expected_duration(job), 300.0)

    def test_start_only(self):
        job = {"duration": 7200, "args": ["--start-time", "01:00:00"]}
        self.assertEqual(runner.expected_duration(job), 3600.0)

    def test_end_clamped_to_source(self):
        job = {"duration": 100, "args": ["--start-time=0", "--end-time=200"]}
        self.assertEqual(runner.expected_duration(job), 100.0)

    def test_unknown_source_duration(self):
        job = {"duration": 0, "args": ["--start-time=10"]}
        self.assertEqual(runner.expected_duration(job), 0)


class ThrottleBatchTests(unittest.TestCase):
    def test_effective_batch_mapping(self):
        self.assertEqual(runner.effective_batch_size(16, 1.0), 16)
        self.assertEqual(runner.effective_batch_size(16, 0.75), 6)
        self.assertEqual(runner.effective_batch_size(16, 0.5), 4)
        self.assertEqual(runner.effective_batch_size(16, 0.25), 2)
        self.assertEqual(runner.effective_batch_size(16, 0.1), 1)

    def test_pair_form(self):
        args, before, after = runner.throttle_batch_size(
            ["--batch-size", "16", "--max-fps", "60"], 0.5)
        self.assertEqual(args[1], "4")
        self.assertEqual((before, after), (16, 4))

    def test_equals_form(self):
        args, before, after = runner.throttle_batch_size(["--batch-size=12"], 0.1)
        self.assertEqual(args, ["--batch-size=1"])
        self.assertEqual((before, after), (12, 1))

    def test_full_speed_keeps_batch(self):
        args, before, after = runner.throttle_batch_size(["--batch-size", "16"], 1.0)
        self.assertEqual(args, ["--batch-size", "16"])
        self.assertEqual(before, 16)
        self.assertIsNone(after)

    def test_shrink_flushes_pending_frames(self):
        # 16 帧批积了 8 帧后切到 1 帧：下一帧必须把旧队列一起冲掉
        self.assertEqual(runner.plan_batch_resize(16, 8, 1), (9, True))
        self.assertEqual(runner.plan_batch_resize(16, 2, 4), (4, False))
        self.assertEqual(runner.plan_batch_resize(16, 0, 1), (1, False))
        self.assertEqual(runner.plan_batch_resize(1, 0, 16), (16, False))
        # 防御：即使积压已经达到调大后的目标，也要先冲批
        self.assertEqual(runner.plan_batch_resize(1, 4, 4), (5, True))
        self.assertEqual(runner.plan_batch_resize(16, 8, 16), (16, False))
        self.assertEqual(runner.plan_batch_resize(16, 8, None), (16, False))

    def test_last_batch_size_wins(self):
        args, before, after = runner.throttle_batch_size(
            ["--batch-size", "16", "--batch-size=8"], 0.5)
        self.assertEqual(args, ["--batch-size", "16", "--batch-size=4"])
        self.assertEqual((before, after), (8, 4))

    def test_throttle_forces_single_worker(self):
        args = runner.force_sync_workers(["--max-workers", "8"], 0.5)
        self.assertEqual(args, ["--max-workers", "0"])
        self.assertEqual(runner.force_sync_workers(["--max-workers=4"], 0.1),
                         ["--max-workers=0"])
        self.assertEqual(runner.force_sync_workers(["--max-workers", "8"], 1.0),
                         ["--max-workers", "8"])
        self.assertEqual(
            runner.force_sync_workers(["--max-workers", "8"], 1.0, force=True),
            ["--max-workers", "0"])
        self.assertEqual(
            runner.force_sync_workers(
                ["--max-workers", "8", "--max-workers=4"], 0.5),
            ["--max-workers", "0", "--max-workers=0"])

    def test_parallel_worker_detection(self):
        self.assertTrue(runner.has_parallel_workers(["--max-workers", "8"]))
        self.assertTrue(runner.has_parallel_workers(["--max-workers=4"]))
        self.assertFalse(runner.has_parallel_workers(["--max-workers", "0"]))
        self.assertFalse(runner.has_parallel_workers(["--max-workers=0"]))
        self.assertFalse(runner.has_parallel_workers(["--batch-size", "16"]))
        # argparse 取最后一个值，检测也要按最后一个判断。
        self.assertFalse(runner.has_parallel_workers(
            ["--max-workers", "8", "--max-workers", "0"]))
        self.assertTrue(runner.has_parallel_workers(
            ["--max-workers", "0", "--max-workers=8"]))


class StdinCommandTests(unittest.TestCase):
    def test_malformed_command_does_not_stop_reader(self):
        import io
        import sys
        old = sys.stdin
        try:
            sys.stdin = io.StringIO('["not-a-dict"]\n{"cmd":"throttle","ratio":0.3}\n')
            runner.stdin_reader()
        finally:
            sys.stdin = old
            runner.STOP.clear()
            runner.SUSPEND.set()
        self.assertEqual(runner.THROTTLE_RATIO, 0.3)


if __name__ == "__main__":
    unittest.main()
