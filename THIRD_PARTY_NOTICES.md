# 第三方组件与许可

Movie3D Studio 本身以 MIT 许可证发布（见 `LICENSE`）。它依赖或调用以下第三方组件，
这些组件仍归各自作者所有，并遵循各自的许可证。

## nunif / iw3

- 项目：https://github.com/nagadomi/nunif
- 用途：2D→3D 深度估计与合成引擎。
- 许可证：MIT
- 版权：Copyright (C) 2019-2023 nagadomi

`patches/` 目录中的补丁是对该项目的修改，按 MIT 许可证分发。本项目不包含
nunif 的完整源码；`setup.sh` 会从上游仓库克隆，并锁定到 `patches/nunif_commit.txt`
记录的 commit。

## FFmpeg / PyAV

- FFmpeg：https://ffmpeg.org/
- PyAV：https://github.com/PyAV-Org/PyAV
- 用途：视频解码、编码、重封装。

FFmpeg 的许可证取决于具体构建选项（LGPL 或 GPL）。nunif 的 README 也提示：
PyAV 官方 wheel 可能包含 GPL 版本的 FFmpeg 库，因此**分发包含这些依赖的二进制包**
时需要自行核对并履行相应的 GPL 义务。本仓库只分发源代码，不包含 FFmpeg/PyAV 二进制。

## 其他 Python 依赖

`setup.sh` 安装的 PyTorch、torchvision、OpenCV、NumPy、timm 等依赖遵循各自许可证。
分发二进制或商业版本前，请逐项核对其许可证与模型权重条款。

## Apple 框架

App 使用 AppKit、QuickLook、CoreGraphics、Metal/MPS 等系统框架，不随本仓库分发。
