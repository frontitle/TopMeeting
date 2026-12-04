"""Read-only comparison of one meeting speaker's solo intervals against two listening anchors."""
import json
import math
import sys
from bisect import bisect_right
from contextlib import ExitStack
from pathlib import Path

import numpy as np
from scipy.signal import resample_poly

sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine import Engine, RATE, open_audio


def clean_vector(engine, samples, reference=False):
    if len(samples) < RATE * (1.45 if reference else .8):
        return None
    labels, overlap, probabilities = engine.segment(samples)
    if overlap.sum() * engine.shift > .15 * RATE:
        return None
    tracks = sorted((engine.isolated(samples, labels, k, probabilities) for k in range(3)),
                    key=len, reverse=True)
    if len(tracks[0]) < RATE * (1.15 if reference else .8) or len(tracks[1]) > .25 * RATE:
        return None
    if np.sqrt(np.mean(tracks[0] ** 2)) < .0005:
        return None
    return engine.embedding(tracks[0])


def compare(request, engine):
    with ExitStack() as stack:
        sources = [stack.enter_context(open_audio(path)) for path in request['paths']]
        ends = np.cumsum([len(source) / source.samplerate for source in sources])

        def extract(span, reference=False):
            start, end = span['start'], span['end']
            if not 0 <= start < end or end - start > engine.window / RATE + .001:
                return None
            i = bisect_right(ends, start)
            if i >= len(sources) or end > ends[i] + .001:
                return None
            source = sources[i]
            rate = source.samplerate
            source.seek(round((start - (ends[i - 1] if i else 0)) * rate))
            data = source.read(round((end - start) * rate), dtype='float32', always_2d=True).mean(axis=1)
            if rate != RATE:
                divisor = math.gcd(rate, RATE)
                data = resample_poly(data, RATE // divisor, rate // divisor)
            return clean_vector(engine, data, reference)

        left, right = request['anchors']
        if max(left['start'], right['start']) < min(left['end'], right['end']):
            return {'error': '请选择两段不同的单人发言。'}
        anchors = [extract(span, reference=True) for span in (left, right)]
        if anchors[0] is None:
            return {'error': '原说话人的参照不够清晰，请换一段较长的单人发言。'}
        if anchors[1] is None:
            return {'error': '另一人的参照不够清晰，请换一段较长的单人发言。'}
        agreement = float(anchors[0] @ anchors[1])
        if agreement >= .72:
            return {'error': '两段参照的声纹过于接近，请试听并更换参照。'}

        rows = []
        for span in request['spans']:
            if span == left or span == right:
                vector = anchors[0 if span == left else 1]
            else:
                vector = extract(span)
            row = {'span': span, 'decision': 'review'}
            if vector is not None:
                a, b = (float(np.clip(vector @ anchor, -1, 1)) for anchor in anchors)
                row.update(first=round(a, 3), second=round(b, 3))
                # A score is cosine similarity, not a calibrated identity probability.
                if max(a, b) >= .65 and abs(a - b) >= .12:
                    row['decision'] = 'second' if b > a else 'first'
                if span in (left, right):
                    row['decision'] = 'first' if span == left else 'second'
            rows.append(row)
        return {'rows': rows}


if __name__ == '__main__':
    models, input_path = map(Path, sys.argv[1:])
    # The split pass never loads or trains the saved speaker profiles.
    analyzer = Engine(models, input_path.parent / 'unused-profiles.json')
    print(json.dumps(compare(json.loads(input_path.read_text()), analyzer), allow_nan=False))
