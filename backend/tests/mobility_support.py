"""Synthetic mobility observations shared by consent tests."""

def body(**changes):
    data={'request_id':'mobility-test-001','side':'left','observed_at':'2026-01-01T08:00:00+08:00',
        'conditions':{'surface':'same floor','ruler':'ruler-a','assessor':'self'},
        'practice_completed':True,'pain_score':0,
        'trials':[{'distance_cm':v,'heel_down':True,'knee_touched_wall':True,'knee_tracks_second_toe':True} for v in (8,8.1,8.2)]}
    return {**data,**changes}
