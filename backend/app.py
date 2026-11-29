"""Stable ASGI entry point: uvicorn backend.app:app (or app:app)."""
try:
    from .bootstrap import create_app
except ImportError:
    from bootstrap import create_app

app = create_app()


def __getattr__(name):
    """Temporary compatibility for scripts; new code uses module APIs."""
    try:
        from . import legacy_api
    except ImportError:
        import legacy_api
    return getattr(legacy_api, name)
