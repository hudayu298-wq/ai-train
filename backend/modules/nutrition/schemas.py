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



class MealIngredient(BaseModel):
    model_config = {'extra': 'forbid'}
    food_id: str = Field(min_length=1, max_length=200)
    grams: float = Field(gt=0, le=3000, allow_inf_nan=False)
    portion_source: Literal['unknown', 'weighed', 'estimated', 'label']


class Recipe(BaseModel):
    model_config = {'extra': 'forbid', 'str_strip_whitespace': True}
    name: str = Field(min_length=1, max_length=60)
    cooked_grams: float | None = Field(default=None, gt=0, le=60000, allow_inf_nan=False)
    unit: Literal['份', '碗', '杯', '勺', '个']
    items: list[MealIngredient] = Field(min_length=1, max_length=20)
    request_id: str = Field(pattern=r'^[0-9a-f]{32}$')


class PackageLabel(BaseModel):
    model_config = {'extra': 'forbid', 'str_strip_whitespace': True, 'allow_inf_nan': False}
    name: str = Field(min_length=1, max_length=100)
    energy: float = Field(ge=0)
    energy_unit: Literal['kJ', 'kcal']
    protein: float = Field(ge=0, le=100)
    fat: float = Field(ge=0, le=100)
    carbs: float = Field(ge=0, le=100)
    confirmed_per_100g: Literal[True]


class MixedMeal(BaseModel):
    model_config = {'extra': 'forbid'}
    day: date
    meal_type: Literal['breakfast', 'lunch', 'dinner', 'snack']
    request_id: str = Field(min_length=8, max_length=60, pattern=r'^[a-zA-Z0-9_-]+$')
    confirmed: Literal[True]
    items: list[MealIngredient] = Field(min_length=1, max_length=20)


class NutritionDiary(BaseModel):
    status: Literal['unknown', 'partial', 'complete']
    notes: str = Field(default='', max_length=500)


class MealPreview(BaseModel):
    """Read-only preview. The server resolves every food and nutrient."""
    model_config = {'extra': 'forbid'}
    day: date
    items: list[MealIngredient] = Field(min_length=1, max_length=20)
