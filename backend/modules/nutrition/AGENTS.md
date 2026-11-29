# 饮食与营养模块

先读本文件，再只读本次修改相关代码；需求见`docs/PRD.md`的FOOD条目，科学依据与产品参数见`docs/NUTRITION_RULES.md`。

## 职责与入口

- `schemas.py`：饮食和日记请求；供HTTP和Agent确认共用。
- `service.py`：当天饮食增删、汇总和日记用例；依赖注入的connection与日期函数，不导入应用入口。
- `rules.py`：食物库确定性计算、目标与依据、实际饮食幂等及完整性失效；保留现有owner事务，不重复实现存储层。
- `guidance.py`：目标设置、14日资格评估、待确认校准与确认事务。
- `api.py`：保留`/api/meals`、`/api/nutrition/*`和`/api/nutrition-guidance/*`接口。

## 不能改变的规则

- 仅记录当天；历史记录留供合法授权趋势分析。缺失日记不等于没进食。
- 营养由已确认食物和份量确定性计算；照片与AI不能直接写正式营养值。
- 记录按request_id幂等；删除留下隐私墓碑，重复请求不得复活已删除来源。
- 食品更改不重算旧餐食快照；设备热量不叠加目标。
- 校准保留资格、授权、证据签名、有效期与用户确认；健康保存和AI授权互不替代。
- 删除、撤权与并发语义涉及`services/privacy.py`，修改时读PRIVACY_LIFECYCLE并运行隐私专项。

## 验证

在项目根目录的独立测试进程设置`APP_ENV=test`、`DATABASE_URL=''`、`KNOWLEDGE_RETRIEVAL_MODE=bm25`：

```powershell
.\.venv\Scripts\python.exe -m pytest backend/tests/nutrition -q --tb=short
```

涉及Agent确认/来源删除时加`backend/test_agent_health.py`、`backend/test_privacy_lifecycle.py`和`backend/test_context_consent_audit.py`。测试共用`backend/tests/support.py`，不导入`test_app.py`。日期可注入`NutritionService`，不得依赖测试运行当天。

旧导入兼容层保留于`backend/services/nutrition.py`及`backend/nutrition_guidance.py`；实现只在本模块维护。新增源码及嵌套提示词必须继续纳入runtime_fingerprint，不复用旧发布成绩。
