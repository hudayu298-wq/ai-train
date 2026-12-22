# 按任务定位代码

更新：2026-12-14。单动作记录接口已拆分到训练模块。本轮完成装配/测试基础拆分和营养模块试点，其余模块逐步迁移；本表同时列出当前路径，不把目标目录当已完成。

| 任务 | 当前代码入口 | 必要阅读与测试 |
|---|---|---|
| 客户端版本与发布 | `scripts/build_private_apk.py`、`scripts/release_private_web.py`、`scripts/send_private_web.py` | [客户端发布](CLIENT_RELEASE.md)、ANDROID_SIGNING、`tests/test_client_release.py` |
| 系统联调与隔离验收 | `backend/tests/acceptance/`、`scripts/check_cloud_web.py`、`scripts/run_postgres_acceptance.py` | [Cloud](CODEX_CLOUD.md)、[PG 验收](POSTGRES_ACCEPTANCE.md)、`tests/test_cloud_web.py`、`tests/test_postgres_tools.py` |
| 手机/Codex Cloud环境 | `scripts/cloud_workspace.py` | CODEX_CLOUD；`tests/test_cloud_workspace.py`；真实密钥和生产库不进入环境快照 |
| 饮食、营养目标、校准 | `backend/modules/nutrition/` | 模块AGENTS；PRD的FOOD需求；`backend/tests/nutrition/`；涉及撤权再读PRIVACY_LIFECYCLE |
| 启动、应用装配 | `backend/app.py` → `bootstrap.py`；`runtime.py` | DEVELOPMENT_HANDOFF；`backend/test_module_boundaries.py`；`tests/test_deployment.py` |
| 计划生成/编辑/启用 | `backend/legacy_api.py`、`plan_generation.py`、`training_program.py`、`periodization.py` | STRENGTH_PROFILE、TRAINING_PROGRAMS、EXECUTABLE_CYCLES；`test_plan_generation.py`、`test_training_program.py`、`test_periodization.py` |
| 近 12 周动作复盘、私教追问与知识卡 | `backend/services/training_dialogue.py`、`backend/modules/training/decisions.py`、`backend/memory.py`、`backend/services/knowledge_store.py`、`mobile/lib/training_decisions.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/test_decisions.py`、`mobile/test/training_decisions_test.dart` |
| 训练替代动作、训练日饮食与私教评测 | `backend/modules/training/coach_support.py`、`backend/services/evaluation.py`、`mobile/lib/coach_resources.dart`、`mobile/lib/user_plan_editor.dart` | [训练执行](TRAINING_EXECUTION.md)、[营养规则](NUTRITION_RULES.md)、`backend/tests/training/test_coach_support.py`、`mobile/test/coach_resources_test.dart` |
| 自适应下周目标与调整效果 | `backend/modules/training/adaptive.py`、`backend/periodization.py`、`mobile/lib/adaptive_week.dart` | [可执行周期](EXECUTABLE_CYCLES.md)、`backend/tests/training/test_adaptive.py`、`mobile/test/adaptive_week_test.dart` |
| 建议采纳反馈、表达偏好、28 天训练对照与进阶门槛 | `backend/modules/training/personal.py`、`mobile/lib/personal_guidance.dart`、`mobile/lib/coach_guidance.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/test_personal.py`、`mobile/test/personal_guidance_test.dart` |
| 私教首页摘要、对话重试与训练日图表 | `backend/modules/training/guidance.py`、`mobile/lib/coach_chat.dart`、`mobile/lib/coach_guidance.dart`、`mobile/lib/training_day_chart.dart`、`mobile/lib/training_reports.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/test_guidance.py`、`mobile/test/coach_experience_test.dart`、`mobile/test/coach_chat_test.dart` |
| 今日安排、练后回访、间隔异常、定期复盘与目标跟进 | `backend/modules/training/followups.py`、`mobile/lib/coach_guidance.dart`、`mobile/lib/training_reports.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/test_followups.py`、`mobile/test/followups_test.dart` |
| 私教主动提醒、恢复核对和周期调整预览 | `backend/modules/training/guidance.py`、`backend/periodization.py`、`mobile/lib/coach_guidance.dart`、`mobile/lib/coach_chat.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/test_guidance.py`、`mobile/test/coach_guidance_test.dart` |
| 训练日历、执行率、调期和提醒导入 | `backend/modules/training/schedule.py`、`backend/periodization.py`、`mobile/lib/training_calendar.dart`、`mobile/lib/reminders/reminder_page.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/test_calendar.py`、`mobile/test/training_calendar_test.dart`、`mobile/test/workout_log_test.dart`、`mobile/test/reminders_test.dart` |
| 开练自查、近期负荷与单次减量 | `backend/modules/training/load.py`、`backend/workouts.py`、`mobile/lib/training_load.dart`、`mobile/lib/workout_log.dart` | [训练执行](TRAINING_EXECUTION.md)、[身体状态评估](RECOVERY_ASSESSMENT.md)、`backend/tests/training/test_session_load.py`、`mobile/test/training_load_test.dart`、`mobile/test/workout_log_test.dart` |
| 训练周月报、累计档案及规则复盘 | `backend/modules/training/reports.py`、`backend/workouts.py`、`backend/training_trends.py`、`mobile/lib/training_reports.dart`、`mobile/lib/workout_log.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/test_reports.py`、`mobile/test/training_reports_test.dart` |
| 跨周期表现与阶段目标 | `backend/modules/training/performance.py`、`goals.py`、`backend/training_trends.py`、`mobile/lib/stage_goals.dart`、`mobile/lib/training_tools_page.dart` | [训练执行](TRAINING_EXECUTION.md)、[私教记忆](MEMORY_SYSTEM_DESIGN.md)、`backend/tests/training/test_performance.py`、`mobile/test/stage_goals_test.dart` |
| 动作趋势与训练后调整 | `backend/training_trends.py`、`backend/progression.py`、`mobile/lib/exercise_trends.dart`、`mobile/lib/progression_panel.dart`、`mobile/lib/workout_history.dart` | [训练执行](TRAINING_EXECUTION.md)、`backend/tests/training/`、`mobile/test/progression_panel_test.dart`、`mobile/test/workout_history_test.dart` |
| 训练、复盘、进阶 | `backend/modules/training/api.py`、`mobile/lib/workout_log.dart`, `mobile/lib/offline_training.dart`、`mobile/lib/auth/session.dart`、`workouts.py`、`progression.py`、`training_trends.py`、`progression_settings.py` | TRAINING_EXECUTION；`test_workout_execution.py`、`test_training_extensions.py`, `mobile/test/offline_training_test.dart`；跨计划操作读上行 |
| 画像、力量与RM | `coach.py`、`strength_profile.py`、`legacy_api.py` | STRENGTH_PROFILE；`test_strength_profile.py`；相关引导/画像测试仍在`test_app.py` |
| 对话、路由、工具执行 | `agent.py`、`services/agent_harness.py`、`agent_routing.py`、`legacy_api.coach_context` | AGENT_ROUTING；`test_agent_health.py`、`test_agent_routing.py` |
| 教练记忆 | `backend/memory.py`、`memory_worker.py`、`scripts/check_memory_recall.py`、`mobile/lib/coach_memory.dart` | [记忆系统](MEMORY_SYSTEM_DESIGN.md)；`backend/tests/memory/`；授权变更见 PRIVACY_LIFECYCLE |
| 登录、账号、会话 | `auth.py`、`database.py` | LOGIN_SETUP；`test_auth.py` |
| 动作/食品库、译文、外部食品 | `library.py`、`catalog_content.py`、`external_foods.py`、`exercise_*.py` | EXERCISE_SELECTION、EXERCISE_CATALOG_IMPORT；`test_external_exercises.py`、`test_exercise_selection.py`、`test_training_extensions.py` |
| 健康、活动度 | `health_data.py`、`mobility.py` | ANATOMY_MOBILITY、PRIVACY_LIFECYCLE；`test_mobility.py`、`test_agent_health.py` |
| 身体状态、恢复趋势与设备导入 | `backend/modules/recovery/`、`health_data.py`、`mobile/lib/recovery_assessment.dart` | [身体状态评估](RECOVERY_ASSESSMENT.md)、PRIVACY_LIFECYCLE；`backend/tests/recovery/` 与 Flutter 健康布局 |
| 知识、论文、检索与评测 | `knowledge.py`、`research.py`、`services/knowledge_*`、`services/entity_mentions.py`、`retrieval_*` | KNOWLEDGE_RETRIEVAL_EVALUATION；`test_knowledge.py`、`test_retrieval_pipeline.py`、`test_retrieval_benchmark.py` |
| 隐私、缓存、数据库 | `services/privacy.py`、`cache.py`、`database.py`、`migrations/` | PRIVACY_LIFECYCLE、REDIS_CACHE、POSTGRES_ACCEPTANCE；对应专项测试 |
| 本地计次、知识对照、人工建议反馈 | `mobile/lib/live/coaching_engine.dart`、`knowledge_comparison.dart`、`review_feedback.dart`、`backend/modules/online_coaching/api.py` | LIVE_EVALUATION、KNOWLEDGE_RETRIEVAL_EVALUATION、ONLINE_COACHING；`mobile/test/stage_four_test.dart`、`coaching_engine_test.dart`、`backend/tests/online_coaching/` |
| 上传、动作视觉 | `legacy_api.py`、`movement_analysis.py` | LIVE_EVALUATION；`test_app.py`媒体测试；Flutter `live/` |
| 线上私教入驻、接单、资料授权、双向聊天、人工建议 | `backend/modules/online_coaching/`、`mobile/lib/online_coaching_page.dart`、`online_coaching_chat.dart` | 模块AGENTS、[线上私教](ONLINE_COACHING.md)、PRIVACY_LIFECYCLE；`backend/tests/online_coaching/`、`mobile/test/online_coaching_test.dart` |
| 手机UI | `mobile/lib/`，本轮未重排 | 按业务页面定位；TRAINING_EXECUTION、UI_REDESIGN；Flutter对应测试 |

