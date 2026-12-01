# Movie3D Studio 实现记录

本文记录桌面 App 的架构、关键决策、验收结果和后续事项。产品需求见
[PRD-v1.md](PRD-v1.md)，Quest 播放设置见 [quest-playback.md](quest-playback.md)。

## 1. 目标与范围

把原有 `movie3d` / `movie3d-stream` 命令行工具链做成日常可用的 macOS App：

- 拖拽/批量导入、队列、历史、预设、设置、环境检查。
- 转换进度、暂停、恢复、取消、失败隔离、强退恢复。
- Quest 串流面板：HTTP 服务、USB `adb reverse`、局域网地址、二维码。
- 个人自用优先，同时为以后分享/售卖保留结构（Bundle ID、版本号、可配置引擎路径、签名接口）。

首版不做：模型下载向导、DMG/公证/授权/自动更新、英文界面、Intel Mac、
MKV/HDR/多音轨编辑、实时 2D→3D 串流。

## 2. 技术选型

| 决策 | 选择 | 原因 |
|---|---|---|
| 界面 | 原生 AppKit（纯代码） | 项目环境只有 Command Line Tools，没有 Xcode；SwiftUI 的宏插件（SwiftUIMacros）不可用 |
| 构建 | SwiftPM + 手工组装 `.app` | 不依赖 `.xcodeproj` / `xcodebuild` |
| 转换引擎 | Python 子进程内调用 iw3 | 直接拿 `stop_event` / `suspend_event` / `tqdm_fn`，不解析 tqdm 文本 |
| 通信 | stdout JSONL + stdin 命令 | 简单、可测、跨语言；EOF 自动取消，避免孤儿进程 |
| 单测 | Swift Testing | CLT 不包含 XCTest |
| 签名 | ad-hoc（`codesign -s -`） | 本机自用；`CODESIGN_IDENTITY` 可切换到正式证书 |

## 3. 架构

```
Movie3D Studio.app (AppKit)
  AppModel ── 队列/历史/预设/设置（state.json 原子写）
     │
     ├── JobRunner ── Process(stdin/stdout 管道) ── bridge/runner.py
     │                                                │
     │                                                ├─ 同进程调用 iw3（MPS）
     │                                                ├─ ffprobe 校验输出
     │                                                └─ ffmpeg 重封装 +faststart
     │
     ├── StreamService ── /usr/bin/python3 server/serve_range.py
     │                      └─ adb reverse（Quest USB）
     │
     └── UI：队列 / 历史 / 预设 / Quest 串流 / 设置 / 环境检查 / 任务详情
```

### 3.1 任务状态

`queued → running ⇄ paused → done | failed | canceled | interrupted`

- 同一时刻只启动一个 runner。
- 失败默认跳过并继续下一个（设置可改为停止队列）。
- App 启动时把 `running/paused` 改为 `interrupted`，错误信息「上次退出时仍在转换」。
- 进度每 5 秒落盘一次，强退后能保留大致进度。

### 3.2 桥接协议

`bridge/runner.py` 启动后把 fd 1/2 重定向到任务日志，保留原始 stdout 作为 JSONL 通道。

事件（stdout，一行一个 JSON）：

```json
{"type":"ready","pid":123,"input":"/path/in.mp4"}
{"type":"stage","stage":"loading","detail":"加载引擎与模型"}
{"type":"bar_init","id":1,"total":13623,"desc":"movie.mp4","unit":"FPS","main":true}
{"type":"progress","n":804,"total":13623,"fps":21.7,"elapsed":37.6}
{"type":"done","output":"/path/out.mp4","duration":302.8,"warning":null}
{"type":"cancelled"}
{"type":"error","message":"输出时长异常：…","output":"/path/partial.mp4"}
```

命令（stdin）：

```json
{"cmd":"pause"}   // suspend_event.clear()
{"cmd":"resume"}  // suspend_event.set()
{"cmd":"cancel"}  // suspend_event.set() + stop_event.set()
```

stdin EOF 视为取消：App 崩溃/被强退时 runner 会自行停止，不留下孤儿进程。

### 3.3 进度条识别

iw3 的主进度条 `desc` 是输入文件名。`BridgeBar` 只把该条标记为 `main`，
其他条（Scene Boundary Detection、Audio 等）作为 `stage` 事件。主条 0.2 秒节流，
App 侧用 EMA 平滑 fps 和 ETA，暂停时间不计入。

### 3.4 输出与校验

- 正常模式：iw3 写 `X_3D_SBS.part.mp4`（分片 MP4），成功后 ffprobe 校验视频流和
  时长（与源片误差 ≤5 秒），再用 ffmpeg `-c copy -movflags +faststart` 重封装为
  `X_3D_SBS.mp4`，原子替换并删除 `.part`。
- 重封装失败：保留分片文件并给出警告，不丢转换结果。
- 串流模式：转换期间写分片 MP4 供 `/live/` 边写边播；结束后同样重封装为
  faststart MP4，再写 `.done` 标记。重封装期间维护 `.finalizing` 标记，索引页
  显示「整理中」；`serve_live` 全程持有同一个文件句柄，服务端原子替换文件时
  已开始的播放器不会读到错位数据。磁盘不足或重封装失败时保留分片文件并警告。
- `serve_range.py` 对未完成文件走 `/live/` chunked 输出，对完成文件支持 Range。

## 4. 文件地图

```
app/
├── Package.swift                       # tools 5.9，macOS 14+，Swift 5 模式
├── Resources/Info.plist                # Bundle ID com.movie3dstudio.app
├── build.sh                            # release 构建 + 组装 + 签名
├── Sources/Movie3DCore/
│   ├── Models.swift                    # Job/JobState/ConversionOptions/Preset/AppSettings
│   ├── CommandBuilder.swift            # UI 参数 → iw3 argv（唯一来源）
│   ├── PathRules.swift                 # 候选过滤、输出命名、冲突策略、临时文件
│   ├── Persistence.swift               # 原子 state.json、日志清理
│   ├── ProcessUtils.swift              # 阻塞执行 + 超时
│   ├── MetadataProbe.swift             # ffprobe JSON
│   ├── EngineCheck.swift               # 路径/MPS/补丁/版本/磁盘
│   ├── JobRunner.swift                 # 子进程、JSONL、暂停/取消/超时
│   └── StreamService.swift             # HTTP 服务 + adb reverse + 局域网地址
├── Sources/Movie3DStudio/
│   ├── main.swift / AppDelegate.swift  # NSApplication、菜单、打开文件
│   ├── AppModel.swift                  # 队列状态机、持久化、预设、串流
│   └── UI/                             # Theme、主窗口、6 个页面、详情 sheet、Quick Look 预览
└── Tests/Movie3DCoreTests/             # 20 个 Swift Testing 单测
```

