"""Recover two local audio tracks for an interruption review. All times are file-relative."""
import argparse
import json
import math
import os
import sys
import tempfile
from pathlib import Path

import numpy as np
import onnxruntime as ort
import soundfile as sf
from scipy.ndimage import binary_closing, uniform_filter1d
from scipy.signal import resample_poly

# The bundled interpreter starts in isolated mode and omits the script directory.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine import Engine, RATE, open_audio, runs, speaker_similarity

STEP = 0.02
MAX_CORE_SECONDS = 8


def read_interval(source, start, end):
    first = max(0, round(start * source.samplerate))
    remaining = min(source.frames, round(end * source.samplerate)) - first
    source.seek(first)
    samples = source.read(max(0, remaining), dtype="float32", always_2d=True)
    mono = samples.mean(axis=1)
    if source.samplerate != RATE and mono.size:
        factor = math.gcd(source.samplerate, RATE)
        mono = resample_poly(mono, RATE // factor, source.samplerate // factor)
    return np.ascontiguousarray(mono, dtype=np.float32)


def candidate_regions(pairs):
    if not len(pairs):
        return []
    likely = uniform_filter1d(pairs, 15, mode="nearest") >= 0.16
    # Use edge padding so the first and last syllables survive morphological closing.
    likely = binary_closing(np.pad(likely, 18, mode="edge"), np.ones(18, bool))[18:-18]
    merged = []
    for first, last in runs(likely):
        start, end = first * STEP, last * STEP
        if end - start < 0.38:
            continue
        if merged and start - merged[-1][1] < 1:
            merged[-1][1] = end
        else:
            merged.append([start, end])
    return merged


def scan(source, engine):
    duration = source.frames / source.samplerate
    count = math.ceil(duration / STEP)
    pairs = np.zeros(count, dtype=np.float32)
    last_start = None
    for cursor in range(0, math.ceil(duration), 3):
        start = min(cursor, max(0, duration - 10))
        if start == last_start:
            break
        last_start = start
        audio = read_interval(source, start, min(start + 10, duration))
        if len(audio) < engine.field:
            continue
        _, _, posterior = engine.segment(audio)
        if not len(posterior):
            continue
        times = start + (np.arange(len(posterior)) * engine.shift + engine.field / 2) / RATE
        first = max(0, math.floor(start / STEP))
        last = min(count, math.ceil((start + 10) / STEP))
        grid = (np.arange(first, last) + 0.5) * STEP
        estimate = np.interp(grid, times, posterior[:, 4:].sum(axis=1), left=0, right=0)
        np.maximum(pairs[first:last], estimate, out=pairs[first:last])
    return pairs


def infer_tracks(net, mix):
    length = len(mix)
    if length <= 8:
        return np.zeros((2, length), dtype=np.float32)
    normalized = mix * (0.5 / max(0.008, float(np.max(np.abs(mix)))))
    # This ONNX export requires 8 + a multiple of 2048 samples.
    padded = np.pad(normalized, (0, (8 - length) % 2048))
    tracks = net.run(["sources"], {"mix": padded[None]})[0][0, :, :length]
    if not np.isfinite(tracks).all():
        raise ValueError("Non-finite audio returned by the separator")
    return tracks


def speech_posterior(engine, samples, times):
    normalized = samples * (0.65 / max(0.015, float(np.max(np.abs(samples)))))
    result = np.zeros(len(times))
    for cursor in range(0, len(samples), 6 * RATE):
        start = max(0, cursor - 2 * RATE)
        _, _, posterior = engine.segment(normalized[start:start + 10 * RATE])
        if not len(posterior):
            continue
        frame_times = (start + np.arange(len(posterior)) * engine.shift + engine.field / 2) / RATE
        keep = (times >= cursor / RATE) & (times < cursor / RATE + 6)
        result[keep] = np.interp(times[keep], frame_times, 1 - posterior[:, 0], left=0, right=0)
    return result


def support(engine, tracks, start, end, origin, pairs):
    frames = np.pad(tracks, ((0, 0), (0, (-tracks.shape[1]) % 320))).reshape(2, -1, 320)
    times = (np.arange(frames.shape[1]) + 0.5) * STEP
    speech = np.minimum(*(speech_posterior(engine, x, times) for x in tracks))
    power = (frames ** 2).mean(axis=-1)
    levels = 10 * np.log10(np.maximum(power, 1e-12))
    cross = uniform_filter1d((frames[0] * frames[1]).mean(axis=-1), 5)
    smoothed = uniform_filter1d(power, 5, axis=1)
    correlation = np.abs(cross) / np.sqrt(np.maximum(smoothed.prod(axis=0), 1e-16))
    absolute = times + origin
    indices = np.clip(np.floor(absolute / STEP).astype(int), 0, len(pairs) - 1)
    evidence = ((absolute >= start) & (absolute < end) & (pairs[indices] >= 0.12)
                & (speech > 0.68) & (np.abs(levels[0] - levels[1]) < 20) & (correlation < 0.95))
    if evidence.sum() * STEP < 0.4 or uniform_filter1d(evidence.astype(float), 50).max() < 0.4:
        return None
    active = absolute[evidence]
    return (max(start, float(active[0] - STEP / 2)), min(end, float(active[-1] + STEP / 2)))


def identify(engine, vectors):
    # Classification is read-only. Artifacts from separation must never train an enrolled voice.
    library = {}
    for candidate in engine.unknown:
        identity = engine.canonical(candidate["id"])
        library.setdefault(identity, []).extend(record["embedding"] for record in candidate["samples"])
    for profile in engine.profiles:
        library.setdefault(engine.canonical(profile["id"]), []).extend(engine.profile_vectors(profile))
    result = []
    for vector in vectors:
        scores = sorted(((speaker_similarity(vector, group), identity) for identity, group in library.items() if group), reverse=True)
        if scores and scores[0][0] >= 0.72 and (len(scores) == 1 or scores[0][0] - scores[1][0] >= 0.1):
            result.append(scores[0])
        else:
            result.append((0, None))
    if result[0][1] == result[1][1] and result[0][1] is not None:
        if abs(result[0][0] - result[1][0]) < 0.1:
            return [None, None]
        weaker = 0 if result[0][0] < result[1][0] else 1
        result[weaker] = (0, None)
    return [identity for _, identity in result]


def solo_anchor(engine, source, start):
    audio = read_interval(source, start, start + 4)
    labels, _, posterior = engine.segment(audio)
    voiced = labels.any(axis=1)
    if voiced.sum() * engine.shift < 2 * RATE:
        return None
    dominant = labels.sum(axis=0).argmax()
    solo = (labels.sum(axis=1) == 1) & (labels[:, dominant] == 1)
    if solo.sum() < 0.90 * voiced.sum() or (posterior[:, 4:].sum(axis=1) > 0.25).mean() > 0.05:
        return None
    embedding = engine.embedding(audio)
    if embedding is None:
        return None
    frame = np.flatnonzero(solo)[int(solo.sum()) // 2]
    time = start + (frame * engine.shift + engine.field / 2) / RATE
    return audio, embedding, round(float(time), 4)


def context_anchor(engine, net, source, start, end, vectors):
    """Link one stem to independently observed solo speech on BOTH sides."""
    if start < 4 or end + 4 > source.frames / source.samplerate:
        return None
    before = solo_anchor(engine, source, start - 4)
    if before is None:
        return None
    after = solo_anchor(engine, source, end)
    if after is None or float(before[1] @ after[1]) < 0.60:
        return None
    matches = []
    for audio, _, _ in (before, after):
        tracks = infer_tracks(net, audio)
        power = (tracks ** 2).mean(axis=1)
        dominant = int(power.argmax())
        if power[dominant] < 16 * max(1e-10, power[1 - dominant]):
            return None
        # Embeddings from separated speech have a different distribution to the
        # raw room recording. Match both sides after the same transformation.
        stem = tracks[dominant]
        embedding = engine.embedding(stem * (0.85 / max(0.004, float(np.max(np.abs(stem))))))
        if embedding is None:
            return None
        scores = [float(embedding @ vector) for vector in vectors]
        best = int(np.argmax(scores))
        if scores[best] < 0.72 or scores[best] - scores[1 - best] < 0.18:
            return None
        matches.append(best)
    if matches[0] != matches[1]:
        return None
    return matches[0], [before[2], after[2]]


def windows(regions, duration):
    # Preserve word context while assigning each sample to at most one window.
    for index, (start, end) in enumerate(regions):
        end = min(end, duration)
        if end <= start:
            continue
        previous_end = regions[index - 1][1] if index else 0
        next_start = regions[index + 1][0] if index + 1 < len(regions) else duration
        previous = (previous_end + start) / 2 if index else 0
        following = (next_start + end) / 2 if index + 1 < len(regions) else duration
        bounds = np.linspace(start, end, math.ceil((end - start) / MAX_CORE_SECONDS) + 1)
        neighbours = (previous_end, next_start) if len(bounds) == 2 else None
        for i, (a, b) in enumerate(zip(bounds, bounds[1:])):
            left = max(previous, a - 0.9) if i == 0 else a
            right = min(following, b + 1.35) if i + 2 == len(bounds) else b
            yield a, b, left, right, neighbours


def recover(args):
    options = ort.SessionOptions()
    options.intra_op_num_threads = 4
    options.inter_op_num_threads = 1
    options.log_severity_level = 3
    destination = Path(args.output).resolve()
    destination.mkdir(parents=True, exist_ok=True, mode=0o700)
    net = None
    results = []
    with tempfile.TemporaryDirectory(dir=destination) as scratch, open_audio(args.audio) as source:
        engine = Engine(args.voice_models, args.profiles or Path(scratch) / "empty.json")
        if args.meeting_id:
            engine.reset(args.meeting_id)
        pairs = scan(source, engine)
        duration = source.frames / source.samplerate
        for start, end, origin, limit, neighbours in windows(candidate_regions(pairs), duration):
            if net is None:
                net = ort.InferenceSession(str(args.model), options, providers=["CPUExecutionProvider"])
            mixture = read_interval(source, origin, limit)
            tracks = infer_tracks(net, mixture)
            supported = support(engine, tracks, start, end, origin, pairs)
            if supported is None:
                continue
            vectors = [engine.embedding(x / max(0.01, np.max(np.abs(x)))) for x in tracks]
            if any(x is None for x in vectors) or float(vectors[0] @ vectors[1]) >= 0.80:
                continue
            identities = identify(engine, vectors)
            anchor = None
            # A competing interruption cannot supply a solo reference. Searching
            # only these gaps bounds each sample to at most two extra anchor reads.
            if (getattr(args, "context", False) and neighbours is not None
                    and supported[0] - neighbours[0] >= 4 and neighbours[1] - supported[1] >= 4):
                anchor = context_anchor(engine, net, source, *supported, vectors)
            result = {"start": round(supported[0], 4), "end": round(supported[1], 4), "tracks": []}
            for i, (x, identity) in enumerate(zip(tracks, identities)):
                with tempfile.NamedTemporaryFile(dir=scratch, prefix="voice-", suffix=".wav", delete=False) as out:
                    scaled = x * (0.85 / max(0.01, float(np.max(np.abs(x)))))
                    sf.write(out, scaled, RATE, format="WAV", subtype="PCM_16")
                    path = destination / Path(out.name).name
                    track = {"path": str(path), "start": round(origin, 4),
                             "end": round(origin + len(x) / RATE, 4), "speakerID": identity}
                    if anchor is not None and anchor[0] == i:
                        track["context"] = anchor[1]
                    result["tracks"].append(track)
            results.append(result)
        published = []
        try:
            for result in results:
                for track in result["tracks"]:
                    path = Path(track["path"])
                    os.replace(Path(scratch) / path.name, path)
                    published.append(path)
        except OSError:
            for path in published:
                path.unlink(missing_ok=True)
            raise
    return {"version": 1, "regions": results}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("audio", "model", "output", "voice-models"):
        parser.add_argument("--" + option, required=True, type=Path)
    parser.add_argument("--profiles", type=Path)
    parser.add_argument("--meeting-id")
    parser.add_argument("--context", action="store_true", help="Link two nearby solo passages to a stem for manual identity resolution")
    print(json.dumps(recover(parser.parse_args()), allow_nan=False))


if __name__ == "__main__":
    main()
