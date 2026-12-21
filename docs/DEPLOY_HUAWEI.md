# 华为云后端部署（Ubuntu 24.04）

## 手机手动发布后端

1. 核对 [main 最新提交](https://github.com/hudayu298-wq/ai-train/commits/main/) 和测试结果，复制完整 SHA 的前 12 个小写字符。
2. 仓库所有者打开 [新建 Release](https://github.com/hudayu298-wq/ai-train/releases/new)，目标选 main，新建标签。只预检用 `liftlab-check-<12位SHA>-<年月日时分>`，正式更新用 `liftlab-deploy-<12位SHA>-<年月日时分>`。例如 `liftlab-check-6602513f9ef6-202612212210` 只说明格式。末尾为 8 至 14 位数字，每次换新值。
3. 标题完整复制标签。确认无误后发布。仓库公开，不写敏感信息，不附文件。草稿不触发，预发布标记也不会阻止 deploy。请勿通过编辑旧 Release 重试。
4. 服务器约每 3 分钟检查最近 30 条公开 Release，要求发布未满 30 分钟、作者 ID 匹配、标题与标签相同、未在发布后编辑，且标签指向当前 main。多个请求以符合格式的最高 Release ID 为先。每个请求只尝试一次。GitHub 页面只表明请求已发布，服务器不回写 GitHub。
5. 运维在服务器执行 `journalctl -u liftlab-release.service -n 40 --no-pager` 和 `readlink -f /opt/liftlab/current`。成功回执位于 `/var/lib/liftlab-release/<Release数字ID>`，空文件只表示已接收。网络失败或校验拒绝时检查日志，再用新标签重试。

服务只出站读取 GitHub 公共 API 和源码，不保存 GitHub 写入凭据。服务端脚本按提交文件树逐个验证包内文件，核对受保护输入和离线依赖。check 不切换服务。deploy 备份后调用原安装器，保留 Web 并检查私有 HTTPS。失败时尝试恢复旧代码与定时器，不自动覆盖数据库。不会重建 APK 或激活知识。定期检查磁盘空间，剩余不足 3 GiB 会拒绝发布。

服务器使用 `/usr/local/lib/liftlab-release/` 下的管理员审核副本、wheels 和 pins.json，不随仓库更新自行替换。修改安装器、Linux 部署文件、锁文件、Alembic 配置、迁移或备份脚本时先人工审核并走常规部署，随后按已验收 RELEASE.json 的 files 用 scripts/liftlab_release.py 中的 pinned 函数生成新基线。服务和定时器模板在 ops/。暂停新检查用 `systemctl disable --now liftlab-release.timer`，不打断已在运行的安装。恢复用 `systemctl enable --now liftlab-release.timer`。管理员可用 `python3 -I /usr/local/lib/liftlab-release/liftlab_release.py --check` 单独预检 main。

## 账号版本说明

本项目已增加 PostgreSQL、多用户鉴权与微信 OAuth；当前账号版本的配置、安装前置条件和验收以 [登录配置](LOGIN_SETUP.md) 为准。下方 SQLite 路径与迁移内容保留供旧版本备份恢复参考，不代表账号版本仍使用 SQLite。

## 初始部署与历史版本范围

部署方式为 Python 虚拟环境 + Uvicorn + systemd，数据库继续使用现有 SQLite，适合个人开发测试。
这不是多租户版本；当前业务接口没有登录和用户隔离。安装器默认仅监听 `127.0.0.1:8000`。
本文提供部署步骤；实际是否部署成功，以服务器上的服务状态和数据库校验结果为准。

| 内容 | 服务器位置 |
|---|---|
| 当前代码与独立 Python 环境 | `/opt/liftlab/current` |
| 历史代码版本 | `/opt/liftlab/releases/` |
| 持久数据库 | `/var/lib/liftlab/fitness.db` |
| 上传文件 | `/var/lib/liftlab/uploads/` |
| 模型配置 | `/etc/liftlab/liftlab.env`，仅 root 可读 |
| 每日备份 | `/var/backups/liftlab/`，最近 7 份 |

代码更新使用新版本目录，不覆盖数据库目录。新部署自动初始化食物库、动作库和其他系统数据。
本机个人记录不是代码包的一部分；需要迁移时先对本机 SQLite 做一致性备份，再单独迁移。

## 连接服务器

提供公网 IP、SSH 用户名和端口。密码通过本机交互输入，私钥保留在本机。
使用本机密钥示例：

```powershell
ssh -i C:\path\to\server.pem -p 22 root@SERVER_IP
```

第一次连接会核验主机密钥。遇到已知主机密钥不一致应先核实，不关闭校验。
如果连接在 `kex_exchange_identification` 阶段被关闭，此时尚未验证登录密码；先使用华为云控制台远程登录检查 SSH 服务和服务器访问限制。

## 打包与安装

在项目根目录执行：

```powershell
.venv\Scripts\python.exe scripts\package_backend.py
```

生成 `.tools/deployments/latest/package.json` 和带校验和的版本压缩包。
包中包含后端源代码、模型提示词、食物/动作种子、示例图片和 Linux 服务文件。
包中不含 `.env`、本机 SQLite、上传记录、GitHub 凭据、手机 SDK 或构建缓存。

通过 SSH 创建仅本人可读的临时目录，并用 SCP 上传压缩包；核对服务器端 `sha256sum` 与 `package.json` 的 `sha256` 一致。
解压到新的临时目录，然后以 root 执行：

```bash
apt-get update
apt-get install -y python3 python3-venv ca-certificates
bash /PATH/TO/EXTRACTED/deploy/linux/install.sh /PATH/TO/EXTRACTED RELEASE_ID
```

`RELEASE_ID` 使用 `package.json` 中的 `release` 值。重复部署须新建版本包；已有版本目录不会覆盖。
安装器使用锁定依赖；新版本健康检查失败会尝试切回旧代码版本，数据库保留部署前备份，不自动覆盖业务数据。
备份包含一致性 SQLite 快照及上传文件；每日北京时间 03:30 左右执行，部署成功后也立即备份。
备份与数据在同一台服务器上，不能代替异地备份；正式使用时应另配私有对象存储备份。

## 验证和临时访问

```bash
systemctl status liftlab --no-pager
systemctl list-timers liftlab-backup.timer --no-pager
curl --fail http://127.0.0.1:8000/api/health
curl --fail 'http://127.0.0.1:8000/api/catalog?extended=true'
journalctl -u liftlab -n 80 --no-pager
```

从电脑建立 SSH 隧道，使用不与本机开发服务冲突的端口：

```powershell
ssh -N -L 127.0.0.1:18000:127.0.0.1:8000 root@SERVER_IP
```

之后电脑访问 `http://127.0.0.1:18000/docs`。关闭这条连接即关闭临时隧道。
当前手机 APK 仍指向原有地址，服务器部署不会自动改变已安装 APK 的接口地址。
手机脱离电脑使用需要配置 HTTPS、访问控制以及 App 的线上接口地址。

## AI 与数据库维护

在服务器用 `sudoedit /etc/liftlab/liftlab.env` 填入所选服务的 `AI_API_KEY`、`AI_BASE_URL` 和 `AI_MODEL`；视觉模型按需填写 `VISION_*`。
保存后运行 `systemctl restart liftlab`。密钥不提交 Git，也不放入 App 或截图。
模型未配置时普通记录、资料库等接口仍可使用，AI 生成接口返回明确的未配置提示。

手动备份：

```bash
systemctl start liftlab-backup.service
journalctl -u liftlab-backup -n 20 --no-pager
```

恢复备份时先停止服务、保留现有数据库和上传目录，在独立目录验证备份完整性，再替换业务数据并恢复属主权限。
不要直接覆盖运行中的 SQLite，也不要将数据库端口或无鉴权业务接口开放到公网。
