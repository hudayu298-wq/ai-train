"""Compatibility import; implementation belongs to modules.nutrition.rules."""
import sys
try:
    from ..modules.nutrition import rules as implementation
except ImportError:
    from modules.nutrition import rules as implementation
sys.modules[__name__] = implementation
