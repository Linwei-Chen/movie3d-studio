#!/bin/zsh
# 全新机器一键安装（macOS / Apple Silicon）
set -e
ROOT="${0:A:h}"
NUNIF="${VIDEO3D_NUNIF:-$HOME/tools/nunif}"
ENVNAME="${VIDEO3D_ENV:-iw3}"
CONDA="${CONDA_EXE:-$HOME/miniforge3/bin/conda}"
PY="$HOME/miniforge3/envs/$ENVNAME/bin/python"

echo "==> 1/4 conda 环境 ($ENVNAME)"
if [ ! -x "$PY" ]; then
  "$CONDA" create -y -n "$ENVNAME" python=3.12
fi

echo "==> 2/4 Python 依赖"
"$PY" -m pip install -q torch torchvision "numpy<2" "timm>=1.0.30" "av==19.0.2" \
  scipy opencv-contrib-python-headless requests tqdm diskcache psutil pyyaml \
  platformdirs packaging filelock wxpython hypercorn quart cryptography aiofiles \
  fastapi PyOpenGL jinja2 python-multipart websockets anyio pysubs2 mss \
  "pyopenssl==23.2.0" einops simpleeval
"$CONDA" install -y -n "$ENVNAME" -c conda-forge ffmpeg -q

echo "==> 3/4 nunif 引擎 + 补丁"
if [ ! -d "$NUNIF/.git" ]; then
  git clone https://github.com/nagadomi/nunif.git "$NUNIF"
fi
VIDEO3D_NUNIF="$NUNIF" "$ROOT/patches/apply.sh"

echo "==> 4/4 adb（USB 传输用）"
if [ ! -x "$HOME/tools/platform-tools/adb" ]; then
  mkdir -p "$HOME/tools"
  curl -sL -o /tmp/pt.zip "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip"
  unzip -q -o /tmp/pt.zip -d "$HOME/tools" && rm -f /tmp/pt.zip
fi

echo ""
echo "完成。命令已可用（若 ~/.local/bin 在 PATH 中）:"
echo "  ln -sf $ROOT/bin/movie3d        ~/.local/bin/movie3d"
echo "  ln -sf $ROOT/bin/movie3d-stream ~/.local/bin/movie3d-stream"
