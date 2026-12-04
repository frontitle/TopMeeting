"""Offline streaming transcription and acoustic identity matching over local stdin/stdout."""
import base64
import json
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from models import install, installed_decoder, models_ready

def emit(event):
    print(json.dumps(event, ensure_ascii=True), flush=True)


def sync_directory(engine, profiles):
    file = Path(profiles).with_name("participants.json")
    try:
        data = json.loads(file.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return
    if data.get("version") != 1:
        raise ValueError("无法读取常用人员目录")
    engine.apply_directory({key: person["name"] for key, person in data["people"].items()}, data["aliases"])

def make_recognizer(root, decoder):
    import sherpa_onnx
    return sherpa_onnx.OnlineRecognizer.from_transducer(
        tokens=str(root / "tokens.txt"),
        encoder=str(root / "encoder-epoch-99-avg-1.int8.onnx"),
        decoder=str(decoder),
        joiner=str(root / "joiner-epoch-99-avg-1.int8.onnx"),
        enable_endpoint_detection=True, rule2_min_trailing_silence=2.2,
        rule3_min_utterance_length=45, provider="cpu", num_threads=2)


class Session:
    def __init__(self, root, profiles, meeting, offset):
        from engine import Engine
        decoder = installed_decoder(root)
        if decoder is None:
            raise ValueError("请先在设置中下载或修复本地语音模型")
        try:
            self.voice = Engine(root, profiles)
            self.voice.reset(meeting, offset)
        except Exception:
            self.voice = None
            emit({"type":"warning","message":"声纹资料暂不可用，本场继续本地转写。"})
        if self.voice is not None:
            try:
                sync_directory(self.voice, profiles)
            except (OSError, ValueError, TypeError, KeyError):
                emit({"type":"warning","message":"人员目录暂未同步，本场继续使用已有声纹。"})

        self.recognizer = make_recognizer(root, decoder)
        self.stream = self.recognizer.create_stream()
        self.time = self.start = 0.0
        self.offset = offset
        self.partial = ""
        self.turns = []
        self.recent = []
        self.seen = set()
        self.roster = []

    def update_turns(self, update):
        if update:
            boundary = update["replaceFrom"]
            self.turns = [dict(t,end=min(t["end"],boundary)) for t in self.turns
                          if t["end"] > self.time-70 and t["start"] < boundary] + update["events"]
            for turn in update["events"]:
                self.seen.update(turn["speakerIDs"])
            self.seen.update(c["id"] for c in self.voice.bank["clusters"])
            ids = dict.fromkeys(self.voice.canonical(key) for key in sorted(self.seen) if key != "unknown")
            named = {p["id"] for p in self.voice.profiles}
            roster = [{"id":key,"name":self.voice.label(key),"named":key in named} for key in ids]
            if roster != self.roster:
                self.roster = roster
                emit({"type":"roster","speakers":roster})
            # A second reply can resolve an earlier paragraph after the live
            # inference boundary has passed it. Keep it alongside its turns.
            self.recent = [p for p in self.recent if p["end"] >= self.time-70]
            for paragraph in self.recent:
                if paragraph["end"] < boundary:
                    continue
                assignment = self.speaker(paragraph["start"],paragraph["end"])
                if assignment != paragraph["assignment"]:
                    paragraph["assignment"] = assignment
                    emit({"type":"attribution","start":paragraph["start"]+self.offset,**assignment})

    def apply_voice(self, operation):
        if self.voice is None:
            return
        try:
            self.update_turns(operation())
        except Exception:
            self.voice = None
            self.recent.clear()
            emit({"type":"warning","message":"声纹处理已暂停，录音和本地转写继续。"})

    def speaker(self, start, end):
        if self.voice is None:
            return {"speakerID":"unknown","speaker":"未标记","overlap":False,"voices":[]}
        scores = defaultdict(float)
        overlap = 0
        simultaneous = defaultdict(float)
        for turn in self.turns:
            duration = max(0, min(end, turn["end"]) - max(start, turn["start"]))
            if turn["overlap"]:
                overlap += duration
                for identity in turn["speakerIDs"]:
                    simultaneous[self.voice.canonical(identity)] += duration
            else:
                for identity in turn["speakerIDs"]:
                    scores[self.voice.canonical(identity)] += duration
        best = max(scores, key=scores.get) if scores else "unknown"
        if scores.get(best, 0) < .25:
            best = "unknown"
        contributors = [identity for identity in dict.fromkeys([best, *scores, *simultaneous])
                        if identity != "unknown" and (identity == best or scores[identity] >= .65 or simultaneous[identity] >= .45)]
        return {"speakerID": best, "speaker": self.voice.label(best), "overlap": overlap >= .25,
                "voices": [{"id":identity, "name":self.voice.label(identity)} for identity in contributors]}

    def decode(self):
        while self.recognizer.is_ready(self.stream):
            self.recognizer.decode_stream(self.stream)
        return self.recognizer.get_result(self.stream).strip()

    def finalize(self, text):
        if text:
            if self.voice is not None and self.voice.total != self.voice.last_inference:
                self.apply_voice(self.voice.infer_buffer)
            assignment = self.speaker(self.start,self.time)
            if self.voice is not None:
                self.recent.append({"start":self.start,"end":self.time,"assignment":assignment})
            emit({"type":"final","text":text,"start":self.start+self.offset,"end":self.time+self.offset,**assignment})
        self.recognizer.reset(self.stream)
        self.start = self.time
        self.partial = ""

    def push(self, samples):
        import numpy as np
        self.apply_voice(lambda: self.voice.push(samples,16000))
        self.time += len(samples)/16000
        peak = float(np.max(np.abs(samples))) if len(samples) else 0
        # Peak-limited gain only affects speech recognition. Voice embeddings use raw PCM.
        self.stream.accept_waveform(16000, samples * min(3.0, .96 / max(.001, peak)))
        text = self.decode()
        if self.recognizer.is_endpoint(self.stream):
            self.finalize(text)
        elif text != self.partial:
            self.partial = text
            emit({"type":"partial","text":text,**self.speaker(max(self.start,self.time-2), self.time)})

    def finish(self):
        import numpy as np
        self.stream.accept_waveform(16000, np.zeros(9600, dtype=np.float32))
        self.stream.input_finished()
        self.finalize(self.decode())
        self.apply_voice(lambda: self.voice.save())

def main():
    mode, directory, profiles, *args = sys.argv[1:]
    root = Path(directory)
    if mode == "check":
        emit({"type":"modelStatus","ready":models_ready(root)})
        return
    if mode == "install":
        install(root, lambda count,total: emit({"type":"modelProgress","count":count,"total":total}))
        return
    if mode == "split":
        import tempfile
        from models import FILES, SEGMENT, valid
        from engine import Engine
        from recover import decode_recording
        from speaker_split import compare
        if not all(valid(root / model, FILES[model][0]) for model in ("embedding.onnx", SEGMENT + "/model.onnx")):
            raise ValueError("请先在设置中下载或修复本地声纹模型")
        request = json.load(sys.stdin)
        with tempfile.TemporaryDirectory() as tmp:
            scratch = Path(tmp)
            files, durations, offsets = [], {}, {}
            spans = request["anchors"] + request["spans"]
            elapsed = 0
            for index in sorted({span["index"] for span in spans}):
                file = scratch / f"{index}.wav"
                durations[index] = decode_recording(request["paths"][index], file)
                offsets[index] = elapsed
                elapsed += durations[index]
                files.append(str(file))
            def absolute(span):
                index, start, end = span["index"], span["start"], span["end"]
                if not 0 <= start < end <= durations[index] + .001:
                    return {"start": -1, "end": -1}
                return {"start": offsets[index]+start, "end": offsets[index]+min(end,durations[index])}
            analyzer = Engine(root, scratch / "unused-profiles.json")
            result = compare({"paths":files, "anchors":list(map(absolute,request["anchors"])),
                              "spans":list(map(absolute,request["spans"]))}, analyzer)
            if result.get("error"):
                raise ValueError(result["error"])
            emit({"type":"splitResult", "rows":result["rows"]})
        return
    if not models_ready(root):
        raise ValueError("请先在设置中下载或修复本地语音模型")
    if mode == "recover":
        from recover import review_recording
        emit(review_recording(root, profiles, *args, make_recognizer=make_recognizer))
        return
    if mode == "name":
        from engine import Engine
        engine=Engine(root, profiles)
        sync_directory(engine,profiles)
        engine.reset(args[0])
        result=engine.name_or_merge(args[0],args[1],args[2],target=args[3] if len(args)>3 else None)
        emit(result)
        return
    import numpy as np
    session = Session(root, profiles, args[0], float(args[1]))
    emit({"type":"ready"})
    for line in sys.stdin:
        request = json.loads(line)
        if request["cmd"] == "finish":
            session.finish()
            emit({"type":"finished"})
            return
        if request["cmd"] == "name":
            try:
                if session.voice is None:
                    raise ValueError("本场声纹处理已暂停")
                sync_directory(session.voice,profiles)
                emit(session.voice.name_or_merge(args[0],request["source"],request["name"],target=request.get("target")))
            except (OSError, ValueError, TypeError, KeyError) as error:
                emit({"type":"identityError","message":str(error)})
        else:
            samples = np.frombuffer(base64.b64decode(request["pcm"],validate=True), dtype="<f4")
            if not 0 < len(samples) <= 16000 or not np.all(np.isfinite(samples)):
                raise ValueError("Invalid audio")
            session.push(samples)
            emit({"type":"ack"})

if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        emit({"type":"error","message":str(error)})
        sys.exit(1)
