# Movie3D Studio — 2D 电影转 3D（Mac → Meta Quest）

把普通 2D 视频转换成左右格式（SBS）3D，在 Quest 3 等头显里观看。
转换引擎使用开源项目 [nunif/iw3](https://github.com/nagadomi/nunif)：深度估计 +
row_flow 合成，Apple Silicon（MPS）原生运行。

现在有两套用法：

- **桌面 App（推荐）**：`Movie3D Studio.app`，拖入视频 → 排队 → 转换 → 播放/串流，全图形界面。
- **命令行**：`bin/movie3d` / `bin/movie3d-stream`，适合脚本和批量自动化。

## 快速开始

### 1. 打开 App

要求：Apple Silicon Mac、macOS 14+、已安装 Xcode Command Line Tools。
首次使用先运行安装脚本（会创建 conda 环境、克隆并补丁 iw3、安装 adb）：

```bash
git clone https://github.com/Linwei-Chen/movie3d-studio.git
cd movie3d-studio
./setup.sh
app/build.sh                    # 编译并组装 app/dist/Movie3D Studio.app
open "app/dist/Movie3D Studio.app"
```

如果已经有可用的 Python/iw3 环境，可以在 App 的「设置」和「环境检查」里指定路径，
跳过 `setup.sh`。

也可以直接把 App 拖进「应用程序」。首次打开如果被 Gatekeeper 拦截，
右键 App →「打开」，或执行：

```bash
xattr -dr com.apple.quarantine "app/dist/Movie3D Studio.app"
```

### 2. 转换

1. 点「添加视频」或把电影拖进窗口；也支持 `open -a "Movie3D Studio" 电影.mkv`。
2. 右上角选默认预设（首次用「标准电影」即可）。
3. 点「开始队列」。转换进度、fps、剩余时间都会实时显示。
4. 完成后在「历史记录」里点「播放」，或去输出目录找 `电影_3D_SBS.mp4`。

选中队列里的卡片后按**空格键**，可以直接用系统 Quick Look 预览原片，确认是不是要处理的视频。

主面板工具栏右侧的「GPU」可以选择 **自动 / 100% / 75% / 50% / 25% / 10%**：

- **自动**：你用其他应用、或后台还有别的进程持续吃 CPU 时自动降到 25%，前台空闲
  后按 50% → 75% → 100% 逐步恢复；全程空闲不会自己降速。
- 固定档位：100% 全速；调低后自动缩小每批处理帧数，并拉开批次间隔，让 GPU 的工作
  变成短促、密集的小片段，而不是长时间满载。速度大致按比例下降，运行中切换会从
  下一批生效。

macOS 没有给单个进程设置 GPU 硬上限的接口，所以这是细粒度的平均限速，不是系统级
配额。边转边播时不要调得太低，否则转换速度可能跟不上播放帧率。

默认参数：3D 强度 2.0、屏幕平面 0.50、Any_V2_S 深度模型、row_flow 合成、
CRF 20、batch 16、最大 60 fps、左右全宽 SBS。可在「预设」和任务详情里改；
任务会用上你设置的 3D 强度和屏幕平面（这两个参数之前漏传给引擎，已修复）。

### 3. 在 Quest 里看

**方式 A：USB（推荐）**

1. Quest 开启开发者模式，USB 连接 Mac，并在头显里允许调试。
2. App →「Quest 串流」→「启动串流」。App 会自动执行 `adb reverse`。
3. 头显浏览器打开 `http://localhost:8090/`，点片名播放。
4. 全屏视频 → 浏览器底部「屏幕」图标 → **Display Mode → 3D Side-by-Side**。

**方式 B：局域网**

同一 Wi-Fi 下，打开 App 显示的 `http://<Mac-IP>:8090/`（设置里可关闭局域网绑定）。

> 注意：局域网串流没有密码，同一网络下的任何人都能打开串流页并播放/下载里面的
> 视频。只在可信网络开启；在公共 Wi-Fi 或宿舍/办公室网络建议关闭，改用 USB。

**边转边播**：用「Quest 边转边播」预设添加任务，转换的同时就能在头显里看，
不用等整部转完。转换中的文件在索引页标「转换中 · 边转边播」。
转换速度需高于片源帧率，24fps 电影余量充足，45/60fps 素材余量较小。

## App 功能

| 页面 | 内容 |
|---|---|
| 转换队列 | 拖拽导入、批量/文件夹（自动递归所有子文件夹）、预设选择、开始/暂停/取消、逐任务进度与日志；排队任务可拖动左侧手柄或点 ↑/↓ 调整顺序、点「置顶」优先处理、⌘/⇧ 多选后按 Delete 或点「移除选中」批量移除、点「清空队列」批量移除未开始和已中断任务；每条任务可「定位」到 Finder 或「预览」原片（系统 Quick Look），选中卡片后按空格也能预览 |
| 任务详情 | 参数快照、实时日志、输出区间、在 Finder 显示、另存为预设；可单独设置成片宽度上限（跟随设置 / 自动 / 8K / 6K / 4K）；4K+ 硬件 HEVC 按分辨率和 CRF 自动折算码率（8K30/CRF20 约 17 Mbps，避免默认 54 Mbps 的巨型文件）；编码器可选 AV1（SVT-AV1，Quest 3/SKYBOX 支持 8K AV1） |
| 历史记录 | 成功/失败/取消筛选、播放、重跑、打开输出、清空记录 |
| 预设 | 内置 7 套参数（标准、强沉浸、柔和自然、动画、快速预览、高质量收藏、Quest 边转边播），支持自定义 |
| Quest 串流 | 启停 HTTP 服务、USB/局域网地址、二维码、adb 状态、串流目录 |
| 设置 | Python/nunif/ffmpeg/ffprobe/adb 路径、输出位置与命名、冲突策略、成片宽度上限（默认 8K，超限时 Lanczos 先缩放再转换）、失败策略、防休眠、串流端口 |
| 环境检查 | Python、引擎、ffmpeg、MPS、补丁、版本、adb、磁盘逐项检测 |

其他行为：

- 同一时间只跑一个任务，避免多个进程抢 GPU。
- 「GPU」可选「自动（前台优先）」或固定预算：100% 全速，50% 大约是一半速度，10% 适合后台慢慢跑。
- GPU 预算要求串行提交：专家参数里如果写了 `--max-workers`，App 会改回 0，并在
  任务详情显示提示；需要并行 worker 请改用命令行。
- 只有「排队中」的任务能调整顺序：拖动卡片左侧的六点手柄，或点卡片右上角 ↑/↓；
  点「置顶」直接移到队首。正在转换和历史任务不受影响，顺序会自动保存。
- 「清空队列」移除尚未开始和上次中断的任务，需要二次确认；正在转换/暂停的任务和
  已完成/失败的历史记录不动，已中断卡片会一并移除，不会删除任何视频文件。
- 队列和历史自动保存；App 被强退后重启，正在跑的任务会标记「已中断」，可一键重试。
- 转换时自动阻止 Mac 休眠；输出先写 `.part.mp4`，成功后才重封装为可拖动的 MP4。
- 同名输出默认自动改名，不会覆盖已有文件。

## 数据位置

| 内容 | 路径 |
|---|---|
| 配置、队列、历史 | `~/Library/Application Support/Movie3D Studio/state.json` |
| 任务日志 | `~/Library/Application Support/Movie3D Studio/logs/` |
| 默认输出 | 与源文件同目录；可在设置改成固定目录 |
| 串流目录 | `~/Movies/Movie3D Studio/Stream` |
| 引擎 | `~/tools/nunif`（模型缓存在其 `iw3/pretrained_models`） |
| Python 环境 | `~/miniforge3/envs/iw3` |

## 命令行（可选）

```bash
./setup.sh                       # 新机器：建 conda 环境、克隆 nunif、打补丁、装 adb
movie3d 电影.mkv                  # 整片转换 → 电影_3D_SBS.mp4
movie3d 电影.mkv -d 2.5           # 更强的 3D
movie3d-stream 电影.mkv -d 2.5    # 转换 + 起流服务 + adb reverse
```

常用参数：

| 参数 | 默认 | 说明 |
|---|---|---|
| `-d, --divergence` | 2.0 | 总视差量，3D 强度 |
| `-c, --convergence` | 0.5 | 零视差平面位置 |
| `--depth-model` | Any_V2_S | 可选 VDA_Stream_S（时序更稳、慢约 3 倍） |
| `--method` | row_flow | 合成方法 |
| `--crf` | 20 | 画质，越小越清晰、文件越大 |
| `--batch-size` | 4（脚本默认） | 内存够可加大；App 默认 16 |

命令行产物同样是分片 MP4，写完由 `movie3d` 重封装；`movie3d-stream` 的产物在
`video3d/stream/`，已有完成文件会跳过，确需重转用 `VIDEO3D_FORCE=1`。

## 目录结构

```
video3d/
├── app/                       # 原生 macOS App（SwiftPM + AppKit）
│   ├── Sources/Movie3DCore/   # 参数、路径、ffprobe、引擎检查、队列进程、串流
│   ├── Sources/Movie3DStudio/ # 窗口与页面
│   ├── Tests/Movie3DCoreTests # Swift Testing 单测
│   ├── build.sh               # 编译 + 组装 .app + ad-hoc 签名
│   └── dist/                  # 构建产物
├── bridge/runner.py           # App ↔ iw3 桥接：JSONL 进度、暂停、取消、输出校验
├── server/serve_range.py      # HTTP Range / 实时流 / 索引页
├── bin/                       # 命令行入口
├── patches/                   # 对 nunif/iw3 的本地补丁
├── docs/                      # PRD、实现记录、Quest 播放说明
└── setup.sh
```

## 构建与测试

```bash
app/build.sh                    # release 构建
cd app && ./test.sh             # 69 个核心单测（Swift Testing）
cd bridge && python3 test_runner.py  # 34 个桥接单测
```

项目构建环境只有 Xcode Command Line Tools，没有 Xcode，因此：

- UI 使用 AppKit 纯代码布局（SwiftUI 的 `@Observable` 宏需要 Xcode 的宏插件）。
- 单元测试使用 Swift Testing（CLT 不带 XCTest）。
- App 为 ad-hoc 签名，未做公证；分享给他人时需要对方右键打开，或后续配置
  `CODESIGN_IDENTITY` 做正式签名/公证。

## 实测性能（Apple Silicon 测试机）

| 场景 | 吞吐 | 说明 |
|---|---|---|
| 1080p、batch 16 | ~60–70 fps | 空闲机器；2 小时 24fps 电影约 45–55 分钟 |
| 1080p、batch 4 | ~60 fps | 低内存模式 |
| 4K HEVC 输出 | ~20–28 fps | 自动用 `hevc_videotoolbox` |
| VDA_Stream_S | ~10–12 fps | 时序更稳，适合收藏 |

帧率与机器负载强相关：本地大模型、视频会议会明显抢占 GPU/CPU。

## 已知限制

- 只有单任务队列；不做 MKV/HDR/多音轨编辑；输出为 MP4（H.264/HEVC + AAC）。
- 实时流不支持拖动；完整文件地址可拖动。
- 首次转换需加载模型，开始出进度前有几十秒准备时间。
- 模型缺失时由 iw3 自动下载，暂未做下载向导。
- 未做沙盒、DMG、自动更新、英文界面；这些留给后续商业化里程碑。

更多实现细节与验收记录见 [docs/app-implementation.md](docs/app-implementation.md)，
Quest 播放设置见 [docs/quest-playback.md](docs/quest-playback.md)。

## 开源协议

本项目使用 [MIT License](LICENSE) 开源。底层引擎 [nunif/iw3](https://github.com/nagadomi/nunif)
同样是 MIT 许可；FFmpeg、PyAV 等依赖的许可与二进制分发注意事项见
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

欢迎提交 Issue 和 Pull Request。请注意：本项目只提供转换工具，不包含、也不分发任何
电影内容；请只转换自己拥有权利的视频。
