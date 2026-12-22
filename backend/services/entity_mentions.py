"""Literal entity mentions shared by coach context and knowledge ranking."""
import re


def mentions(query, items, title='name', *, ignore_aliases=()):
    """Prefer the specific variant within a span. Preserve ties and separate mentions."""
    text = query.casefold()
    spans = []
    for index, item in enumerate(items):
        aliases = (a for a in item.get('aliases', []) if a not in ignore_aliases)
        for term in (item[title], *aliases):
            term = term.strip().casefold()
            if len(term) < 2 or term not in text:
                continue
            # Allow Chinese adjacent to acronyms, but not RM inside WARM.
            left = r'(?<![a-z0-9])' if term[0].isascii() and term[0].isalnum() else ''
            right = r'(?![a-z0-9])' if term[-1].isascii() and term[-1].isalnum() else ''
            for match in re.finditer(left + re.escape(term) + right, text):
                spans.append((match.start(), -match.end(), index))
    result = []
    seen = set()
    furthest = -1
    previous = None
    for start, negative_end, index in sorted(spans):
        if -negative_end <= furthest and previous != (start, negative_end):
            continue
        previous = start, negative_end
        furthest = -negative_end
        if index not in seen:
            result.append(items[index])
            seen.add(index)
    return result