## 5. 验收记录（2026-11-23 ~ 11-24）

环境：macOS 27.2、Apple Silicon 测试机、Swift 6.4.2 CLT、无 Xcode；
iw3 位于 `~/tools/nunif`，commit `b1286b2`，已打分片 MP4 与原地写入补丁。

### 5.1 桥接层（直接运行 runner.py）

- 33 秒测试片：812 帧，约 80 fps；输出 1706×480 H.264 + AAC。
- 暂停：帧数冻结在 212，resume 后继续到 404。
- 取消：退出码 2，`cancelled` 事件，保留部分文件，无残留进程。
- EOF：关闭 stdin 后进程自行停止。

### 5.2 App 端到端

- 1080p/45fps/60.6 秒测试片：2723 帧，用时 66.8 秒（约 54 fps，机器上另有
  iw3 任务占用约 9 核），输出 3840×1080 H.264 + AAC、60.6 秒、72.1 MB。
- `moov` 位于 `mdat` 之前（faststart 生效），ffprobe 流信息与时长正确。
- 取消后任务进入历史，状态「已取消」；点「重跑」使用原参数重新入队并成功完成。
- 5 分钟长片转换中 `kill -9` App：runner 在数秒内退出，无孤儿；重启后任务
  标记「已中断」（保留 2964/13623 帧进度），可一键重试并继续完成。
- 页面切换后队列仍持续刷新（修复了定时器在页面隐藏时被永久停掉的问题）。
- Quest 串流：启动后 `curl http://127.0.0.1:8090/` 返回 200；索引页列出文件；
  Range 请求返回 206（`Content-Range: bytes 0-1023/72135184`）；停止后端口释放。
  adb 检测显示「USB 已连接，端口已映射到头显」。
- 环境检查全绿：Python 3.12.16、iw3、ffmpeg、ffprobe、MPS、补丁、commit、adb。

### 5.3 单测

`cd app && ./test.sh`：8 个 suite、58 个测试全部通过。脚本每次清空独立
`.build-test` 再构建，并显式加载 CLT 自带的 `libTestingMacros.dylib`，
避免 SwiftPM 增量构建丢失 TestingMacros 插件信息的问题。

覆盖：参数构建（默认/4K/显式编码器/布局/时间区间/专家参数/引号解析）、
参数校验（范围/禁用覆盖输入输出/分辨率高于源片）、候选文件过滤、
输出模板/补丁扩展名/三种冲突策略/临时文件/完成判断、元数据文案、时钟文案、
GPU 自动限速策略，以及清空队列的选中回退、运行状态和中断任务处理。

桥接层另有 `bridge/test_runner.py`（28 个纯函数测试，`python3 bridge/test_runner.py`）：
时间格式解析、输出区间期望时长（含 `--start-time=…` 写法和越界截断）、
限速批大小映射、积压帧冲刷规则、重复参数取最后一个、`--max-workers` 强制串行，
以及专家并行 worker 的检测（用于决定是否提示已被忽略）。

### 5.4 复核补充（2026-11-24，高负载期间未跑 3D 转换）

- **CLI 的 Skybox 问题**：确认 `bin/movie3d` 原来直接 `exec iw3`，输出仍是分片 MP4；
  已加 `_remux_faststart` 收尾。用一个系统自带 15 秒 mov 拷贝做实测：重封装成功，
  `moov` 在 `mdat` 之前，时长 15.209 秒不变。
- **串流完成文件**：直接调用 `runner.finalize(stream=True)` 处理同一测试片，重封装
  成功、`.done` 写入、`.finalizing`/`.fragmented` 均正确清理，moov 在 mdat 前。
- **预设应用**：插入一个 queued 测试任务，启动后自动选中；预设页 7 个“应用到选中
  任务”按钮全部可用，应用「强沉浸」后状态文件里 divergence=2.5、
  convergence=0.45、presetName=强沉浸，输出路径不变。
- **重跑不覆盖**：构造一个已完成任务和同名输出文件，点「重跑」后输出路径自动变为
  `… (1).mp4`；因测试源文件不存在，任务在启动引擎前就失败，未占用 GPU。
- **串流服务**：索引 200、Range 206、`/live/../../etc/passwd` 返回 404。
- **原片定位/预览**：用一个系统自带 mov 建了临时队列任务，点「预览」弹出 Quick Look
  面板并正常显示画面；点「定位」打开 Finder 并选中该文件。测试任务已移除，测试前
  已有的 84 个任务保持原样、未被启动。
- 测试任务和临时文件已清理；复核结束后测试前已有的 84 个测试任务保持原样，未启动转换。

### 5.5 队列排序与原片确认（2026-11-27，高负载期间未跑 3D 转换）

- **调整顺序**：仅 `queued` 任务参与排序。卡片左侧新增六点拖动手柄，可拖到另一张
  排队卡片上；向下拖插到目标后面，向上拖插到目标前面。卡片右上角另有 ↑/↓ 和
  「置顶」，队首/队尾时对应按钮自动禁用。排序只重写 `jobs` 数组里的排队槽位，
  正在转换和历史任务的相对位置不动，结果立即写入 `state.json`。
- **原片确认**：卡片和任务详情都提供「定位」（Finder 选中源文件）和「预览」
  （系统 Quick Look），不需要先启动播放器或转码。
- **空格预览**：队列页根视图是 `QueueRootView`，可接收键盘焦点；点选卡片后焦点
  回到页面，按空格调用同一套 Quick Look。页面重新显示时自动拿回焦点；焦点在
  按钮或输入框时不会拦截空格，避免影响正常键盘操作。
- **拖动被单击手势吞掉**：`NSClickGestureRecognizer` 会接收子视图范围内的点击，
  手柄的 `mouseDragged` 收不到。给手势加代理，命中拖动手柄区域时直接不识别，
  手柄即可正常发起 `NSDraggingSession`。
- **长文件名挤压按钮**：中文长片名会把 ↑/↓/置顶 推出卡片。降低名称标签的横向
  抗压缩优先级，右侧状态与排序按钮保持完整可见，文件名中间省略。
