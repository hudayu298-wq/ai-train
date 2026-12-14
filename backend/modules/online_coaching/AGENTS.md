# 线上私教与人工协作

模块入口 `api.router(connection, data)`；不导入HTTP装配或legacy_api。状态、资料授权、建议、聊天和视频下载只在本模块操作，不能赋予普通教练admin权限。

学员拥有coaching_order、coaching_review 和 coaching_message，教练拥有online_coach申请。跨owner访问必须经过双方身份、有效服务、教练审核/账号状态、分项scope检查，并锁定学员行；不得把普通owner context切换为任意目标账号。建议绑定隐私/资料/服务修订，不直接写训练事实或启用计划。

详见 `docs/ONLINE_COACHING.md`。测试复用 `backend/tests/support.py`，APP_ENV=test、DATABASE_URL为空、独立数据库；优先运行本目录测试和隐私生命周期回归。新增源码自动纳入递归runtime_fingerprint，历史评测不等于当前发布成绩。
