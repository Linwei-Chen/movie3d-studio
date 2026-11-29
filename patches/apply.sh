#!/bin/zsh
# 给 nunif 应用本地补丁（幂等：已打过的会跳过）
set -e
ROOT="${0:A:h}"
NUNIF="${VIDEO3D_NUNIF:-$HOME/tools/nunif}"
cd "$NUNIF"
for p in "$ROOT"/*.patch; do
  name="${p:t}"
  if patch -p0 --dry-run --silent < "$p" >/dev/null 2>&1; then
    patch -p0 < "$p"
    echo "applied: $name"
  else
    echo "skipped (already applied or conflicts): $name"
  fi
done