- **实测**：用一个 84 个任务的测试队列验证。点第 1 张卡片的 ↓，顺序变为第 2、1、3…；
  点被移动卡片的「置顶」，恢复到第 1、2、3…。再用合成鼠标事件从第 1 张卡片的
  六点手柄拖到第 2 张卡片，状态文件中的前两项确实交换。测试完成后已退出 App、
  用备份恢复原始顺序并重启，84 个任务全部为「排队中」，未启动任何转换或 runner。
- **空格预览实测**：用 ffmpeg 生成 2 秒彩条测试片（未调用 GPU/3D 引擎），通过
  `open -a` 加到队列末尾，点选该卡片后按空格，Quick Look 面板弹出并显示测试片
  文件名。测试后退出 App、恢复 84 个任务的原始状态并重启，未启动转换。
- `cd app && ./test.sh`：6 个 suite、39 个测试全部通过。

### 5.6 拖动性能与 GPU 占用档位（2026-11-27）

**拖动卡顿**：原实现每次排序都会让 `signature` 变化，触发整页 84 张卡片重建；而界面
又要等 0.5 秒定时器才发现顺序变了，所以松手后要愣一会。

- `refresh()` 的 signature 改为忽略顺序，只比较“任务集合 + 状态”。
- 顺序变化走 `ScrollStackView.syncOrder()`，用 `insertArrangedSubview(_:at:)` 移动
  已有卡片，不重建视图、不丢宽度约束。
- 每张卡片记录上次的 `Job`、队内位置、队列总数和当前任务 ID，没变化就直接返回，
  0.5 秒定时刷新不再反复改 84 张卡的文案。
- 拖动落下、↑/↓、置顶成功后通过 `onQueueChanged` 立即刷新，不再等定时器。
- 实测 84 个任务：从第 1 张手柄拖到第 2 张，松手 150ms 内状态文件和界面顺序都已
  更新，卡片无重叠或错位。

**GPU 预算与前台优先**：主面板工具栏的「GPU」下拉包含「自动」和
100/75/50/25/10% 固定档位。

- `AppSettings.gpuShare: Double?` 保存固定档位，`gpuAuto: Bool?` 保存自动模式；
  两个字段都是可选的，旧状态文件按「100% 固定」处理。
- **先控提交，不再按进度回调睡眠**：`BatchPacer` 包装 `FrameCallbackPool.submit`，
  在每批 GPU 工作提交前等待；只统计这一批从预处理到返回的耗时 `p`，不把解码、
  编码、磁盘等待算进去。目标占比 `r` 时下一批最早在 `start + p/r` 提交；如果视频
  管线本身更慢，就不再额外等待。进度回调 `BridgeBar.update()` 只负责显示。
- 暂停时 `before_batch()` 会阻塞，不提交新批；恢复时 `PACER.reset()` 清掉旧计时，
  不会把暂停时间算成欠账。
- 桥接启动时按比例缩小 `--batch-size`：100% 保持用户批大小，75%→6、50%→4、
  25%→2、10%→1。App 任务带 `throttle_managed: true`，即使启动档位是 100% 也会
  强制 `--max-workers 0`，一次只跑一批，避免用户之后切档时线程池预读破坏限速。
  专家参数里写了非零 `--max-workers` 时，桥接会发一条 `warning` 事件并在日志说明
  已被忽略，任务详情同步显示；需要并行 worker 的用户应改用命令行。
- `--low-vram` 路径不经过 `FrameCallbackPool`，因此额外包装了
  `bind_single_frame_callback` 返回的生成器：运行到生成器时才统计 GPU 忙碌时间，
  专家参数下 GPU 预算仍然有效。
- **运行中切档**：stdin 的 `{"cmd":"throttle","ratio":0.5}` 改变目标比例；包装后的
  `FrameCallbackPool.__call__` 在主线程、下一帧到来时切换批大小。若队列里已积了
  >= 新批大小的帧，直接改成新大小会让 `len(frame_queue) == batch_size` 永远不成立，
  帧会一直积到片尾；`plan_batch_resize()` 会把下一帧的批大小临时设为
  `queued + 1`，先把旧帧连同这一帧提交，再恢复新批大小。切回 100% 会恢复原批大小。
  `--compile` 任务不改批大小，只调节奏。
- **自动前台优先**：每秒采样前台 App 的 CPU 时间（`proc_pid_rusage`）、键鼠空闲
  时间和整机 CPU（减去转片进程自身占用）。用户在操作其他应用、前台进程明显在算
  东西，或后台还有别的进程持续吃 CPU 时，连续两个采样后降到 25%；空闲 3/5/7 秒
  后逐步回到 50/75/100%。全程空闲保持 100%，不会自己降速。Movie3D 在前台时直接
  全速。策略是 `AutoThrottlePolicy`，有独立单测。串流任务不参与自动降速，避免
  边转边播断流。
- macOS 没有 per-process 的硬性 GPU 限额，所以这是“细粒度平均预算”，不是
  系统级配额；速度大致随比例下降。自动模式靠前台 CPU/空闲信号判断，不等同于
  精确的前台 GPU 归因；边转边播时不要用过低档位。

验证（**未跑 3D**）：`BatchPacer` 在 0.05 秒忙碌、1.0/0.5/0.1 比例下等待
0/0.055/0.453 秒；暂停时阻塞、恢复后不补旧账；批大小 16→16/6/4/2/1。
用真实 `FrameCallbackPool`（CPU 张量、模拟帧）复现积压场景：16 帧批先积 8 帧，
切到 10% 后第 9 帧立即形成 **9 帧批**提交，后续为 **1 帧批**，不再积到片尾。
这个过渡批会略高于新批大小，是“先清掉积压、再从下一批严格限速”的有意折中。
`--low-vram` 的单帧生成器在 10% 档实测第二次提交约等待 0.5 秒，说明包装生效。
自动策略单测覆盖“全程空闲保持 100%”和“恢复中再忙回到 25%”。UI 选「自动」后
`state.json` 写入 `gpuAuto: true`，选回 100% 写入 `gpuAuto: false, gpuShare: 1`。
Swift 测试 39 个、桥接测试 18 个全部通过。

### 5.7 复核修复：3D 强度与屏幕平面漏传（2026-11-28）

