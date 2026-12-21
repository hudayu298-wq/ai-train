"""HTTP adapters; confirmation and calculations live in nutrition use cases."""
from fastapi import APIRouter, Response

from . import guidance, meal_photo
from .schemas import Meal, MixedMeal, NutritionDiary, Recipe, PackageLabel, MealPreview


def router(service):
    api = APIRouter(tags=['nutrition'])

    @api.post('/api/nutrition/labels')
    def save_label(body: PackageLabel):
        return service.save_label(body)

    @api.get('/api/nutrition/recipes')
    def recipes(response: Response):
        response.headers['Cache-Control'] = 'no-store'
        return service.recipes()

    @api.post('/api/nutrition/recipes')
    def save_recipe(body: Recipe):
        return service.save_recipe(body)

    @api.delete('/api/nutrition/recipes/{key}')
    def delete_recipe(key: str):
        return service.delete_recipe(key)

    @api.post('/api/meals')
    def add_meal(meal: Meal):
        return service.add_meal(meal)

    @api.post('/api/meals/batch')
    def add_mixed_meal(meal: MixedMeal):
        return service.add_mixed_meal(meal)

    @api.post('/api/nutrition/preview')
    def preview(body: MealPreview, response: Response):
        response.headers['Cache-Control'] = 'no-store'
        return service.preview(body)

    @api.get('/api/meals')
    def get_meals():
        return service.meals()

    @api.get('/api/nutrition/today')
    def nutrition_summary():
        return service.summary()

    @api.post('/api/nutrition/meal-photo/analyze')
    async def analyze_meal_photo(body: meal_photo.PhotoRequest):
        with service.connection() as db:
            foods = db.catalog_read('foods')
        return await meal_photo.analyze(body, foods)

    @api.put('/api/nutrition/diary')
    def save_nutrition_diary(body: NutritionDiary):
        return service.save_diary(body)

    @api.delete('/api/meals/{record_id}')
    def delete_meal(record_id: str):
        return service.delete_meal(record_id)

    api.include_router(guidance.router(service.connection))
    return api
