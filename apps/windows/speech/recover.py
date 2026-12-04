"""Review one local WebM. Paths to intermediate audio never leave the worker."""
from pathlib import Path
from types import SimpleNamespace
import re
import unicodedata

import numpy as np
import soundfile as sf

from models import installed_decoder


def decode_recording(recording, scratch):
    import av

    rate = 16000
    # RF64 allows recordings above the 4 GB WAV header limit.
    with av.open(str(recording), format="matroska") as media, sf.SoundFile(
        scratch, mode="w", samplerate=rate, channels=1, subtype="PCM_16", format="RF64"
    ) as target:
        resampler = av.AudioResampler(format="s16", layout="mono", rate=rate)
        for frame in media.decode(audio=0):
            # MediaRecorder pause/resume timestamps can contain gaps. The live
            # recognizer and the meeting clock both count captured samples only.
            frame.pts = None
            for converted in resampler.resample(frame):
                target.write(converted.to_ndarray().reshape(-1))
        for converted in resampler.resample(None):
            target.write(converted.to_ndarray().reshape(-1))
        return target.frames / rate


def recognize_track(recognizer, file, start, end):
    stream = recognizer.create_stream()
    with sf.SoundFile(file) as source:
        if source.samplerate != 16000 or source.channels != 1:
            raise ValueError("本地分轨音频格式无效")
        for chunk in source.blocks(blocksize=4000, dtype="float32"):
            stream.accept_waveform(16000, chunk)
            while recognizer.is_ready(stream):
                recognizer.decode_stream(stream)
    stream.accept_waveform(16000, np.zeros(9600, dtype=np.float32))
    stream.input_finished()
    while recognizer.is_ready(stream):
        recognizer.decode_stream(stream)
    result = recognizer.get_result_all(stream)
    # Sherpa exposes log posteriors per emitted token. Evidence must lie in
    # the shared time interval, not in the clean lead-in or tail of a stem.
    words = [(token, t, float(np.exp(min(0, score)))) for token, t, score in
             zip(result.tokens, result.timestamps, result.ys_probs)
             if start <= t < end and any(c.isalnum() for c in token)]
    supported = (len(words) >= 2 and words[-1][1] - words[0][1] >= 0.16 and
                 np.mean([p for _, _, p in words]) >= 0.50)
    span = (words[0][1], words[-1][1] + 0.12) if supported else None
    core = "".join(token for token, _, _ in words).replace("▁", " ").strip()
    return result.text.strip(), span, core


def review_recording(models, profiles, meeting_id, recording, scratch_dir, separator, *flags, make_recognizer):
    from overlap_recovery import recover

    scratch = Path(scratch_dir).resolve()
    if not Path(separator).is_file():
        raise ValueError("本地分轨模型缺失，请修复客户端安装")
    pcm = scratch / "recording.wav"
    duration = decode_recording(recording, pcm)
    result = recover(SimpleNamespace(audio=pcm, model=separator, output=scratch, voice_models=models,
                                     profiles=profiles, meeting_id=meeting_id, context='--context' in flags))
    recognizer = None
    regions = []
    for region in result["regions"]:
        tracks = []
        evidence = []
        stems = []
        for item in region["tracks"]:
            stem = (scratch / item["path"]).resolve()
            if stem.parent != scratch:
                raise ValueError("无效的本地分轨路径")
            stems.append(stem)
            if recognizer is None:
                recognizer = make_recognizer(models, installed_decoder(models))
            text, span, core = recognize_track(recognizer, stem, region["start"] - item["start"],
                                                    region["end"] - item["start"])
            evidence.append((span, core))
            track = {"speakerID":item.get("speakerID")}
            if span:
                # Token times are relative to the padded stem. Store the words
                # on the recording clock and clamp the trailing token estimate.
                track["start"] = max(region["start"], item["start"] + span[0])
                track["end"] = min(region["end"], item["start"] + span[1])
            if item.get("context"):
                track["context"] = item["context"]
            tracks.append(track | {"text": text, "timelineText": core, "path": str(stem)})
        # Identical transcripts can be leakage. Preserve the acoustic evidence
        # so the listener can label a quiet source even when ASR yields no words.
        normalized = {re.sub(r"[^\w]", "", unicodedata.normalize("NFKC", t["text"]).casefold()) for t in tracks}
        if len(normalized) == 1:
            for t in tracks:
                t["text"] = ""
        archive = scratch / "accepted"
        archive.mkdir(exist_ok=True)
        for i, track in enumerate(tracks):
            stem = track.pop("path")
            name = f"{len(regions)}-{i}.flac"
            samples, rate = sf.read(stem, dtype="int16")
            sf.write(archive / name, samples, rate, subtype="PCM_16")
            track["audio"] = name
        distinct = evidence[0][1] not in evidence[1][1] and evidence[1][1] not in evidence[0][1]
        spans = [span for span, _ in evidence if span]
        simultaneous_words = len(spans) == 2 and min(s[1] for s in spans) - max(s[0] for s in spans) >= 0.12
        draft = bool(distinct and len(normalized) == 2 and simultaneous_words)
        regions.append({"start": region["start"], "end": region["end"], "tracks": tracks, "draft": draft})
        for stem in stems:
            stem.unlink()
    return {"type": "overlapResult", "version": 1, "duration": duration, "regions": regions}