复核发现 `CommandBuilder.iw3Arguments()` 校验了 `divergence` / `convergence`，
却没有把它们加入 iw3 参数列表。引擎因此始终用默认 `2.0 / 0.5`，预设里的
「强沉浸 2.5 / 0.45」对成片无效。

- 在 `--synthetic-view right` 后补上
  `--divergence <value> --convergence <value>`。
- 原测试虽然设置了 2.5/0.45，但没有断言这两个参数；已补断言，并新增独立回归测试。
- 验证队列里的 84 个测试任务恰好都是默认 2.0/0.5，未受影响；本次没有启动转换。

### 5.8 清空队列（2026-11-29）

之前只有单张卡片的「移除」和历史页的「清空历史」，缺少批量清理待处理队列的入口。

- 队列工具条新增「清空队列」，只要存在 `queued` 或 `interrupted` 任务就可用。
- 弹窗明确显示数量，默认按钮是「取消」；确认后移除尚未开始和上次退出中断的任务，
  避免清完队列页仍残留无法开始的「已中断」卡片。
- 正在转换/暂停的任务、已完成/失败的历史记录和视频文件不受影响；已中断卡片会
  一并移除（它们同时出现在历史页）。当前任务被清掉或不存在时，同时结束队列运行
  状态和防休眠断言。
- 选中的排队任务被移除时，优先选中仍在运行的当前任务；没有当前任务则退到仍显示的
  运行/暂停/中断卡片；都没有时清空选中状态。
- 判断逻辑抽成 `Movie3DCore.QueueCleanup.clear` 纯函数，单测覆盖：只清排队、
  连同中断一起清、选中回退、无当前任务时停队列、空操作等 9 个场景。
- 用一个 84 个任务的测试队列验证了按钮和确认弹窗数量；测试时点「取消」，队列保持 84 个。

### 5.9 添加文件/文件夹卡顿修复（2026-11-29）

导入大文件夹或一次选很多文件时会明显卡顿。原因是导入链路同时做了几件重活：

- `addFolderInternal` 在主线程同步枚举整个文件夹、逐文件 `fileExists`、排序。
- 每个文件创建一个 `Task.detached` 跑 `ffprobe`，没有并发上限；一次加几百个文件会拉起
  几百个外部进程，`ProcessUtils.run` 还会每 50ms 轮询并固定等待 80ms 收尾。
- 每个探测结果回来都调用 `save()`，把整个队列用 pretty JSON 编码后原子写盘。
- `QueueViewController` 只要任务集合变化就 `rebuild`，把已有几十张卡片全部删掉重建。

修复：

- 文件/文件夹选择先改成异步 `beginSheetModal`，默认从 `~/Movies` 开始，避免系统面板
  从上次停留的 Pictures/iCloud 目录扫描；后续发现系统面板还会被输入法 XPC 拖死，
  最终改为内置浏览器（见 5.10）。
- 文件夹枚举移到 `Task.detached(priority: .userInitiated)`，完成后回主线程一次性入队；
  扫描期间状态栏提示“正在扫描文件夹…”。
- 新增 `PathRules.isCandidateName`，文件夹扫描只按文件名/扩展名过滤，再读取
  DirectoryEnumerator 已缓存的 `isRegularFile`，不再对每个文件重复 `fileExists`。
- `ffprobe` 改由 `OperationQueue` 执行，`maxConcurrentOperationCount = 4`；探测失败只在
  任务仍为 `queued` 时标记失败。
- 探测结果用 `scheduleSave()` 合并，最多每秒写一次完整状态；直接操作（开始/停止/删除等）
  仍然立即保存。
- 队列卡片改为增量同步：只删除消失的卡片、只创建新增卡片；一次新增超过 20 张时分批
  创建，每批之间让出 run loop，避免主线程一口气建几百个视图。
- 新增 `isCandidateName` 与 `FolderScan` 单测（非递归/递归/排除生成文件）。
  Swift 测试 39 个、桥接测试 18 个全部通过。

构建后 App 需要重启才会使用新代码；本次没有启动任何 3D 转换。

### 5.10 彻底绕开系统文件面板（2026-11-29）

5.9 的异步加载修掉了 App 自己的主线程扫描，但用户仍然反馈“点文件夹没反应，等好久”。
用 `sample` 抓系统面板进程 `com.apple.appkit.xpc.openAndSavePanelService` 的调用栈后确认：

- 面板主线程大部分时间停在 `_TSMRemoteViewReselectInputSource` →
  `IMKInputSession_Modern invocationAwaitXPCReply`，等待当前输入法
  `com.sogou.inputmethod.sogou` 回复。
- 搜狗输入法的 XPC 没有响应时，系统文件面板会一直等，表现为整张面板卡死；
  这不是队列、目录扫描或 App 主线程的问题。
- 当时两个 `openAndSavePanelService` 进程分别占用约 14% 和 37% CPU，`~/Movies`
  本身只有 6 个条目，排除“目录太大”这个原因。

修复：新增 `ImportBrowserViewController`，用 App 自己的 AppKit 列表选择文件/文件夹，
不再调用 `NSOpenPanel`，因此不会启动 `openAndSavePanelService`，也不会触发面板搜索框
的输入法激活。

- 左栏：影片、下载、桌面、文稿、主目录、电脑、外接磁盘、最近使用。
- 中间：Finder 风格分栏视图。每一级目录占一列（240pt），点文件夹在右侧追加一列，
  左侧各级目录保留、可直接回点；列内独立滚动，文件夹优先。
- 每一列在后台队列读目录，主线程只做一次 `reloadData`；视频模式支持多选，只显示
  `PathRules.isCandidateName` 认可的普通文件。
- 文件夹模式只允许选文件夹；文件仍会以灰色列出方便确认目录内容，但不能选中。
  「选择此文件夹」确认最右侧当前目录。
- 没有搜索框或可编辑路径框，不触发输入法；支持后退/前进/上一级/刷新和路径面包屑。
- 队列页、侧边栏「添加视频」、菜单「添加视频…/添加文件夹…」、设置页的路径「浏览」
  全部改用这个选择器。
- 实测：点「添加文件夹」后内置浏览器 0 秒出现，各级目录正常列出，
  选中后按钮变为「选择此文件夹」，取消正常；系统面板服务没有被拉起。

分栏布局踩到的两个坑，已在代码里注释：

