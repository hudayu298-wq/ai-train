from typing import Literal

from fastapi import APIRouter

from . import assessment


def router(connection):
    api = APIRouter(prefix='/api/health-data')

    @api.get('/assessment')
    def get_assessment(days: Literal['7', '28', '90'] = '28'):
        with connection() as db:
            return assessment.report(db, int(days))

    return api
