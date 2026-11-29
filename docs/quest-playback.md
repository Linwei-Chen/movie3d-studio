# 在 Quest / 头显中观看

输出文件是标准 **SBS（Side-by-Side）** 3D：左半屏幕给左眼、右半给右眼。
所有播放器都需要手动选择"SBS/左右"模式（不会自动识别，除非文件名带 `3DSBS` 等标记）。

## 方式一：SkyBox（通过 SMB / WebDAV / DLNA）

1. `movie3d 电影.mkv` 生成 `电影_3D_SBS.mp4`
2. 把文件放到 Mac 的共享目录（系统设置 → 通用 → 共享 → 文件共享），或用 WebDAV/DLNA 服务
3. SkyBox → 网络 → 打开该文件
4. 播放界面 → 设置 → **3D 模式 → Side-by-Side（左右）**

## 方式二：Quest 浏览器 + 本地 HTTP 服务

适合"不落盘、直接播"或边转边播：

```bash
movie3d-stream 电影.mkv        # 会自动起 8090 端口服务并做 USB 映射
```

浏览器访问根地址 `http://localhost:8090/`（USB）或 `http://<Mac-IP>:8090/`（局域网），
页面会列出所有片子，点选即可（转换中的自动走实时流）。
然后：全屏页面 → 全屏视频 → 底部"屏幕"图标 → **Display Mode → 3D Side-by-Side**。

## USB 直连（推荐）

Quest 通过 USB 连接 Mac 后，用 `adb reverse` 把 Mac 端口映射到头显的 `localhost`，
绕开 Wi-Fi 带宽/隔离问题和 HTTPS 证书问题：

```bash
adb devices                              # 需在头显中允许 USB 调试
adb reverse tcp:8090 tcp:8090            # 设备 localhost:8090 → Mac localhost:8090
```

- `movie3d-stream` 检测到已连接设备时会自动执行这一步
- USB 断开后映射失效，重插后重跑命令即可

## 常见问题

| 现象 | 原因/处理 |
|---|---|
| 没有 3D 感 | 播放器仍在 2D 模式，手动切 SBS |
| 边缘有锯齿/鬼影 | 提高 `--depth-model` 等级（Any_V2_B），或降低 `-d` |
| 越看越晕 | 降低 `-d`（如 1.5），或调 `-c` 让屏幕平面更远 |
| 边转边播卡顿 | 转换速度不足（片源 fps 高或机器负载高）；暂停等缓冲，或先整片转完 |
| 播放到某处停住 | 实时流到达当前已转换部分；等待后重开，或改用完整文件地址 |
