"""HTTP assembly. Business use cases must not import this module."""
import os
from fastapi import FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from sqlalchemy.exc import IntegrityError
try:
    from . import runtime
except ImportError:
    import runtime


def create_app():
    runtime.initialize()
    try:
        from . import legacy_api as api
        from .modules.nutrition.api import router as nutrition_router
        from .modules.training.api import router as training_router
        from .modules.recovery.api import router as recovery_router
        from .modules.online_coaching.api import router as online_coaching_router
    except ImportError:
        import legacy_api as api
        from modules.nutrition.api import router as nutrition_router
        from modules.training.api import router as training_router
        from modules.recovery.api import router as recovery_router
        from modules.online_coaching.api import router as online_coaching_router

    production = os.environ.get('APP_ENV') == 'production'
    app = FastAPI(title='练伴 API', version='0.5.1',
                  docs_url=None if production else '/docs',
                  redoc_url=None if production else '/redoc',
                  openapi_url=None if production else '/openapi.json')
    api.auth.install_middleware(app, runtime.DB)

    @app.exception_handler(RequestValidationError)
    async def validation_error(request, exc):
        return JSONResponse(status_code=422, content={
            'detail': '输入不符合要求，请检查字段和数值范围',
            'fields': [list(e['loc']) for e in exc.errors()]})

    @app.exception_handler(IntegrityError)
    async def conflict_error(request, exc):
        return JSONResponse(status_code=409, content={'detail': '记录冲突，请刷新后重试'})

    app.add_middleware(CORSMiddleware,
                       allow_origin_regex=r'https?://(localhost|127\.0\.0\.1)(:\d+)?',
                       allow_methods=['GET', 'POST', 'PUT', 'PATCH', 'DELETE'],
                       allow_headers=['Content-Type', 'Authorization'])
    connection = runtime.connection
    app.include_router(api.auth.router(runtime.DB, runtime.DATA))
    app.include_router(api.library.router(connection))
    app.include_router(api.strength_profile.router(connection))
    app.include_router(api.router)
    app.include_router(training_router(connection, api.require_weighted))
    app.include_router(nutrition_router(api.nutrition))
    app.include_router(api.health_data.router(connection))
    app.include_router(recovery_router(connection))
    app.include_router(online_coaching_router(connection, runtime.DATA))
    app.include_router(api.mobility.router(connection))
    app.include_router(api.coach.router(connection, api.Profile, api.coach_context))
    app.include_router(api.memory.router(connection, api.coach.facts, api.coach.LABELS,
        lambda db, field, value: api.coach.edit_memory_fact(db, field, value, api.Profile),
        lambda db, field: api.coach.forget_fact(db, field, api.Profile), api.nutrition_today))
    app.include_router(api.reminders.router(connection, api.Profile))
    app.include_router(api.workouts.router(connection, api.require_weighted, api.coach_context))
    app.include_router(api.progression.router(connection, api.get_profile, api.get_rm, api.assess_plan))
    app.include_router(api.periodization.router(connection, api.get_profile, api.get_rm, api.assess_plan))
    app.include_router(api.agent.router(api.agent_service))
    app.include_router(api.research.router(connection))
    app.include_router(api.knowledge.router(connection))
    app.include_router(api.progression_settings.router(connection))
    app.include_router(api.training_trends.router(connection))
    app.include_router(api.catalog_content.router(connection))
    app.include_router(api.external_foods.router(connection))
    app.mount('/assets', StaticFiles(directory=runtime.ROOT / 'backend/assets'), name='assets')
    flutter_web = runtime.ROOT / 'mobile/build/web'
    if flutter_web.exists():
        app.mount('/app', StaticFiles(directory=flutter_web, html=True), name='flutter')

    @app.get('/', include_in_schema=False)
    def index():
        if flutter_web.exists():
            return RedirectResponse('/app/')
        return HTMLResponse('<!doctype html><meta charset="utf-8"><title>练伴</title>'
                            '<h1>练伴</h1><p>后端已运行，请使用安卓 App 登录。浏览器端需先构建 Flutter Web。</p>')

    return app
