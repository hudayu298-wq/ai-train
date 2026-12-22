# 练伴客户端 0.5.2+9 发布交接

第七、八阶段交付代码基线为 `main` 的 `f45c086`。请先查看[发布与验收待办](OPEN_ITEMS.md)。第七阶段 ZIP 早于本次代码，需从目标提交重新打包。Web 和 Android 分开交付。GitHub 后端 Release 不会替换 Web，不能用该通道发布客户端。

## Windows 原签名电脑

以下命令从 D:\ai-train 根目录执行。先确认当前代码包含第七、八阶段改动，且原签名、Flutter SDK、Android SDK、JDK 17 和 Python 环境可用。保留原来的 mobile/android/key.properties，不新建证书。

```powershell
.\.venv\Scripts\python.exe scripts\build_private_apk.py
```

脚本锁定已记录的依赖、私有 HTTPS 接口和计次规则源码指纹，仅构建 arm64 release。通过 apksigner 和已备案证书比对，核对名称、包名、版本、体重权限、目标 API 及 SHA-256 后保存至 .tools/apks。不会自动安装、卸载或上传。签名不匹配或版本冲突应停止核实。

## 私有 Web

用 Flutter release 构建，部署在 /app/ 下。默认 Web API 使用当前页面的协议、主机及端口，资源和 API 均从域名根路径取用。不要用开发机回环地址覆盖 API_BASE。重新构建示例（Linux，仓库根目录）：

```bash
(cd mobile && ../.tools/codex-cloud/flutter/bin/flutter build web --release --base-href /app/ --no-web-resources-cdn --no-pub --dart-define=LIVE_ENGINE_SHA=$(sha256sum lib/live/coaching_engine.dart | cut -d' ' -f1))
.tools/codex-cloud/venv/bin/python scripts/check_cloud_web.py
python3 -c "from pathlib import Path; from scripts.release_private_web import pack; print(pack(Path('mobile/build/web'), Path('.tools/web.zip')))"
```

用原运维电脑、已核对的 SSH 主机密钥和既有 SSH 权限执行。下载包内的 send_private_web.py 与 release_private_web.py 须放在一起。先核对压缩包摘要并执行不切换服务的预检。确认当前发布目录与运维回执一致、备份可用、磁盘空间足够、没有并行人工发布，再使用 --apply。示例见交付包 README。

服务器使用和后端发布器相同的锁，只允许已记录的后端发布目录 20261221T135703846005Z-6602513f9ef6。活动目录不符时停止，重新核实主机和版本。脚本通过 Tailscale 私有 HTTPS 检查健康、匿名资料拒绝访问及 Web 关键文件。以 Linux 目录原子交换替换 Web，校验失败自动换回，成功后保留上版目录。服务进程、数据库、私有网络、下载页 APK 和后端代码均不修改。预检会上传压缩包并留下暂存副本。记录命令输出的目录、版本、时间、哈希供回滚和清理时核对。

## 现场验收

- 使用测试账号打开私有 /app/，刷新后核对 version.json 为 0.5.2+9，确认未向用户设备的 localhost 发出业务请求。
- 登录、记录训练、重复提交、检查日历和周报、退出并再次登录。检查离线恢复和跨账号隔离。
- 核对混合餐预览与保存后的营养值、知识对照、教练与学员两个账号的建议反馈与撤权。
- Android 14+ 真机检查体重单独授权、拒绝、撤权、重复导入。相机和耳机需单独验证计次、遮挡、切后台与音频延迟。