- `BrowserColumn` 必须用手动 frame（`translatesAutoresizingMaskIntoConstraints = true`）。
  交给 Auto Layout 时，引擎按列内部约束计算，只有 27pt 的列头有确定高度，
  整列会被压成 27pt，表格可视高度为 0，表现为“标题能看见、文件一个都不显示”。
- `NSTableView.reloadData()` 之后会按列宽重算自己的 frame（还会多出 10pt），
  需要再压回可视区宽高；同时把 `focusRingType` 设为 `.none`，否则键盘焦点会在
  表格底边和右边画出一圈蓝色细线，看起来像一条莫名其妙的遮挡线。

### 5.11 队列多选移除（2026-11-29）

队列卡片原来只能逐个点「移除」，或者用「清空队列」整批清掉。现在支持多选：

- 普通点击：单选；⌘ 点击：追加/取消单个；⇧ 点击：从上次点击的锚点连选一段。
- 多选后按 Delete（退格）或点工具条「移除选中 (n)」即可批量移除。
- 卡片本身在多选集合里时，点它自己的「移除」也按整批处理，避免误以为只删一个。
- 正在转换/暂停的任务不允许移除：批量操作会自动保留它们，并在状态栏提示
  “N 个正在转换/暂停的任务已保留”。
- 选中集合只属于队列页；主选中项仍写回 `model.selectedJobID`，空格预览行为不变。
- 选择算法抽到 `Movie3DCore/QueueSelection.swift`，覆盖普通点击、⌘ 加减选、
  ⇧ 正反向连选、锚点缺失、点击不可见任务等 6 个单测。
- 实测：在 `/Users/Shared` 放 3 个 1 秒测试片，经「添加文件夹」入队后，
  普通点击/⇧ 连选/⌘ 取消分别得到 1/3/2 个选中；按 Delete 移除 2 个，
  再点工具条「移除选中 (1)」移除最后 1 个，队列回到 0 个等待。
  测试片和临时辅助工具已删除，未启动任何 3D 转换。

### 5.12 文件夹导入始终递归（2026-11-30）

「添加文件夹」原来的行为取决于设置项「选择文件夹时包含子文件夹」，而这一项默认关闭。
用户在分栏浏览器里选了一个文件夹后，只能看到第一层视频，子文件夹里的内容被漏掉，
和“添加这个文件夹”的直觉不符。

现在：

- `AppModel.addFolder` 固定 `recursive: true`；队列按钮、菜单「添加文件夹…」、
  拖入文件夹、分栏浏览器「选择此文件夹」全部走同一条递归扫描路径。
- 删除设置页的「选择文件夹时包含子文件夹」开关和 `AppSettings.recursiveDefault` 字段；
  旧 `state.json` 里的多余字段会被 `JSONDecoder` 忽略，不需要迁移。
- 分栏浏览器的说明文字改为“含所有子文件夹里的视频”。
- `FolderScan.candidates(recursive:)` 仍保留两种模式，既有非递归/递归单测不变。
- 实测：`/Users/Shared/movie3d-rec-test` 下放 4 个 1 秒测试片
  （`top.mp4`、`sub1/a.mp4`、`sub1/deep/b.mp4`、`sub2/c.mp4`），
  经「选择此文件夹」一次入队 4 个；随后清空队列，测试目录已删除，未启动转换。

### 5.13 高分辨率源片先缩放再转 3D（2026-11-30）

SBS 成片宽度是源片的 2 倍：1080p 源片生成 3840 宽没问题，但 6K 源片会生成
约 12288 宽、8K 源片会生成 15360 宽，超过 Quest 3 的 8K 解码上限。
另外，原来任务详情里的「输出分辨率」实际传给 iw3 的 `--resolution`，
它只控制**深度模型**的输入小边，并不会改变成片尺寸，标签有误导。

现在：

- 设置 → 输出新增「成片宽度上限」，默认 `8K · 7680`（Quest 3 可直接解码）；
  可选自动（不限制）、6K、4K 或自定义偶数宽度。
- 任务详情新增「成片宽度上限」下拉，可覆盖全局设置：
  跟随设置 / 自动 / 8K / 6K / 4K。
- 超过上限时，`CommandBuilder` 生成 ffmpeg 滤镜
  `scale=宽:高:flags=lanczos+accurate_rnd`，通过 iw3 的 `--vf` 在**解码阶段**
  先缩放，再送深度模型和合成。不写中间文件，不额外转码一遍。
  Lanczos 比默认 bicubic 更锐利，并保留准确舍入。
- 源片正好 4K（SBS 后 7680）或更小时不加滤镜；只缩不放。
- `scale` 只按成片宽度算：SBS/VR180 是 2 倍宽，Half SBS/TB/Anaglyph 是 1 倍。
- 同时传 `--max-output-width` + `--keep-aspect-ratio` 做后置兜底，
  预缩放后尺寸已经合规时 iw3 不会二次缩放。
- 专家参数里已有 `--vf` 时会与缩放滤镜合并（如 `crop=...,scale=...`），
  不覆盖用户滤镜；`--vf=...` 写法也会规范成 `--vf value`。
- 旧状态文件没有 `maxOutputWidth` 字段，启动时迁移为 7680；选「自动」会保存 0，
  之后不会被再次迁移。
- 按 8K 档的 16:9 包围盒同时限制高度（7680×4320）：TB 等高度翻倍的格式
  也会先缩放，不会生成 Quest 解不动的高瘦成片。
- 新增 12 个 `CommandBuilder` 单测：6K/8K 缩放、4K/1080p 不缩放、自动模式、
  Half SBS、TB 高度限制、奇数高度取偶、两种 `--vf` 合并写法、硬件码率折算。
  共 58 个单测通过。
- 用 ffmpeg 单帧验证滤镜：6144×3456 输入经滤镜输出 3840×2160。
  未启动任何 3D 转换。

### 5.14 硬件 HEVC 码率控制（2026-12-01）

用户反馈：71 MB 的 4K 源片（AV1，1.4 Mbps，6 分 29 秒）转换后的 SBS 文件
达到 2.5 GB。用 ffprobe 查实：

- 成片是 7680×2160 HEVC，视频码率 **54.5 Mbps**。
- iw3 对 `hevc_videotoolbox` 不生成任何编码参数，`--crf` 被忽略；
  ffmpeg/VideoToolbox 按分辨率给了一个极高的默认码率。
- 同时 SBS 宽度翻倍，像素数是源片的 4 倍，所以即使码率合理也会比源文件大。

修复：

