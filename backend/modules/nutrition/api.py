"""HTTP adapters; confirmation and calculations live in nutrition use cases."""
from fastapi import APIRouter

from . import guidance
from .schemas import Meal, NutritionDiary


def router(service):
    api = APIRouter(tags=['nutrition'])

    @api.post('/api/meals')
    def add_meal(meal: Meal):
        return service.add_meal(meal)

    @api.get('/api/meals')
    def get_meals():
        return service.meals()

    @api.get('/api/nutrition/today')
    def nutrition_summary():
        return service.summary()

    @api.put('/api/nutrition/diary')
    def save_nutrition_diary(body: NutritionDiary):
        return service.save_diary(body)

    @api.delete('/api/meals/{record_id}')
    def delete_meal(record_id: str):
        return service.delete_meal(record_id)

    api.include_router(guidance.router(service.connection))
    return api
