"""Explicit process initialization shared by HTTP and workers.

Importing this module does not create directories, seed data or open a database.
One process owns one configured database, as in the existing deployment.
"""
import os
from pathlib import Path
from dotenv import load_dotenv
try:
    from . import auth, database, library
except ImportError:
    import auth
    import database
    import library

ROOT = Path(__file__).resolve().parent.parent
DATA = Path(os.environ.get('FIT_DATA_DIR', ROOT / 'data'))
DB = DATA / 'fitness-v2.db'


def connection():
    return database.connection(DB)


def initialize():
    """Prepare this process; production schemas still require explicit Alembic."""
    global DATA, DB
    load_dotenv(ROOT / '.env', override=False)
    DATA = Path(os.environ.get('FIT_DATA_DIR', ROOT / 'data'))
    DB = DATA / 'fitness-v2.db'
    DATA.mkdir(parents=True, exist_ok=True)
    if os.environ.get('APP_ENV') != 'production':
        database.metadata.create_all(database.get_engine(DB))
    auth.secret()
    library.initialize(connection)
