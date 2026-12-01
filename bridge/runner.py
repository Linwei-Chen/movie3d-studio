#!/usr/bin/env python3
"""Movie3D Studio bridge.

Runs iw3 in-process, reports structured progress on stdout (JSON Lines) and
accepts pause/resume/cancel commands on stdin.

Protocol (stdout, one JSON object per line):
  {"type":"ready","pid":123}
  {"type":"bar_init","id":1,"total":49784,"desc":"movie.mkv","unit":"FPS","main":true}
  {"type":"progress","n":1234,"total":49784,"fps":50.1,"elapsed":24.6}
  {"type":"stage","stage":"loading|finalizing|downloading|analyzing","detail":"..."}
  {"type":"done","output":"/path/out.mp4","duration":1106.9,"warning":null}
  {"type":"cancelled"}
  {"type":"error","message":"...","output":"/path/partial.mp4"}

stdin commands: {"cmd":"pause"} / {"cmd":"resume"} / {"cmd":"cancel"} /
                {"cmd":"throttle","ratio":0.5}
`throttle` sets the average GPU duty cycle (0.01–1.0); 1.0 is full speed.
EOF on stdin is treated as cancel (the app died).
"""

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import threading
import time
import traceback

PROTO = None
LOG = None
STOP = threading.Event()
SUSPEND = threading.Event()
SUSPEND.set()
CURRENT_CHILD = None
INPUT_BASENAME = ""
MAIN_BAR_ID = None
BAR_SEQ = 0
LAST_EMIT = 0.0
MAIN_STARTED_AT = None
# 平均 GPU 占用比例：1.0 全速；0.5 目标是一半时间在提交工作。
THROTTLE_RATIO = 1.0
ORIGINAL_BATCH_SIZE = None
LIVE_BATCH_RESIZE = True
PACER = None


def emit(obj):
    if PROTO is None:
        return
    try:
        PROTO.write(json.dumps(obj, ensure_ascii=False) + "\n")
        PROTO.flush()
    except (BrokenPipeError, OSError):
        pass


def log(msg):
    if LOG is not None:
        try:
            LOG.write(msg.rstrip("\n") + "\n")
            LOG.flush()
        except OSError:
            pass


def setup_io(log_path):
    global PROTO, LOG
    # keep a private copy of the original stdout for the protocol
    proto_fd = os.dup(1)
    os.makedirs(os.path.dirname(log_path) or ".", exist_ok=True)
    LOG = open(log_path, "w", buffering=1, encoding="utf-8", errors="replace")
    os.dup2(LOG.fileno(), 1)
    os.dup2(LOG.fileno(), 2)
    sys.stdout = LOG
    sys.stderr = LOG
    PROTO = os.fdopen(proto_fd, "w", buffering=1, encoding="utf-8")


def set_throttle(value):
    """设置目标转换预算；夹在 1%–100%，避免 0 导致永久等待。"""
    global THROTTLE_RATIO
    try:
        ratio = float(value)
    except (TypeError, ValueError):
        return
    THROTTLE_RATIO = min(1.0, max(0.01, ratio))
    log(f"[bridge] throttle: {THROTTLE_RATIO:.2f}")


HARDWARE_VIDEO_CODECS = {"hevc_videotoolbox", "h264_videotoolbox"}
# App 的预设名（x264/x265 风格）→ SVT-AV1 的 preset 数字。
# SVT 在 4K 以上会自己把上限卡到 9，所以 8/10 在 8K 实际都是 9。
SVT_PRESETS = {
    "ultrafast": "12",
    "veryfast": "11",
    "faster": "10",
    "fast": "10",
    "medium": "8",
    "slow": "6",
    "slower": "4",
    "veryslow": "2",
}


def apply_hardware_bitrate(options, video_codec, bitrate):
    """VideoToolbox 不认 CRF，给它补上平均码率（b）。

    不补的话 ffmpeg 会按分辨率给一个极高的默认码率：实测 7680×2160
    的 HEVC 达到 54 Mbps，6 分钟视频 2.5 GB。
    """
    if video_codec not in HARDWARE_VIDEO_CODECS:
        return options
    try:
        value = int(bitrate)
    except (TypeError, ValueError):
        return options
    if value <= 0:
        return options
    result = dict(options or {})
    result["b"] = str(value)
    return result


