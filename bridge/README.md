# bridge/runner.py

App 与 iw3 之间的桥接进程。它在同一个 Python 进程里加载 iw3，通过
`set_state_args(stop_event, suspend_event, tqdm_fn)` 拿到确定的进度与暂停/取消能力，
而不是解析 tqdm 的终端文本。

## 启动

```bash
~/miniforge3/envs/iw3/bin/python bridge/runner.py --job /path/to/job.json
```

`job.json` 由 App 生成，主要字段：

```json
{
  "input": "/path/in.mp4",
  "output": "/path/out_3D_SBS.mp4",
  "temp_output": "/path/out_3D_SBS.part.mp4",
  "log": "/path/job.log",
  "nunif": "/Users/me/tools/nunif",
  "ffmpeg": "/Users/me/miniforge3/envs/iw3/bin/ffmpeg",
  "ffprobe": "/Users/me/miniforge3/envs/iw3/bin/ffprobe",
  "duration": 7200.0,
  "stream": false,
  "args": ["-i", "…", "-o", "…", "--yes", "…"]
}
```

调试时加 `--no-stdin`，这样关闭终端不会触发取消。

## stdout 事件（JSONL，一行一个）

| type | 字段 | 说明 |
|---|---|---|
| `ready` | `pid`, `input` | 进程已启动 |
| `stage` | `stage`, `detail` | `loading` / `analyzing` / `finalizing` 等 |
| `bar_init` | `id`, `total`, `desc`, `main` | 主进度条建立（total 为帧数） |
| `progress` | `n`, `total`, `fps`, `elapsed`, `final?` | 主进度条更新，约 5 次/秒 |
| `done` | `output`, `duration`, `warning` | 输出已校验/重封装完成 |
| `cancelled` | — | 用户取消或 stdin EOF |
| `error` | `message`, `output?`, `traceback?` | 可读错误摘要，完整 traceback 在日志 |

退出码：`0` 成功，`1` 失败，`2` 取消。

## stdin 命令

```json
{"cmd":"pause"}
{"cmd":"resume"}
{"cmd":"cancel"}
```

- pause：`suspend_event.clear()`，iw3 的处理循环会停在安全点。
- resume：`suspend_event.set()`。
- cancel：同时 set 两个 event；正常退出后 App 收到 `cancelled`。
- **EOF**：App 退出/崩溃时管道关闭，runner 自行取消，避免孤儿进程。

## 输出处理

1. iw3 始终写 `temp_output`（分片 MP4，可边写边播）。
2. 结束后 ffprobe 校验视频流和时长（与源片误差 ≤5 秒）。
3. 正常模式用 ffmpeg `-c copy -movflags +faststart` 重封装为最终 `output`，
   删除 `.part`；重封装失败则保留分片文件并返回警告。
4. 串流模式在转换期间保持分片 MP4（边写边播）；转换结束后同样用
   `-c copy -movflags +faststart` 重封装，再写 `output.done` 标记。
   重封装前后会维护 `.finalizing` 标记，索引页显示「整理中」；已开始的
   播放器持有旧文件句柄，替换文件不会让它们读到错位数据。磁盘不足或
   重封装失败时保留分片文件，并在 done 事件里给出警告。
