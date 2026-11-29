# nunif/iw3 本地补丁

生成基准：见 `nunif_commit.txt`（`git -C ~/tools/nunif rev-parse --short HEAD`）。

| 补丁 | 作用 |
|---|---|
| 01-fragmented-mp4.patch | MP4 使用 `+frag_keyframe+empty_moov+default_base_moof`，可在写入过程中被播放 |
| 02-inplace-write.patch | 直接写目标文件，不再写 `_tmp_` 后改名（配合上一个实现"边转边播"） |
| 03-no-tls.patch | 设置环境变量 `IW3_NO_TLS=1` 时关闭 HTTPS（供 localhost + adb reverse 使用） |

应用：

```bash
./apply.sh                 # 幂等，可重复执行
VIDEO3D_NUNIF=/path/to/nunif ./apply.sh
```

升级 nunif 后补丁可能冲突：重新 `diff` 生成，或 `git -C $NUNIF checkout .` 后重打。
