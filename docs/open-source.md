# 开源发布记录

- 日期：2026-11-29
- 仓库：https://github.com/Linwei-Chen/movie3d-studio
- 可见性：Public
- 许可证：MIT（用户确认）
- 默认分支：`main`

## 发布内容

仓库包含 App 源码、核心单测、桥接脚本、命令行工具、nunif 补丁、HTTP 串流服务和文档。
首次提交共 60 个文件。

同时补充了：

- `LICENSE`：MIT。
- `THIRD_PARTY_NOTICES.md`：nunif/iw3 的 MIT 许可，以及 FFmpeg/PyAV 二进制分发的
  GPL 注意事项。
- `.gitignore`：排除 SwiftPM 构建目录、`.app` 产物、Python 缓存、转换产物、日志和
  运行时状态。
- README 的 clone / `setup.sh` / 构建步骤。

## 未上传的内容

以下内容只存在于本机，没有进入 Git 仓库：

- `~/Library/Application Support/Movie3D Studio/state.json`（队列、历史、设置）。
- 任务日志、源视频、转换后的视频和串流文件。
- `app/.build/`、`app/.build-test/`、`app/dist/`、`bridge/__pycache__/`。
- 任何账号 token、密码或私钥。

发布前用 `git grep --cached` 扫描过常见密钥模式和个人绝对路径，未发现敏感信息。

## 后续更新

```bash
cd /Users/chenlinwei/Documents/code/video3d
git add -A
git commit -m "说明本次改动"
git push
```

当前仓库没有配置 CI、Release 二进制或 DMG；需要时再补。
