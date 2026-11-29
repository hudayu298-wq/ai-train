import copy
import pytest
from sqlalchemy import delete
from backend.tests.support import module, isolate_records
from services import knowledge_store as kb, knowledge_evaluation as evaluation, prompt_registry, retrieval_benchmark, knowledge_retrieval
from knowledge_models import Bundle

@pytest.fixture(autouse=True)
def clear_knowledge(isolate_records):
    with module.connection() as db:
        db.conn.execute(delete(module.database.research_records))
    yield
    with module.connection() as db:
        db.conn.execute(delete(module.database.research_records))


def new_bundle():
    bundle=copy.deepcopy(kb.bundled())
    bundle['version']='foundation-test-v2'
    return bundle


def report_for(bundle):
    bundle=Bundle.model_validate(bundle).model_dump()
    return {'version':bundle['version'],'fingerprint':kb.fingerprint(bundle),'suite_hash':evaluation.suite_hash(),
        'runtime_fingerprint':prompt_registry.runtime_fingerprint(),'configured_model':module.ai_planner.settings()['AI_MODEL'],
        'withdrawals':[],'passed':True,'retrieval_evaluation':retrieval_report_for(bundle)}


def retrieval_report_for(bundle):
    """Synthetic trusted-worker report for publication binding unit tests only."""
    return {'version':bundle['version'],'fingerprint':kb.fingerprint(bundle),
        'suite_hash':retrieval_benchmark.suite_hash(),'dataset_hash':retrieval_benchmark.suite_hash(),
        'pipeline_fingerprint':knowledge_retrieval.fingerprint(),'model_versions':copy.deepcopy(knowledge_retrieval.neural.MANIFEST),
        'gate_policy':copy.deepcopy(retrieval_benchmark.GATE_POLICY),'primary_split':'test','withdrawals':[],
        'gates':dict.fromkeys(retrieval_benchmark.GATE_NAMES,True),'passed':True}
