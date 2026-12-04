"""Regression tests for the offline separation worker; no model downloads required."""
import io
import struct
import sys
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np
import soundfile as sf

from engine import Engine, RATE, audio, unit
from overlap_recovery import candidate_regions, context_anchor, identify, infer_tracks, read_interval, recover, support, windows


class OverlapRecoveryTests(unittest.TestCase):
    def test_anonymous_profiles_are_read_only_and_mutually_exclusive(self):
        a, b = unit([1, 0]), unit([0, 1])
        engine = Engine.__new__(Engine)
        engine.profiles = []
        engine.profile_aliases = {}
        engine.sessions = {}
        engine.reset()
        engine.unknown.extend([
            {"id": "guest-a", "samples": [{"embedding": a.tolist()}]},
            {"id": "guest-b", "samples": [{"embedding": b.tolist()}]},
        ])
        self.assertEqual(identify(engine, [b, a]), ["guest-b", "guest-a"])
        self.assertEqual(identify(engine, [a, a]), [None, None])
        engine.bank["aliases"]["guest-b"] = "guest-a"
        self.assertEqual(identify(engine, [a, b]), [None, None])
        self.assertEqual([len(c["samples"]) for c in engine.unknown], [1, 1])

    def test_short_bursts_and_cross_window_duplication(self):
        posterior = np.zeros(1000, dtype="float32")
        posterior[50:53] = 1
        self.assertEqual(candidate_regions(posterior), [])
        posterior[0:125] = 0.7
        posterior[180:800] = 0.7
        spans = list(windows(candidate_regions(posterior), 20))
        self.assertEqual(spans[0][2], 0)
        for core_start, core_end, left, right, _ in spans:
            self.assertLessEqual(left, core_start)
            self.assertGreaterEqual(right, core_end)
            self.assertLessEqual(core_end - core_start, 8)
        for first, following in zip(spans, spans[1:]):
            self.assertLessEqual(first[3], following[2])

    def test_streaming_stereo_resampling_and_separator_padding(self):
        t = np.arange(48000) / 48000
        tone = 0.2 * np.sin(2 * np.pi * 300 * t)
        stream = io.BytesIO()
        sf.write(stream, np.stack((tone, tone * 3), axis=1), 48000, format="WAV")
        stream.seek(0)
        with sf.SoundFile(stream) as source:
            read = read_interval(source, 0.25, 0.5)
        self.assertEqual(len(read), RATE // 4)
        np.testing.assert_allclose(read[50:-50], 2 * tone[12000:24000:3][50:-50], atol=0.002)

        class Separator:
            def run(self, outputs, inputs):
                samples = inputs["mix"]
                assert (samples.shape[1] - 8) % 2048 == 0
                return [np.stack((samples, samples * 0.5), axis=1)]

        self.assertEqual(infer_tracks(Separator(), read).shape, (2, len(read)))
        self.assertEqual(infer_tracks(Separator(), read[:0]).shape, (2, 0))

    @unittest.skipUnless(sys.platform == "darwin", "Core Audio fallback requires macOS")
    def test_open_ended_caf_from_interrupted_recording(self):
        with tempfile.TemporaryDirectory() as directory:
            clip = Path(directory) / "interrupted.caf"
            tone = (0.2 * np.sin(np.arange(48000) * (2 * np.pi * 200 / 48000))).astype("<f4")
            description = struct.pack(">d4sIIIII", 48000, b"lpcm", 3, 4, 1, 1, 32)
            contents = (b"caff\x00\x01\x00\x00desc" + struct.pack(">q", len(description)) + description
                        + b"data" + struct.pack(">qi", -1, 0) + tone.tobytes())
            clip.write_bytes(contents)
            recovered = audio(clip)
            self.assertEqual(len(recovered), RATE)
            np.testing.assert_allclose(recovered[64:-64], tone[::3][64:-64], atol=0.003)
            self.assertEqual(clip.read_bytes(), contents)

    def test_ordinary_speech_skips_heavy_model_and_outputs(self):
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root)
            clip = directory / "audio.wav"
            sf.write(clip, np.zeros(RATE), RATE)
            args = SimpleNamespace(audio=clip, output=directory / "tracks", voice_models=directory,
                                   profiles=None, meeting_id=None, model=directory / "model.onnx")
            with patch("overlap_recovery.Engine"), patch("overlap_recovery.scan", return_value=np.zeros(50)), \
                    patch("overlap_recovery.ort.InferenceSession") as separator:
                self.assertEqual(recover(args), {"version": 1, "regions": []})
                separator.assert_not_called()
            self.assertEqual(list(args.output.iterdir()), [])

    def test_copied_speech_and_alternating_turns_cannot_qualify(self):
        frames = 100
        voice = np.random.default_rng(42).normal(0, 0.1, frames * 320).astype(np.float32)
        silent = voice.copy()
        silent[:RATE] = 0
        first = voice.copy()
        first[RATE:] = 0
        with patch("overlap_recovery.speech_posterior", return_value=np.ones(frames)):
            for tracks in (np.stack([voice, voice * 0.5]), np.stack([first, silent])):
                self.assertIsNone(support(None, tracks, 0, 2, 0, np.ones(frames)))

    def test_context_requires_two_independent_anchors_for_the_same_stem(self):
        a, b = unit([1, 0]), unit([0, 1])
        samples = np.ones(RATE * 4, dtype=np.float32)
        two_voices = np.stack([samples, samples * 0.02])
        source = SimpleNamespace(frames=RATE * 20, samplerate=RATE)
        for before_voice, after_voice, stem_vectors, expected in (
                (a, a, [a, a], (0, [4, 12])), (a, a, [a, b], None), (a, b, [], None)):
            with patch("overlap_recovery.solo_anchor", side_effect=[
                    (samples, before_voice, 4), (samples, after_voice, 12)]), \
                    patch("overlap_recovery.infer_tracks", return_value=two_voices) as separate:
                engine = SimpleNamespace(embedding=lambda _: stem_vectors.pop(0))
                self.assertEqual(context_anchor(engine, None, source, 6, 10, [a, b]), expected)
                self.assertLessEqual(separate.call_count, 2)

    def test_a_failed_second_track_leaves_no_orphaned_voice_recording(self):
        with tempfile.TemporaryDirectory() as root, ExitStack() as mocks:
            directory = Path(root)
            clip = directory / "audio.wav"
            sf.write(clip, np.zeros(RATE), RATE)
            args = SimpleNamespace(audio=clip, output=directory / "tracks", voice_models=directory,
                                   profiles=None, meeting_id=None, model=directory / "model.onnx")
            engine = mocks.enter_context(patch("overlap_recovery.Engine")).return_value
            engine.embedding.side_effect = [unit([1, 0]), unit([0, 1])]
            mocks.enter_context(patch("overlap_recovery.scan", return_value=np.ones(50)))
            mocks.enter_context(patch("overlap_recovery.ort.InferenceSession"))
            mocks.enter_context(patch("overlap_recovery.infer_tracks", return_value=np.ones((2, RATE))))
            mocks.enter_context(patch("overlap_recovery.support", return_value=(0.1, 0.7)))
            mocks.enter_context(patch("overlap_recovery.sf.write", side_effect=[None, OSError("disk full")]))
            with self.assertRaises(OSError):
                recover(args)
            self.assertEqual(list(args.output.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