- `CommandBuilder.hardwareVideoBitrate` 把 CRF 折算成每像素比特数
  （CRF20 ≈ 0.035 bpp，CRF 每 +6 约减半），乘以实际成片分辨率和帧率：
  8K30/CRF20 ≈ **17.4 Mbps**，CRF26 ≈ 8.7 Mbps，硬上限 30 Mbps。
- 桥接进程在导入 iw3 后 monkey-patch `make_video_codec_option`，
  给 VideoToolbox 编码器补 `b` 选项（不改上游源码），其它编码器不受影响。
- 任务 JSON 新增 `video_bitrate`；日志会打印实际注入的码率。
- 任务详情的编码器行加提示：“4K+ 默认硬件 HEVC，码率按分辨率和 CRF 自动折算”。
- 验证：
  - 用 PyAV 直接以 `options={"b":"12M"}` 编码 60 帧 7680×2160，
    实测输出 13.5 Mbps → PyAV 会把该选项传给 VideoToolbox。
  - 在 iw3 的 Python 环境里调用 patch 后的 `make_video_codec_option`：
    `hevc_videotoolbox` 返回 `{"b": "17418240"}`；`libx264` 仍返回
    `{"preset": "medium", "crf": "20"}`，软件编码路径不受影响。
  - 用 ffmpeg 实测 `hevc_videotoolbox -b:v 12M` 编码 8K 为 66 fps，
    6 分钟的片子硬件编码约 3 分钟。
  - Swift 58 个、桥接 28 个单测全部通过（新增码率和 AV1 选项单测）。
  - 本次没有重新跑 3D 转换；旧文件仍保留，需要时可另存一份低码率版本。

### 5.15 可选 AV1 编码（2026-12-01）

用户问能否用 AV1 做 8K。先确认播放端：

- Meta 官方 Browser 视频文档：Quest 3 在 H.265 和 AV1 上都支持 8K；
  AV1 硬件解码不支持 Quest 2 / Quest Pro。
- SKYBOX Quest v1.1.6 更新说明：支持 AV1 解码（Quest 3 only），
  可直接播放 8K YouTube（AV1）视频。
- 论坛反馈 8K HDR AV1 在 Quest 3 上可能卡顿；本项目输出是 8-bit SDR，
  风险较低。

实现：

- `VideoCodecChoice` 新增 `libsvtav1`，任务详情编码器下拉显示
  “AV1（软件，体积最小）”。自动模式仍优先硬件 HEVC，AV1 需手动选择或存进预设。
- `CommandBuilder` 把 `-vc libsvtav1` 原样传给 iw3；PyAV 环境里已带
  libsvtav1（SVT-AV1 v4.2.0）。
- 桥接的 monkey-patch 扩展为 `apply_codec_options`：
  VideoToolbox 补码率，libsvtav1 补 `crf` + `preset`，其它编码器不动。
  任务 JSON 新增 `video_crf` 和 `video_preset`；预设名映射到 SVT 数字
  （medium→8，fast→10；SVT 在 4K+ 会自动把上限卡到 9）。
- 8K 30fps 实测（同一 8K SBS 片段的 5 秒）：
  - CRF20：9.5 Mbps，编码约 84 fps。
  - CRF24：7.9 Mbps。
  - CRF30：5.4 Mbps。
  - 对照硬件 HEVC 17.4 Mbps：AV1 CRF30 的 SSIM 0.9934 还略高于
    HEVC 17M 的 0.9926，说明同等观感下 AV1 体积更小。
  - 6 分 29 秒的视频：AV1/CRF20 约 460 MB，HEVC 17M 约 850 MB，
    旧版 54M 是 2.5 GB。
  - 2 小时片子按 84 fps 估算，AV1 编码本身约 43 分钟；与 3D 推理同进程，
    会吃 CPU，但仍在“几十分钟”量级。
- 验证：PyAV 直接以 `options={"crf":"30","preset":"10"}` 编码 60 帧
  7680×2160 成功；在 iw3 环境里 patch 后 `libsvtav1` 返回
  `{"crf":"24","preset":"8"}`。Swift 58 个、桥接 28 个单测通过。
  没有启动 3D 转换。
- 按 CRF20/preset9 把用户现有的 2.5 GB SBS 文件重编码（不重跑 3D）：
  输出 402 MB、8.58 Mbps，耗时 72 秒（平均 162 fps）；音轨直接复制，
  时长一致，`moov` 在 `mdat` 前（faststart）；与原始 54 Mbps HEVC
  的 10 秒 SSIM 为 0.9938。原文件保留，新文件同目录 `_3D_SBS_AV1.mp4`。

### 5.16 GPU 百分比是“平均占空比”，不是平滑限频（2026-12-01）

用户反馈：把 GPU 预算调到 10% 后，负载曲线仍然是脉冲。原因不是限速没生效，
而是最小调度单位是**一帧**：

- 限速实现是“提交一帧/一批 → 按占空比睡眠”。10% 表示 GPU 忙 1 份、停 9 份。
- 8K 成片的一帧包含深度推理 + 8K 合成 + 编码，实测约 **0.3 秒**；
  10% 档位就是“满载 0.3 秒、空闲 3 秒”。曲线上的尖峰就是这个 0.3 秒。
- macOS 没有“把某个进程的 GPU 锁在 30% 频率”的公开接口；只要是一帧一帧算，
  峰值就必然是 100%。想缩短尖峰只能减少单帧工作量（降深度计算高度/
  降成片分辨率/换轻模型）；默认不改 8K 成片。
- 排查时还发现：整机 GPU 采样里，转换进程大部分时间在睡，99% 的持续负载
  来自 WindowServer / 屏幕共享等其它进程；不能全算到这个任务头上。

本次改进（下一次重启 App 后生效）：

- 所有限速档位（10/25/50/75%）都把批大小压到 **1 帧**。原来 50% 用 4 帧批，
  会出现“忙 1 秒、停 1 秒”的大方块；现在变成大量短脉冲，曲线更接近平均值。
- **不降成片分辨率**：内置「快速预览」仍跟随全局 8K 上限，预览也是
  7680×2160；只把 1080p 深度批大小压到 1（见 5.17）。
- GPU 下拉框的提示补充了“平均占用/单帧脉冲”的说明；想缩短单次脉冲可
  降低深度计算高度或成片宽度上限，但没有改默认值。
- 桥接单测 34 个、Swift 69 个全部通过。这些改动在重启 App 后生效；
  正在跑的任务不受影响。

