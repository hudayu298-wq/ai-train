# 手机与 Codex Cloud 开发

选择已保存的 `ai-train` 开发环境，默认使用 GitHub 的 `main`。本地与云端均按[接手指南](../AGENTS.md)同步远端，从最新提交的[待办](OPEN_ITEMS.md)和[开发记录](DEV_STATUS.md)继续。每轮将本次代码和交接文档一并提交、推送并核对远端提交号，再切换任务。已有任务的未提交文件不会自动合并。

## 从手机交接后端发布

2026-12-21 的 Cloud 工作区无法直连生产 SSH，也没有本机部署密钥。遇到此情况，记录目标分支、完整提交 SHA、测试结果和失败阶段。不要把生产密钥放进开发环境，也不要为访问私有 HTTPS 开启 Funnel。

手机可通过 [GitHub Release 发布流程](DEPLOY_HUAWEI.md#手机手动发布后端) 提交请求。普通推送没有发布作用。安装器、依赖和迁移变更仍由授权本机核对。只有取得新发布目录和验收结果后才记录上线。

## 环境安装与日常命令

Linux x86_64，Python 3.12；在仓库根目录执行：

```bash
python3.12 scripts/cloud_workspace.py setup --flutter
python3.12 scripts/cloud_workspace.py test
python3.12 scripts/cloud_workspace.py seed-preview
python3.12 scripts/cloud_workspace.py serve
```

Flutter构建的完整可复制命令：

```bash
(cd mobile && ../.tools/codex-cloud/flutter/bin/flutter analyze --no-pub)
(cd mobile && ../.tools/codex-cloud/flutter/bin/flutter test --no-pub)
(cd mobile && ../.tools/codex-cloud/flutter/bin/flutter build web --release --base-href /app/ --no-pub)
```

安装脚本创建`.tools/codex-cloud/venv`，使用`backend/requirements.lock.txt`；Flutter固定3.47.7，下载官方Linux发布清单指定的归档并验证SHA。模型沿用`knowledge_models_manifest.json`的两个固定ONNX模型，约321MB；下载后验证哈希并实际运行embedding/reranker烟雾检查，不等于80问/46题质量评测通过。`--no-models`仅用于明确不验证神经功能的轻量安装。

Flutter先解压到独立暂存目录，完成后才切换为可用SDK。中断留下的不完整SDK会改名为`flutter-incomplete-*`保留诊断；再次运行setup会校验并复用完整归档，避免仅凭`bin/flutter`存在就误判安装完成。后台运行Flutter命令时设置`CI=true`并从`/dev/null`读取标准输入，避免CLI占用交互终端。

所有开发产物保存在忽略的`.tools/codex-cloud/`。普通测试固定BM25、规则路由、禁用Redis及外部模型凭据，不连接生产库。`check-models`独立验证真实本地CPU推理。所有命令均不复制本机`.env`；公开`.env.example`中的配置键显式清空，防止dotenv从偶然存在的.env补入生产配置。

预览默认监听`127.0.0.1:3000`，不占用Codex Cloud的8000等系统保留端口。手机访问需在环境设置配置所有者认证的HTTP Preview（如3000），核验该机器实际连接与端口空闲后，用`serve --host 0.0.0.0 --port 3000`启动，并验证health后使用环境返回的真实预览URL；云端localhost不能作为手机可访问链接。此设置不改变生产服务的loopback/Tailscale限制。

## 缺失本地文件的影响与替代

| 本地文件 | 影响 | 已提供的替代 |
|---|---|---|
| `.env` | 无真实文本/视觉模型、SMTP/微信身份 | 自动化测试使用替身；云端环境变量/个人保险库按需配置，默认不开启外部调用 |
| 用户数据库/上传文件 | 无真实账号、历史训练、健康与授权状态 | 独立SQLite、公共seed、合成测试；`seed-preview`生成明确标记的演示账号，不复制健康或聊天资料 |
| 检索模型 | 神经检索/本地语义路由不能运行 | 固定版本下载、SHA验证及CPU推理检查；普通业务仍可BM25验证 |
| Flutter SDK | 无法analyze/test/Web构建 | 安装固定官方Linux Flutter与锁定pub依赖 |
| Android SDK/JDK | 无法构建或运行Android原生App | 当前云端以Flutter测试/Web预览为主；Android另需JDK17、SDK/NDK及许可，本轮不冒充真机验收 |
| Android正式签名 | 无法生成可覆盖已安装App的正式包 | 正式签名继续留本机；云端代码拉回后沿用现有签名构建，不生成替代证书、不安装或清除手机数据 |

`seed-preview`只写独立开发目录，新建`cloud-demo@example.test`演示账号；随机密码保存在`preview-data/preview-login.json`（600权限，不打印、不提交），重复执行不改已有密码。合成预览与真实用户数据严格分开。

## 真实模型调用

在云端的个人保险库/环境变量中提供`AI_API_KEY`、`AI_BASE_URL`、`AI_MODEL`；视觉如需使用，另配`VISION_*`。不要把值写进仓库、聊天、安装脚本或截图。普通`serve`仍屏蔽这些值；确认要调用后执行：

```bash
python3.12 scripts/cloud_workspace.py serve --real-ai
```

此开关仅传递文本/视觉模型配置，不传递生产DATABASE_URL、邮件、微信或Redis凭据。专用决策模型、SMTP/微信、生产PG与Tailscale生产访问均需独立联调；不为方便测试开放生产端口或关闭TLS校验。

## 已有环境的发布

在设置→Codex云端→ai-train→编辑中设置安装脚本调用上述setup，启动技能使用本页命令，然后保存并发布。新任务使用已准备的环境；旧任务保留各自状态。发布结果、实际安装与失败记录见DEV_STATUS。签名、真实用户库和生产密钥不属于该环境快照。

## 跨模块和 Web 验收

- `python3.12 scripts/cloud_workspace.py test` 隔离运行 backend 和 tests，含训练日历与周报、体重导入与营养授权、人工建议与健康撤权的联调。快速复测可指定 `backend/tests/acceptance backend/tests/online_coaching tests/test_cloud_web.py tests/test_postgres_tools.py`。
- SQLite 跳过的并发场景用[独立 PostgreSQL 验收脚本](POSTGRES_ACCEPTANCE.md)的 concurrency 模式验证。
- Flutter 按上文构建 Web 后，在项目根目录运行 `.tools/codex-cloud/venv/bin/python scripts/check_cloud_web.py`。脚本在独立临时目录初始化 SQLite，仅绑定 127.0.0.1 自动分配的端口。检查健康接口、根路径跳转、/app/ 前缀、引导脚本和主脚本的文件内容及类型，以及未登录时私有接口的 401。退出时关闭服务。此检查不运行浏览器 JavaScript，也不验证生产反向代理。

## 训练数据一致性复测

在本轮 Web 构建后执行 `scripts/check_cloud_web.py`。脚本用一次性本机账号记录一组卧推，校验重复提交、首页摘要字段范围、训练日历、周报和月报明细、动作复盘、个人对照、练后回访与训练日饮食。反馈改选使用独立修订，查询替代动作不得改写计划。删除训练后核对各视图重算，过期操作应返回 409。退出后验证原会话不能再读取私有接口。脚本不使用生产账号，测试失败时不会输出令牌。

数据断言的反例测试在 `tests/test_cloud_web.py`，包括摘要携带多余字段、重复计数、漏日、动作不符、错误营养差额与遗漏跟进。生成新 Web 包和本机 HTTP 联调不等于部署。
