"""Compatibility import; implementation belongs to modules.nutrition.guidance."""
import sys
try:
    from .modules.nutrition import guidance as implementation
except ImportError:
    from modules.nutrition import guidance as implementation
sys.modules[__name__] = implementation