def apply_av1_options(options, video_codec, crf, preset):
    """iw3 没给 SVT-AV1 传参数；补上 CRF 和 preset。"""
    if video_codec != "libsvtav1":
        return options
    result = dict(options or {})
    try:
        crf_value = int(crf)
    except (TypeError, ValueError):
        crf_value = 30
    result["crf"] = str(min(max(crf_value, 0), 63))
    result["preset"] = SVT_PRESETS.get(str(preset or "medium").lower(), "9")
    return result


def apply_codec_options(options, video_codec, bitrate=None, crf=20, preset="medium"):
    """按编码器补齐 iw3 没传的选项；软件编码器保持原样。"""
    options = apply_hardware_bitrate(options, video_codec, bitrate)
    return apply_av1_options(options, video_codec, crf, preset)


def install_codec_options(bitrate, crf, preset):
    """Monkey-patch iw3 的编码选项构造函数；不改上游源码。"""
    try:
        import iw3.utils as iw3_utils
    except Exception:  # noqa: BLE001
        return
    original = getattr(iw3_utils, "make_video_codec_option", None)
    if not callable(original):
        log("[bridge] warning: iw3.utils.make_video_codec_option 不存在，"
            "跳过码率/AV1 参数补丁")
        return
    if getattr(original, "_movie3d_codec_options_patched", False):
        return

    def patched(args, input_path=None):
        options = original(args, input_path)
        return apply_codec_options(options, args.video_codec, bitrate, crf, preset)

    patched._movie3d_codec_options_patched = True
    iw3_utils.make_video_codec_option = patched
    log(f"[bridge] codec options: bitrate={bitrate}, crf={crf}, preset={preset}")


def throttle_batch_size(args, ratio):
    """限速时把批大小压到 1 帧，让每次 GPU 工作尽量短。

    “占用百分比”是平均占空比，不是把 GPU 锁在某个频率。真正的最小
    调度单位是一帧：批越大，满载脉冲越长。50% 用 4 帧批时会出现
    “忙 1 秒、停 1 秒”的大方块；改成 1 帧后变成很多个短脉冲，
    在任务管理器里更接近一条平稳的低负载线。
    100% 保持用户原本的批大小不变。
    """
    out = list(args)
    original = None
    target_index = None
    target_is_equals = False
    # 只看最后一个 --batch-size，和 argparse 的“后者覆盖前者”一致；
    # 专家参数里可能重复出现，改第一个不会影响实际生效的批大小。
    for i, arg in enumerate(out):
        if arg == "--batch-size" and i + 1 < len(out):
            target_index = i + 1
            target_is_equals = False
            try:
                original = int(out[i + 1])
            except ValueError:
                return out, None, None
        elif arg.startswith("--batch-size="):
            target_index = i
            target_is_equals = True
            try:
                original = int(arg.split("=", 1)[1])
            except ValueError:
                return out, None, None
    if target_index is None:
        return out, None, None
    effective = effective_batch_size(original, ratio) if original is not None else None
    if effective is not None and effective != original:
        if target_is_equals:
            out[target_index] = f"--batch-size={effective}"
        else:
            out[target_index] = str(effective)
    return out, original, effective if effective != original else None


def effective_batch_size(original, ratio):
    if original is None:
        return None
    if ratio >= 0.999:
        return original
    # 任何限速档位都用 1 帧批：脉冲宽度等于单帧 GPU 时间，已经是最小值。
    return 1


def _last_option(args, name):
    """返回最后一个 --name 的 (index, is_equals, value)，与 argparse 一致。"""
    found = None
    for i, arg in enumerate(args):
        if arg == name and i + 1 < len(args):
            found = (i, False, args[i + 1])
        elif arg.startswith(name + "="):
            found = (i, True, arg.split("=", 1)[1])
    return found


