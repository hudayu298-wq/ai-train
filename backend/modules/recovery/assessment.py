"""Explain same-source recovery signals without inferring a health diagnosis."""

from datetime import date, datetime, timedelta
from statistics import median

from sqlalchemy import select

try:
    from ... import database as d, health_data
except ImportError:
    import database as d
    import health_data

RECOVERY = ('sleep_hours', 'resting_hr_bpm', 'hrv_rmssd_ms')
BODY = ('weight_kg', 'body_fat_percent', 'waist_cm')
SOURCE_FIELDS = ('provider', 'source_app', 'device', 'method', 'conditions')
BASELINE_DAYS = 28
BASELINE_MIN_DAYS = 7
VERSION = 'recovery-assessment-1'


def _observations(db, first, last):
    # Sleep is attributed to its end date. Allow for the start time and for
    # SQLite retaining the local clock of an ISO timestamp without its offset.
    lo = datetime.combine(first - timedelta(days=2), datetime.min.time(), health_data.TZ)
    hi = datetime.combine(last + timedelta(days=2), datetime.min.time(), health_data.TZ)
    table = d.measurements
    query = select(table.c.payload).where(
        table.c.user_id == d.owner(),
        table.c.metric.in_(RECOVERY + BODY),
        table.c.observed_at >= lo,
        table.c.observed_at < hi,
    ).execution_options(yield_per=512)
    for payload in db.conn.execute(query).scalars():
        stamp = datetime.fromisoformat(payload.get('end_at') or payload['observed_at'])
        day = stamp.astimezone(health_data.TZ).date()
        if first <= day <= last:
            yield day, stamp, payload


def _metric_series(db, first, last):
    sources = {}
    for day, stamp, row in _observations(db, first, last):
        metric = row['metric']
        signature = tuple(row.get(field, '') for field in SOURCE_FIELDS)
        daily = sources.setdefault(metric, {}).setdefault(signature, {})
        # Keep one main sleep session per wake date; overlapping sessions or
        # naps must not inflate the estimate. Otherwise keep the latest sample.
        ordering = (row['value'], stamp) if metric == 'sleep_hours' else (stamp,)
        if day not in daily or ordering > daily[day][0]:
            daily[day] = (ordering, stamp, row)

    for metric, candidates in sources.items():
        def latest_source(signature):
            return max(entry[1] for entry in candidates[signature].values()), signature

        source = max(candidates, key=latest_source)
        daily = {day: data[2] for day, data in candidates[source].items()}
        yield metric, source, daily


def _days(first, last):
    return [first + timedelta(days=index) for index in range((last - first).days + 1)]


def _points(values, first, last, group):
    points = []
    for offset in range(0, (last - first).days + 1, group):
        start = first + timedelta(days=offset)
        end = min(last, start + timedelta(days=group - 1))
        available = [values[day] for day in _days(start, end) if day in values]
        points.append({'from': start, 'to': end, 'days': len(available),
                       'value': round(median(available), 2) if available else None})
    return points


def _signal(metric, source, daily, today, first, group):
    values = {day: row['value'] for day, row in daily.items()}
    baseline_start = today - timedelta(days=BASELINE_DAYS)
    history = [value for day, value in values.items() if baseline_start <= day < today]
    baseline = round(median(history), 2) if len(history) >= BASELINE_MIN_DAYS else None
    latest_day = max(daily)
    latest = daily[latest_day]
    current = values.get(today)
    return {
        'metric': metric,
        'unit': latest['unit'],
        'source': {key: value for key, value in zip(SOURCE_FIELDS, source) if key != 'conditions'},
        'estimated': any(row.get('estimated', False) for row in daily.values()),
        'today': current,
        'latest': {'day': latest_day, 'value': latest['value']},
        'baseline': {'value': baseline, 'days': len(history), 'window': BASELINE_DAYS,
                     'minimum_days': BASELINE_MIN_DAYS},
        'difference': round(round(current, 2) - baseline, 2) if current is not None and baseline is not None else None,
        'days': sum(day >= first for day in values),
        'points': _points(values, first, today, group),
    }


def _training_context(db, first, last):
    sessions = []
    for row in db.records('workout'):
        if not first.isoformat() <= row['day'] <= last.isoformat():
            continue
        sets = [s for exercise in row['exercises'] for s in exercise['sets']
                if s.get('set_type', 'working') == 'working']
        sessions.append((row['day'], len(sets), any(s.get('pain') for s in sets)))
    return {'sessions': len(sessions), 'training_days': len({s[0] for s in sessions}),
            'working_sets': sum(s[1] for s in sessions), 'sessions_reporting_discomfort': sum(s[2] for s in sessions)}


def report(db, days):
    today = health_data.today()
    first = today - timedelta(days=days - 1)
    enabled = health_data.settings(db)['storage_enabled']
    result = {'version': VERSION, 'day': today, 'storage_enabled': enabled,
              'period_days': days, 'from': first, 'checkin': None, 'signals': [], 'fatigue': None, 'training': None}
    if not enabled:
        return result
    group = 7 if days == 90 else 1
    window = min(first, today - timedelta(days=BASELINE_DAYS))
    metrics = {metric: _signal(metric, source, daily, today, first, group)
               for metric, source, daily in _metric_series(db, window, today)}
    checkin = db.read('wellness_checkin', today.isoformat())
    if checkin:
        result['checkin'] = {key: checkin.get(key) for key in (
            'fatigue', 'sleep_quality', 'energy', 'discomfort_trend')}
    table = d.records_table
    feedback = db.conn.execute(select(table.c.id, table.c.payload).where(
        table.c.user_id == d.owner(), table.c.kind == 'wellness_checkin',
        table.c.id.between(first.isoformat(), today.isoformat()),
    ))
    fatigue = {date.fromisoformat(day): row['fatigue'] for day, row in feedback
               if row.get('fatigue') is not None}
    result['signals'] = [metrics[key] for key in RECOVERY + BODY if key in metrics]
    result['fatigue'] = {'days': len(fatigue), 'points': _points(fatigue, first, today, group)}
    result['training'] = _training_context(db, first, today)
    return result