## 依赖方向

- HTTP路由、Agent工具、worker调用业务用例；模块业务不导入ASGI入口。
- 营养公开入口：`NutritionService`、`schemas`、确定性`rules`及校准`guidance`。API只转换请求并委托，不包含营养计算。
- 混合餐核对及整餐预览见 `mobile/lib/meal_review.dart`，校准窗口见 `mobile/lib/nutrition_coverage.dart`。Android 前台体重导入由 `health_data_page.dart` 和 `HealthConnectReader.kt` 负责。
- 暂保留`services/nutrition.py`、`nutrition_guidance.py`旧导入兼容层，避免其他领域同轮大改；新代码使用模块路径。
- 当前仍是一进程一数据库配置；`create_app()`不是多租户数据库工厂。`runtime.initialize()`负责显式初始化，生产不自动建表。
- 后续顺序：计划 → 训练 → 对话 → 知识/媒体；每轮同时迁移用例、测试、文档，保留原API与数据身份。

## 测试定位

共享集成测试环境、owner fixture及合成工厂：`backend/tests/support.py`。营养集成测试由`backend/tests/conftest.py`加载fixture。隔离校验仍在`backend/test_support.py`，在导入应用前执行。

测试必须显式设置`APP_ENV=test`和空`DATABASE_URL`；PG仅通过专用临时集群脚本。命令见DEVELOPMENT_HANDOFF；不把普通BM25/模型替身测试用于知识发布。