### 5.17 转换进程为什么占几十 GB：深度模型的注意力矩阵（2026-12-01）

用户反馈转换时内存占用很大，而且会从 51 GB 涨到 68–70 GB。拆开看：

- Activity Monitor 里转换进程显示约 **51–70 GB**，但 `ps` 的 RSS 只有约 1 GB。
  多出来的部分是 `IOAccelerator (graphics)`，即 Metal/统一内存里的
  GPU 张量，会计入进程的 physical footprint，不算普通堆内存。
- **不是 8K 成片造成的**。8K 输出只影响后面的合成/编码，深度模型看到的
  始终是 `--resolution 1080` 缩放后的 1080p 画面。
- 真正的元凶是 Depth Anything V2 的全局注意力：输入短边 1080 时，
  16:9 画面约 1.08 万 token；单个头的注意力矩阵是
  `10764² × 2 字节 ≈ 232 MB`，ViT-S 有 6 个头，合计约 **1.4 GB/帧**。
  iw3 默认还做水平翻转增强，一次前向要算原图和翻转图两份，于是
  **约 2.8 GB/帧**。`--batch-size 16` 时，光注意力矩阵就约 **45 GB**，
  再加上 softmax、QKV 和分配器缓存，实测到 **68–70 GB**。
- 5K 超宽素材更糟：短边 1080、长边约 2900，token 数约 1.6 万，
  注意力矩阵按平方增长，batch=16 理论上能到 100 GB。新任务启动
  40 秒就显示 68 GB，原因就在这里。
- 档位降回 25% 后批大小变成 1–2，但 PyTorch 的 MPS 分配器会缓存峰值，
  不会立刻把内存还给系统，所以 footprint 仍停在 70 GB 左右。
- 同一时间还有另一个独立的大户：本地推理服务 `inferd`
  （Qwen3.8-Flash-Next-oQ4e-mtp，256K 上下文）常驻 **162 GB**。
  它和 Movie3D 无关；不用本地模型时应通过 Inferd Control 退出/卸载。
- 整机 256 GB，两个大户加 DrawThings（约 13 GB）、MLX-Serve（约 8 GB）
  后接近 240 GB，系统开始用 25 GB swap，所以整体内存压力很大。

本次改进（下一次重启 App 后生效）：

- `CommandBuilder.effectiveBatchSize` 增加深度分辨率上限：
  `--resolution >= 1080` 时批大小强制压到 **1**，不再允许 16 帧批；
  720p 及以下保留用户设置（token 数少，注意力矩阵小得多）。
- 内置「快速预览」预设本身也改成 `batchSize = 1`，避免 UI 上仍显示 16。
- 另保留大尺寸成片（长边 > 4096，如 8K SBS、4K TB）的合成批上限 **4**，
  作为第二道保险；1080p/4K SBS 不受影响。
- 补了 11 个回归测试，覆盖 1080p 深度限批、720p 不限批、无源尺寸、
  8K SBS、4K TB、显式小批、1080p 成片、1079 对齐、专家参数和预览 8K
  回归；Swift 单测 **69 个全部通过**。
- 运行中的任务不受影响；已经涨上去的 70 GB 只能取消任务才会释放。

实测批大小对深度阶段速度的影响（Any_V2_S，1080p，MPS，含翻转增强）：

| batch | 每批耗时 | 吞吐 |
|---:|---:|---:|
| 1 | 0.19 s | 5.31 帧/秒 |
| 2 | 0.36 s | 5.61 帧/秒 |
| 4 | 0.77 s | 5.21 帧/秒 |
| 8 | 1.65 s | 4.85 帧/秒 |

批大小几乎不改变吞吐，batch 8 反而比 batch 1 慢约 9%；batch 16
只会更慢、更占内存。因此把 1080p 深度批压到 1 不是降速，而是
去掉纯浪费的 60 GB 显存。

### 5.18 代码审查后的安全兜底（2026-12-01）

按代码审查结论补了几处保护：

- **专家参数禁止覆盖安全参数**：`--batch-size`、`--resolution`、
  `--max-output-width`、`--max-output-height` 加入 `forbiddenExtraArgs`，
  同时识别 `--flag=value` 形式；校验会直接报错，避免绕过显存/输出上限。
- **桥接层二次兜底**：`runner.py` 的 `cap_depth_batch` 再解析最终 args，
  按 `--resolution`（向上取整到 14 的倍数）把 1080p 级深度批压到 1；
  这样旧任务 JSON、手工 job 或未来 UI 路径也绕不过去。
- **界面显示实际批大小**：任务详情在 1080p 深度时把批大小锁定为 1，
  并显示“1080p 深度固定 1 帧（显存保护）”；切回 720p 会恢复用户原值。
- **保留自定义成片宽度**：任务级 `maxOutputWidth` 不是 0/5760/7680/3840
  时，详情页会动态加一项“自定义 · N”，应用参数不会再把它重置成跟随设置。
- **上游兼容**：`install_codec_options` 用 `getattr` 取
  `make_video_codec_option`，缺失时记 warning 并跳过，不再让任务崩在加载阶段。
- **阈值按引擎对齐**：1079 会被 iw3 取整成 1092，现在也按 1080p 级限批。
- **悬空 `--vf`**：专家参数以孤立 `--vf` 结尾时直接补缩放滤镜，不再生成
  两个连续的 `--vf`。
- 回归测试：Swift **69 个**、桥接 **34 个**全部通过；release 已重建。
- 已知未验证项：8K 合成在 batch 4 下的显存峰值仍只有估算，没有样片实测；
  如果后续再出现 8K 内存峰值，优先把 `largeOutputBatchLimit` 降到 2/1。


## 6. 已修复问题