def cap_depth_batch(args, limit=1, threshold=1080):
    """按最终 args 里的 --resolution 再兜底一次深度批大小。

    Swift 侧已经按 options.resolution 限批，但专家参数、旧任务 JSON 或手工
    构造的 job 仍可能带 --resolution 1080 + --batch-size 16。这里解析最终
    参数（后出现的覆盖前面的），把 1080p 级深度批压到 1，避免注意力矩阵
    再涨到 45 GB 以上。
    """
    resolution = _last_option(args, "--resolution")
    if resolution is None:
        return list(args), None, None
    try:
        resolution = int(resolution[2])
    except (TypeError, ValueError):
        return list(args), None, None
    rounded = ((resolution + 13) // 14) * 14
    if rounded < threshold:
        return list(args), None, None

    batch = _last_option(args, "--batch-size")
    if batch is None:
        return list(args), None, None
    try:
        original = int(batch[2])
    except (TypeError, ValueError):
        return list(args), None, None
    desired = min(original, limit)
    if desired == original:
        return list(args), original, None

    out = list(args)
    index, is_equals, _ = batch
    if is_equals:
        out[index] = f"--batch-size={desired}"
    else:
        out[index + 1] = str(desired)
    return out, original, desired


def plan_batch_resize(current_size, queued, desired):
    """决定下一帧到来时如何切换批大小。

    返回 (临时批大小, 是否先冲掉积压)。
    如果队列里已经有 >= 新批大小的帧，直接改成新大小会让
    `len(frame_queue) == batch_size` 永远不成立，帧会一直积到片尾。
    这时把下一帧的批大小临时设为 queued+1，让旧帧连同这一帧立即提交，
    之后再恢复成新批大小。
    """
    if desired is None or desired == current_size:
        return current_size, False
    # 不论调大还是调小，只要现有积压已经达到新批大小，就直接冲掉；
    # 否则 `len(frame_queue) == batch_size` 可能永远不成立。
    if queued >= desired:
        return queued + 1, True
    return desired, False


class BatchPacer:
    """在提交每批 GPU 工作之前控制节奏。

    只统计真正提交/执行这批工作的耗时，不把解码、编码、磁盘等待算进去。
    上一批从 started_at 开始、忙了 busy 秒，目标占比 r，则下一批最早在
    started_at + busy/r 提交；如果视频管线本身更慢，就不会额外等待。
    """

    def __init__(self):
        self.lock = threading.Lock()
        self.last_start = 0.0
        self.last_busy = 0.0

    def reset(self):
        with self.lock:
            self.last_start = 0.0
            self.last_busy = 0.0

    def before_batch(self):
        while True:
            if STOP.is_set():
                return
            if not SUSPEND.is_set():
                # 暂停期间不要提交新批；恢复后清掉旧的计时欠账。
                SUSPEND.wait(0.1)
                self.reset()
                continue
            ratio = max(0.01, min(1.0, THROTTLE_RATIO))
            if ratio >= 0.999:
                return
            with self.lock:
                started_at = self.last_start
                busy = self.last_busy
            if busy <= 0:
                return
            remaining = started_at + busy / ratio - time.monotonic()
            if remaining <= 0:
                return
            time.sleep(min(0.05, remaining))

    def after_batch(self, started_at, busy):
        with self.lock:
            self.last_start = started_at
            self.last_busy = max(0.0, busy)


def has_parallel_workers(args):
    """专家参数是否真的要求并发 worker（argparse 取最后一个值）。"""
    value = None
    for i, arg in enumerate(args):
        if arg == "--max-workers" and i + 1 < len(args):
            value = args[i + 1]
        elif arg.startswith("--max-workers="):
            value = arg.split("=", 1)[1]
    if value is None:
        return False
    try:
        return int(value) != 0
    except (TypeError, ValueError):
        return True


def force_sync_workers(args, ratio, force=False):
    """限速时一次只跑一批，避免线程池预读导致 GPU 再次长时间满载。"""
    if ratio >= 0.999 and not force:
        return args
    out = list(args)
    found = False
    for i, arg in enumerate(out):
        if arg == "--max-workers" and i + 1 < len(out):
            out[i + 1] = "0"
            found = True
        elif arg.startswith("--max-workers="):
            out[i] = "--max-workers=0"
            found = True
    # 重复参数取最后一个；全部改掉，避免专家参数把它覆盖回多线程。
    return out if found else out + ["--max-workers", "0"]


def install_batch_pacer():
    """包装 iw3 的 FrameCallbackPool，在 GPU 批次提交前后打点。"""
    global PACER
    if PACER is None:
        PACER = BatchPacer()
    try:
        import nunif.utils.video as VU
    except Exception:
        return
    pool_cls = VU.FrameCallbackPool
    if getattr(pool_cls, "_m3d_paced", False):
        return
    original_init = pool_cls.__init__
    original_submit = pool_cls.submit
    original_call = pool_cls.__call__

    def paced_init(self, *a, **k):
        original_init(self, *a, **k)
        self.max_batch_queue = 1

    def paced_call(self, frame):
        desired = None
        if LIVE_BATCH_RESIZE and ORIGINAL_BATCH_SIZE is not None:
            desired = effective_batch_size(ORIGINAL_BATCH_SIZE, THROTTLE_RATIO)
        if frame is not None and desired is not None and desired != self.batch_size:
            temp, flush = plan_batch_resize(
                self.batch_size, len(self.frame_queue), desired)
            if flush:
                previous = self.batch_size
                self.batch_size = temp
                try:
                    return original_call(self, frame)
                finally:
                    self.batch_size = desired
                    log(f"[bridge] live batch flush {previous}->{desired}")
            self.batch_size = desired
            log(f"[bridge] live batch-size -> {desired}")
        return original_call(self, frame)

    def paced_submit(self, *args, **kwargs):
        PACER.before_batch()
        started = time.monotonic()
        future = original_submit(self, *args, **kwargs)
        if self.max_workers <= 0:
            PACER.after_batch(started, time.monotonic() - started)
        else:
            future.add_done_callback(
                lambda _f: PACER.after_batch(started, time.monotonic() - started))
        return future

    pool_cls.__init__ = paced_init
    pool_cls.__call__ = paced_call
    pool_cls.submit = paced_submit
    pool_cls._m3d_paced = True

    # --low-vram 走 bind_single_frame_callback，不经过 FrameCallbackPool；
    # 这里也包一层，保证专家参数下 GPU 预算仍然有效。
    try:
        import iw3.utils as iw3_utils
    except Exception:
        return
    if getattr(iw3_utils, "_m3d_single_paced", False):
        return
    original_bind = getattr(iw3_utils, "bind_single_frame_callback", None)
    if original_bind is None:
        return

    def bind_with_pacer(*args, **kwargs):
        callback = original_bind(*args, **kwargs)

        def paced(frame):
            if frame is None:
                return callback(frame)

            def run():
                PACER.before_batch()
                started = time.monotonic()
                try:
                    yield from callback(frame)
                finally:
                    PACER.after_batch(started, time.monotonic() - started)

            return run()

        return paced

    iw3_utils.bind_single_frame_callback = bind_with_pacer
    iw3_utils._m3d_single_paced = True


class BridgeBar:
    """Duck-typed tqdm replacement; iw3 only needs init/update/close."""

    def __init__(self, **kwargs):
        global BAR_SEQ, MAIN_BAR_ID
        BAR_SEQ += 1
        self.id = BAR_SEQ
        self.total = kwargs.get("total", 0) or 0
        self.desc = kwargs.get("desc", "") or ""
        self.unit = kwargs.get("unit", "FPS") or "FPS"
        self.n = 0
        self.last_emit = 0.0
        self.main = self.desc == INPUT_BASENAME or (
            self.desc.endswith(INPUT_BASENAME) and "Detection" not in self.desc and "Analysis" not in self.desc
        )
        if self.main:
            MAIN_BAR_ID = self.id
            emit({"type": "bar_init", "id": self.id, "total": self.total,
                  "desc": self.desc, "unit": self.unit, "main": True})
        else:
            emit({"type": "stage", "stage": "analyzing", "detail": self.desc or self.unit})

    def update(self, n=1):
        global LAST_EMIT, MAIN_STARTED_AT
        self.n += n
        if not self.main:
            return
        now = time.monotonic()
        if MAIN_STARTED_AT is None:
            MAIN_STARTED_AT = now
        if now - self.last_emit >= 0.2:
            self.last_emit = now
            elapsed = now - MAIN_STARTED_AT
            fps = self.n / elapsed if elapsed > 0 else 0.0
            emit({"type": "progress", "n": self.n, "total": self.total,
                  "fps": round(fps, 2), "elapsed": round(elapsed, 1)})

    def close(self):
        if self.main:
            emit({"type": "progress", "n": self.n, "total": self.total,
                  "fps": None, "elapsed": None, "final": True})

    # some tqdm users call these; keep them harmless
    def set_description(self, *a, **k):
        pass

    def write(self, *a, **k):
        pass


def stdin_reader():
    global CURRENT_CHILD
    try:
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                command = json.loads(line)
            except Exception:
                continue
            if not isinstance(command, dict):
                continue
            cmd = command.get("cmd")
            log(f"[bridge] command: {cmd}")
            if cmd == "pause":
                SUSPEND.clear()
                if PACER is not None:
                    PACER.reset()
            elif cmd == "resume":
                SUSPEND.set()
                if PACER is not None:
                    PACER.reset()
            elif cmd == "cancel":
                SUSPEND.set()
                STOP.set()
            elif cmd == "throttle":
                set_throttle(command.get("ratio", 1.0))
    except Exception:
        pass
    # EOF: app is gone; stop the conversion so we do not leave orphans
    SUSPEND.set()
    STOP.set()


def _sig_handler(signum, frame):
    SUSPEND.set()
    STOP.set()
    child = CURRENT_CHILD
    if child is not None and child.poll() is None:
        try:
            child.terminate()
        except OSError:
            pass


def probe(ffprobe, path):
    out = subprocess.check_output(
        [ffprobe, "-v", "error", "-print_format", "json",
         "-show_format", "-show_streams", path],
        stderr=subprocess.DEVNULL, timeout=120,
    )
    data = json.loads(out.decode("utf-8", "replace"))
    streams = data.get("streams", [])
    video = [s for s in streams if s.get("codec_type") == "video"]
    if not video:
        raise RuntimeError("输出文件没有视频流")
    duration = 0.0
    try:
        duration = float(data.get("format", {}).get("duration") or 0.0)
    except (TypeError, ValueError):
        pass
    if not duration:
        try:
            duration = float(video[0].get("duration") or 0.0)
        except (TypeError, ValueError):
            pass
    return {"duration": duration, "video": True, "streams": streams}


def run_ffmpeg(args, log_file):
    global CURRENT_CHILD
    log("[bridge] ffmpeg " + " ".join(args))
    proc = subprocess.Popen(args, stdout=log_file, stderr=log_file)
    CURRENT_CHILD = proc
    try:
        rc = proc.wait()
    finally:
        CURRENT_CHILD = None
    return rc


def parse_clock(value):
    """解析 iw3 的 --start-time / --end-time（秒或 HH:MM:SS）。"""
    if value is None:
        return None
    text = str(value).strip()
    if not text:
        return None
    try:
        if ":" in text:
            total = 0.0
            for part in text.split(":"):
                total = total * 60 + float(part)
            return total
        return float(text)
    except ValueError:
        return None


def expected_duration(job):
    """按输出区间修正期望时长，避免“只转一段”被误判为文件截断。"""
    duration = float(job.get("duration") or 0)
    args = job.get("args") or []
    start = end = None
    for i, arg in enumerate(args):
        if arg in ("--start-time", "--end-time") and i + 1 < len(args):
            if arg == "--start-time":
                start = parse_clock(args[i + 1])
            else:
                end = parse_clock(args[i + 1])
        elif arg.startswith("--start-time="):
            start = parse_clock(arg.split("=", 1)[1])
        elif arg.startswith("--end-time="):
            end = parse_clock(arg.split("=", 1)[1])
    if start is None and end is None:
        return duration
    if duration <= 0:
        return 0
    start = start or 0.0
    end = duration if end is None else min(end, duration)
    return max(0.0, end - start)


def finalize(job):
    """Validate and publish the output. Returns (ok, warning, message)."""
    src = job.get("temp_output") or job["output"]
    dest = job["output"]
    stream = bool(job.get("stream"))
    ffmpeg = job.get("ffmpeg")
    ffprobe = job.get("ffprobe")

    emit({"type": "stage", "stage": "finalizing", "detail": "校验输出"})
    if not os.path.exists(src):
        return False, None, "转换进程结束但没有生成输出文件"

    try:
        info = probe(ffprobe, src)
    except Exception as e:
        return False, None, f"输出文件无法读取：{e}"

    expected = expected_duration(job)
    if expected and info["duration"] and abs(info["duration"] - expected) > 5.0:
        # A few seconds of overlap can happen, but this is the only guard
        # against "looks finished, actually truncated".
        return False, None, (f"输出时长异常：{info['duration']:.1f}s，"
                             f"应为 {expected:.1f}s")

    warning = None
    if stream:
        # 转换期间保持分片 MP4（边写边播）；完成后重封装成标准 MP4，
        # 这样流目录里“已完成”的文件也能被 Skybox 等播放器直接打开。
        marker = dest + ".finalizing"
        try:
            open(marker, "w").close()
        except OSError:
            marker = None
        try:
            if ffmpeg and os.path.exists(ffmpeg):
                try:
                    size = os.path.getsize(src)
                    free = shutil.disk_usage(os.path.dirname(dest) or ".").free
                    if free < size * 1.1 + 100 * 1024 * 1024:
                        warning = "磁盘剩余空间不足，完成文件仍为分片 MP4（浏览器可播，部分播放器可能打不开）"
                    else:
                        tmp_dest = dest + ".remux.mp4"
                        rc = run_ffmpeg(
                            [ffmpeg, "-hide_banner", "-loglevel", "error", "-i", src,
                             "-map", "0", "-c", "copy", "-movflags", "+faststart",
                             "-y", tmp_dest],
                            LOG,
                        )
                        if rc == 0 and os.path.exists(tmp_dest) and os.path.getsize(tmp_dest) > 0:
                            os.replace(tmp_dest, dest)
                            info = probe(ffprobe, dest)
                        else:
                            if os.path.exists(tmp_dest):
                                os.remove(tmp_dest)
                            warning = "完成文件重封装失败，保留分片 MP4（浏览器可播，部分播放器可能打不开）"
                except Exception as e:  # noqa: BLE001
                    log(traceback.format_exc())
                    warning = f"完成文件重封装失败：{e}"
            else:
                warning = "未配置可用的 ffmpeg，完成文件仍为分片 MP4"
        finally:
            if marker:
                try:
                    os.remove(marker)
                except OSError:
                    pass
        frag_marker = dest + ".fragmented"
        try:
            if warning and "分片" in warning:
                open(frag_marker, "w").close()
            elif os.path.exists(frag_marker):
                os.remove(frag_marker)
        except OSError:
            pass
        try:
            open(dest + ".done", "w").close()
        except OSError as e:
            return False, None, f"无法写入完成标记：{e}"
        emit({"type": "done", "output": dest, "duration": info["duration"],
              "warning": warning})
        return True, warning, None

    # normal mode: remux fragmented MP4 -> faststart MP4 (seekable, correct duration)
    if os.path.abspath(src) != os.path.abspath(dest):
        tmp_dest = dest + ".remux.mp4"
        ok = False
        if ffmpeg and os.path.exists(ffmpeg):
            rc = run_ffmpeg(
                [ffmpeg, "-hide_banner", "-loglevel", "error", "-i", src,
                 "-map", "0", "-c", "copy", "-movflags", "+faststart",
                 "-y", tmp_dest],
                LOG,
            )
            ok = rc == 0 and os.path.exists(tmp_dest) and os.path.getsize(tmp_dest) > 0
        if ok:
            try:
                os.replace(tmp_dest, dest)
                os.remove(src)
            except OSError as e:
                return False, None, f"无法写入最终文件：{e}"
            try:
                info = probe(ffprobe, dest)
            except Exception as e:
                return False, None, f"最终文件校验失败：{e}"
        else:
            # keep the fragmented file rather than losing the conversion
            try:
                if os.path.exists(tmp_dest):
                    os.remove(tmp_dest)
                os.replace(src, dest)
            except OSError as e:
                return False, None, f"无法写入最终文件：{e}"
            warning = "重封装失败，已保留分片 MP4（可播放，但拖动可能受限）"

    emit({"type": "done", "output": dest, "duration": info["duration"],
          "warning": warning})
    return True, warning, None


def main():
    global INPUT_BASENAME, ORIGINAL_BATCH_SIZE, LIVE_BATCH_RESIZE
    ap = argparse.ArgumentParser()
    ap.add_argument("--job", required=True, help="path to job JSON")
    ap.add_argument("--no-stdin", action="store_true",
                    help="do not treat stdin EOF as cancel (CLI testing)")
    ns = ap.parse_args()

    with open(ns.job, "r", encoding="utf-8") as f:
        job = json.load(f)

    setup_io(job["log"])
    set_throttle(job.get("throttle", 1.0))
    signal.signal(signal.SIGTERM, _sig_handler)
    signal.signal(signal.SIGINT, _sig_handler)

    INPUT_BASENAME = os.path.basename(job["input"])
    if not ns.no_stdin:
        threading.Thread(target=stdin_reader, daemon=True).start()
    emit({"type": "ready", "pid": os.getpid(), "input": job["input"]})
    log(f"[bridge] start {job['input']} -> {job['output']}")

    try:
        sys.path.insert(0, job["nunif"])
        os.chdir(job["nunif"])
        emit({"type": "stage", "stage": "loading", "detail": "加载引擎与模型"})

        from iw3.utils import create_parser, iw3_main, set_state_args  # noqa: E402

        install_codec_options(job.get("video_bitrate"),
                              job.get("video_crf"),
                              job.get("video_preset"))

        args, depth_before, depth_after = cap_depth_batch(
            list(job.get("args") or []))
        if depth_before is not None and depth_after is not None:
            log(f"[bridge] depth batch-size {depth_before} -> {depth_after}")
        args, batch_before, batch_after = throttle_batch_size(args, THROTTLE_RATIO)
        ORIGINAL_BATCH_SIZE = batch_before if batch_before is not None else 2
        LIVE_BATCH_RESIZE = "--compile" not in args
        if batch_before is not None and batch_after is not None:
            log(f"[bridge] smooth throttle batch-size {batch_before} -> {batch_after}")
        managed = bool(job.get("throttle_managed", False))
        if managed and has_parallel_workers(args):
            message = ("GPU 预算需要串行提交，专家参数里的 --max-workers "
                       "已按 0 运行；如需并行请改用命令行。")
            log(f"[bridge] {message}")
            emit({"type": "warning", "message": message})
        args = force_sync_workers(args, THROTTLE_RATIO, force=managed)
        install_batch_pacer()
        sys.argv = ["iw3"] + args
        parser = create_parser()
        args = parser.parse_args()
        set_state_args(args, stop_event=STOP, suspend_event=SUSPEND,
                       tqdm_fn=BridgeBar)
        iw3_main(args)
    except SystemExit as e:
        code = e.code if isinstance(e.code, int) else 1
        emit({"type": "error", "message": f"引擎参数错误（exit {code}）"})
        return code or 1
    except BaseException as e:  # noqa
        tb = traceback.format_exc()
        log(tb)
        msg = str(e) or e.__class__.__name__
        emit({"type": "error", "message": msg, "traceback": tb.splitlines()[-1]})
        return 1

    if STOP.is_set():
        emit({"type": "cancelled"})
        return 2

    try:
        ok, warning, message = finalize(job)
    except BaseException as e:  # noqa
        log(traceback.format_exc())
        ok, warning, message = False, None, str(e)
    if not ok:
        emit({"type": "error", "message": message})
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
