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

`cd app && ./test.sh`：5 个 suite、36 个测试全部通过。脚本每次清空独立
`.build-test` 再构建，并显式加载 CLT 自带的 `libTestingMacros.dylib`，
避免 SwiftPM 增量构建丢失 TestingMacros 插件信息的问题。

覆盖：参数构建（默认/4K/显式编码器/布局/时间区间/专家参数/引号解析）、
参数校验（范围/禁用覆盖输入输出/分辨率高于源片）、候选文件过滤、
输出模板/补丁扩展名/三种冲突策略/临时文件/完成判断、元数据文案、时钟文案、
GPU 自动限速策略，以及清空队列的选中回退、运行状态和中断任务处理。

桥接层另有 `bridge/test_runner.py`（18 个纯函数测试，`python3 bridge/test_runner.py`）：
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
- `cd app && ./test.sh`：5 个 suite、36 个测试全部通过。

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
Swift 测试 36 个、桥接测试 18 个全部通过。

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

## 7. 已知限制与后续

- 暂未做模型下载向导：首次运行由 iw3 自动下载，缺网时环境检查会提示。
- 任务列表使用整页重建（任务数量大时可能变慢，日常几十个任务足够）。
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
