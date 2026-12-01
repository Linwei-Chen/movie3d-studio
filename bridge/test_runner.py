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
        # 任何限速档位都压到单帧，缩短满载脉冲。
        self.assertEqual(runner.effective_batch_size(16, 0.75), 1)
        self.assertEqual(runner.effective_batch_size(16, 0.5), 1)
        self.assertEqual(runner.effective_batch_size(16, 0.25), 1)
        self.assertEqual(runner.effective_batch_size(16, 0.1), 1)

    def test_pair_form(self):
        args, before, after = runner.throttle_batch_size(
            ["--batch-size", "16", "--max-fps", "60"], 0.5)
        self.assertEqual(args[1], "1")
        self.assertEqual((before, after), (16, 1))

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
        self.assertEqual(args, ["--batch-size", "16", "--batch-size=1"])
        self.assertEqual((before, after), (8, 1))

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


class DepthBatchCapTests(unittest.TestCase):
    def test_1080_caps_to_single_frame(self):
        args, before, after = runner.cap_depth_batch(
            ["--resolution", "1080", "--batch-size", "16"])
        self.assertEqual(args, ["--resolution", "1080", "--batch-size", "1"])
        self.assertEqual((before, after), (16, 1))

    def test_equals_form(self):
        args, before, after = runner.cap_depth_batch(
            ["--resolution=1080", "--batch-size=16"])
        self.assertEqual(args, ["--resolution=1080", "--batch-size=1"])
        self.assertEqual((before, after), (16, 1))

    def test_1079_rounds_up_to_1080_class(self):
        args, before, after = runner.cap_depth_batch(
            ["--resolution", "1079", "--batch-size", "16"])
        self.assertEqual(after, 1)
        self.assertEqual(args[3], "1")

    def test_720_is_untouched(self):
        args, before, after = runner.cap_depth_batch(
            ["--resolution", "720", "--batch-size", "16"])
        self.assertEqual(args, ["--resolution", "720", "--batch-size", "16"])
        self.assertIsNone(before)
        self.assertIsNone(after)

    def test_last_resolution_wins(self):
        args, before, after = runner.cap_depth_batch(
            ["--resolution", "720", "--resolution=1080", "--batch-size", "16"])
        self.assertEqual(after, 1)
        self.assertEqual(args[-1], "1")

    def test_missing_batch_or_resolution_is_untouched(self):
        self.assertEqual(runner.cap_depth_batch(["--resolution", "1080"])[2], None)
        self.assertEqual(runner.cap_depth_batch(["--batch-size", "16"])[2], None)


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


class HardwareBitrateTests(unittest.TestCase):
    def test_videotoolbox_gets_bitrate(self):
        options = runner.apply_hardware_bitrate({}, "hevc_videotoolbox", 17_000_000)
        self.assertEqual(options["b"], "17000000")

    def test_existing_options_are_preserved(self):
        options = runner.apply_hardware_bitrate(
            {"preset": "medium"}, "h264_videotoolbox", 5_000_000)
        self.assertEqual(options["preset"], "medium")
        self.assertEqual(options["b"], "5000000")

    def test_software_codec_is_untouched(self):
        original = {"crf": "20"}
        self.assertEqual(
            runner.apply_hardware_bitrate(original, "libx265", 10_000_000), original)

    def test_missing_or_invalid_bitrate_is_untouched(self):
        original = {}
        self.assertEqual(
            runner.apply_hardware_bitrate(original, "hevc_videotoolbox", 0), original)
        self.assertEqual(
            runner.apply_hardware_bitrate(original, "hevc_videotoolbox", None), original)
        self.assertEqual(
            runner.apply_hardware_bitrate(original, "hevc_videotoolbox", "abc"), original)


class AV1OptionsTests(unittest.TestCase):
    def test_crf_and_preset_are_forwarded(self):
        options = runner.apply_av1_options({}, "libsvtav1", 24, "medium")
        self.assertEqual(options["crf"], "24")
        self.assertEqual(options["preset"], "8")

    def test_fast_preset_mapping(self):
        options = runner.apply_av1_options({}, "libsvtav1", 30, "veryfast")
        self.assertEqual(options["preset"], "11")

    def test_unknown_preset_falls_back_to_8k_safe_value(self):
        options = runner.apply_av1_options({}, "libsvtav1", 30, "unknown")
        self.assertEqual(options["preset"], "9")

    def test_crf_is_clamped(self):
        self.assertEqual(
            runner.apply_av1_options({}, "libsvtav1", 99, "medium")["crf"], "63")
        self.assertEqual(
            runner.apply_av1_options({}, "libsvtav1", -5, "medium")["crf"], "0")

    def test_other_codecs_are_untouched(self):
        original = {"crf": "20"}
        self.assertEqual(
            runner.apply_av1_options(original, "libx265", 20, "medium"), original)

    def test_dispatch(self):
        av1 = runner.apply_codec_options({}, "libsvtav1", 0, 26, "fast")
        self.assertEqual(av1["crf"], "26")
        self.assertEqual(av1["preset"], "10")
        hevc = runner.apply_codec_options({}, "hevc_videotoolbox", 12_000_000, 20, "medium")
        self.assertEqual(hevc["b"], "12000000")


if __name__ == "__main__":
    unittest.main()
