"""Nutrition request contracts, shared by HTTP and Agent confirmation."""
from datetime import date
from typing import Literal
from pydantic import BaseModel, Field


class Meal(BaseModel):
    food_id: str
    grams: float = Field(gt=0, le=3000)
    meal_type: Literal['breakfast', 'lunch', 'dinner', 'snack'] = 'breakfast'
    day: date | None = None
    portion_source: Literal['unknown', 'weighed', 'estimated', 'label', 'ai_confirmed'] = 'unknown'
    portion_confirmed: bool = True
    notes: str = Field(default='', max_length=500)
    request_id: str | None = Field(default=None, min_length=8, max_length=80, pattern=r'^[a-zA-Z0-9_-]+$')



class NutritionDiary(BaseModel):
    status: Literal['unknown', 'partial', 'complete']
    notes: str = Field(default='', max_length=500)