| 问题 | 原因 | 修复 |
|---|---|---|
| 窗口启动后高度塌成 46px | Auto Layout 按 fittingSize 压缩窗口 | 根视图加最小宽高约束（1060×700） |
| 侧边栏文字/图标不显示 | 缺少 `translatesAutoresizingMaskIntoConstraints = false`，后续改用直接约束 | 重写侧边栏布局 |
| 深色主题发白/白底 | 动态颜色在窗口 appearance 生效前解析 | 统一使用固定深色 CGColor |
| 滚动区内容贴到底部 | `NSScrollView.documentView` 未翻转坐标 | 使用 `FlippedView` |
| 切页后队列画面冻结 | `viewWillDisappear` 停掉定时器，容器复用页面时不再触发 `viewDidAppear` | 定时器常驻 + `view.window != nil` 判断 |
| 串流页未启动时显示白色空块 | QR 可见性只在文本变化时更新 | 每次刷新都更新可见性 |
| 索引页文案仍提 `movie3d-stream` | 服务端静态文案未更新 | 改为 App 操作提示，标题改为 Movie3D Studio 串流 |
| CLI 输出分片 MP4，Skybox 打不开 | `movie3d` 直接执行 iw3，没有 faststart 收尾 | 新增 `_remux_faststart`，转换成功后无损重封装 |
| 串流“已完成”文件仍是分片 MP4 | 串流模式只写 `.done`，不重封装 | 结束后重封装；`.finalizing` 标记“整理中”，失败写 `.fragmented` 并降级提示 |
| 已开始的边转边播在文件替换后可能读到错位数据 | 服务端每次读取都重新 open 文件 | `serve_live` 全程持有旧 inode 的文件句柄 |
| 只转一段时被误判“输出时长异常” | 校验用整片时长做期望值 | `expected_duration()` 按 `--start-time/--end-time` 计算期望时长 |
| “重跑”会覆盖已有成片 | retry 沿用原输出路径并 force | retry 按冲突策略重新取名；串流任务看 `.done` 判断是否真完成 |
| 勾选“覆盖”却没有确认框 | 冲突策略只有 UI 文案 | 添加/重跑时对已存在输出弹确认 |
| 预设“应用到选中任务”永远不可用 | `selectedJobID` 从未赋值 | 卡片单击选中 + 启动时自动选中第一个排队任务 |
| 加入队列后无法确认原片 | 卡片只有开始/详情/移除 | 卡片和详情增加「定位」「预览」；预览用系统 Quick Look，不启动转码 |
| “清空历史”清不掉“已中断” | `clearFinished` 漏了 interrupted | 一并清除并清理选中状态 |
| 播放缺失输出时无任何提示 | `alertMessage` 是 SwiftUI 遗留、没有 UI 读取 | 改为直接弹 NSAlert |
| 状态栏 toast 永久停留 | 只赋值不清空 | `showToast` 4 秒后按 token 清除 |
| 串流目录残留 `.done` 会把新任务标成已完成 | 只用 mp4 文件是否存在判断重名 | 重名检查同时看 `.done`，启动时清理旧标记 |
| `/live/` 可路径穿越读目录外文件 | 直接 `join(cwd, rel)` | realpath 校验必须位于串流目录内 |
| 设置可保存空的输出/串流目录 | 没有必填校验 | 应用设置前检查并提示 |
| 拖动手柄拖不动 | 卡片单击手势先接收了子视图内的鼠标事件 | 手势代理排除手柄区域，拖动正常 |
| 长文件名把 ↑/↓/置顶 挤出卡片 | 名称标签抗压缩优先级过高 | 名称改为中间省略，排序和状态控件固定可见 |
| 拖动松手后要等一会才重排 | 排序触发整页 84 张卡片重建，并等 0.5 秒定时刷新 | 排序只移动现有卡片，操作后立即刷新；卡片更新做差量 |
| 预设的 3D 强度/屏幕平面不生效 | `CommandBuilder` 只校验、没把参数传给 iw3 | 补 `--divergence` / `--convergence` 并加回归测试 |
| 低档位会按含解码/编码的进度间隔睡眠，可能多等很久 | 限速放在 `BridgeBar.update()`，把管道等待也算成 GPU 忙碌 | 改为提交前 `BatchPacer`，只统计批次实际耗时 |
| 100%→10% 切换后仍按 16 帧大批猛跑 | 批大小只在任务启动时决定 | 运行中切档在下一帧生效，并冲刷已积压的旧帧 |
| 切小批后帧一直积到片尾 | 提交条件只认 `len == batch_size`，积压长度已超过新批大小 | 下一帧临时按 `queued+1` 冲批，再恢复新批大小 |
| 自动模式全程空闲也先降到 50% 再升回来 | 空闲恢复逻辑没有先判断当前是否已全速 | 目标已是 100% 时空闲不降速；连续两次忙才降档 |
| `--low-vram` 时 GPU 预算不生效 | 该路径不走 `FrameCallbackPool` | 包装 `bind_single_frame_callback` 的生成器，单帧路径也按批打点 |
| 专家 `--max-workers` 会破坏运行中限速 | 启动 100% 时未强制串行 | App 任务带 `throttle_managed`，始终强制单批提交；检测到非零 worker 时发 warning 并在任务详情提示 |
| 重复 `--batch-size` / `--max-workers` 只改第一个 | argparse 实际取最后一个 | 扫描并修改最后一个/全部重复项 |
| stdin 收到非对象 JSON 会退出读线程 | `command.get` 在数组上抛异常 | 先检查 `isinstance(command, dict)` |
| 点「添加文件/文件夹」系统面板卡死 | 面板服务等待搜狗输入法 XPC 回复 | 用内置 `ImportBrowserViewController` 替代 `NSOpenPanel` |

## 7. 已知限制与后续

- 暂未做模型下载向导：首次运行由 iw3 自动下载，缺网时环境检查会提示。
- 任务卡片已改为增量同步；一次新增超过 20 张时分批创建，日常几十个任务足够。
- 历史「重跑」会新建一次尝试（attempts+1），不保留旧输出文件（按冲突策略改名）。
- GPU 档位是应用层按批次细粒度限速的平均占用，不是 macOS 的硬性限额；实际占用会随
  素材分辨率和每帧耗时波动。边转边播需要足够吞吐，不建议用 10% 档。
- 分享给他人前需要：正式签名/公证、DMG、第三方许可页、模型与 Python 环境分发方案。
- 可选优化：详情页日志增量刷新、按任务覆盖输出目录、英文界面。

## 8. 调试入口

```bash
# 直接跑桥接（不经过 App）
python3 bridge/runner.py --job /path/job.json --no-stdin

# 任务状态与日志
cat ~/Library/Application\ Support/Movie3D\ Studio/state.json
ls ~/Library/Application\ Support/Movie3D\ Studio/logs/

# 串流
curl -I http://127.0.0.1:8090/
adb reverse --list

# 单测
cd app && ./test.sh
```

App 内「任务详情」可看实时日志尾部；「设置 → 查看检查结果」可逐项排查环境。
