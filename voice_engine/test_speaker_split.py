"""Two-reference reassignment on non-enrollment speech and a resumed recording."""
import tempfile
from pathlib import Path

import soundfile as sf
from engine import Engine, RATE, audio
from speaker_split import compare

root = Path(__file__).resolve().parent.parent
samples = audio(root / 'tests_audio/four-speakers-zh.wav')


def span(start, end):
    return {'start': start, 'end': end}


with tempfile.TemporaryDirectory() as directory:
    tmp = Path(directory)
    engine = Engine(root / 'voice_engine/models', tmp / 'unused.json')
    paths = [tmp / 'one.wav', tmp / 'two.wav']
    sf.write(paths[0], samples[:26 * RATE], RATE)
    sf.write(paths[1], samples[26 * RATE:], RATE)
    request = {'paths': paths, 'anchors': [span(1, 5), span(28, 32)],
               'spans': [span(22, 25), span(34, 37), span(25, 27), span(0, .2)]}
    rows = compare(request, engine)['rows']
    assert [r['decision'] for r in rows] == ['first', 'second', 'review', 'review'], rows
    assert rows[0]['first'] > rows[0]['second'] and rows[1]['second'] > rows[1]['first']
    assert 'error' in compare(dict(request, anchors=[span(1, 5), span(22, 25)]), engine)
    assert 'error' in compare(dict(request, anchors=[span(1, 5), span(3, 5)]), engine)
    assert not engine.path.exists()
print('Verified independent voice samples, uncertain intervals, segment boundaries and reference rejection.')
