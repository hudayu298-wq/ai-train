"""Bounded catalog candidates for AI plan proposals."""

import re
from typing import Literal
from pydantic import BaseModel, ConfigDict, Field

try:
    from . import exercise_selection, periodization, strength_profile, training_program
except ImportError:
    import exercise_selection, periodization, strength_profile, training_program

MAX_ADDITIONAL = 32
_RANK = {'beginner': 0, 'intermediate': 1, 'advanced': 2}
_AVOID = re.compile(r'不做|不能|不要|不宜|禁止|避免|暂停|避开')
_AVOID_EQUIPMENT = re.compile(r'不使用|不用|不要用|不能用|避免使用|禁止使用')
_GENERIC_ALIASES = {'杠铃', '哑铃', '壶铃', '固定器械', '器械', '绳索', '史密斯机', '自重'}


class GenerationFilters(BaseModel):
    model_config = ConfigDict(extra='forbid', str_strip_whitespace=True)
    excluded_equipment: list[str] = Field(default_factory=list, max_length=100)
    excluded_regions: list[str] = Field(default_factory=list, max_length=100)
    max_difficulty: Literal['beginner', 'intermediate', 'advanced'] | None = None

    def allows(self, entry):
        equipment = {part.strip().casefold() for part in re.split(r'[/、,，+]', entry.get('equipment') or '')}
        if equipment.intersection(v.casefold() for v in self.excluded_equipment):
            return False
        regions = set(entry.get('body_regions') or [])
        if self.excluded_regions and (not regions or regions.intersection(self.excluded_regions)):
            return False
        return not self.max_difficulty or _RANK.get(entry.get('difficulty'), 3) <= _RANK[self.max_difficulty]


def candidates(entries, facts, painful, familiar=(), *, filters=None):
    core, extra = [], []
    familiar = set(familiar)
    clauses = [v.casefold() for v in re.split(r'[，。；,;\n]', ' '.join(
        facts.get(k) or '' for k in ('restrictions', 'movement_constraints'))) if _AVOID.search(v)]
    max_rank = _RANK.get(facts.get('experience'), 0)
    for entry in entries:
        key = entry['id']
        if (entry['type'] != 'weighted' or key in painful or (filters and not filters.allows(entry)) or
                not periodization.equipment_allowed(entry, facts)):
            continue
        equipment = {part.strip().casefold() for part in re.split(r'[/、,，+]', entry.get('equipment') or '')
                     if part.strip()}
        if any(_AVOID_EQUIPMENT.search(clause) and any(part in clause for part in equipment) for clause in clauses):
            continue
        names = [key, entry['name'], *(name for name in entry.get('aliases', [])
                 if name.strip().casefold() not in _GENERIC_ALIASES | equipment)]
        if any(name.casefold() in clause for name in names if len(name) >= 2 for clause in clauses):
            continue
        if key in strength_profile.PLAN_REGIONS and entry.get('source_kind') != 'external_catalog':
            core.append(entry)
        elif (exercise_selection.visible(entry) and training_program.exercise_family(entry)
              and entry.get('weight_basis') and
              (key in familiar or _RANK.get(entry.get('difficulty'), 3) <= max_rank)):
            extra.append(entry)
    extra.sort(key=lambda e: (e['id'] not in familiar, e.get('source_kind') != 'user', _RANK.get(e.get('difficulty'), 3), e['id']))
    return core + extra[:MAX_ADDITIONAL]
