"""Local neural speaker verification and overlap detection. No network access.
Segmentation powerset mapping follows k2-fsa/sherpa-onnx's MIT example.
"""
import copy
import base64
import hashlib
import json
import math
import os
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import contextmanager
from pathlib import Path

import numpy as np
import onnxruntime as ort
import sherpa_onnx
import soundfile as sf
from scipy.signal import resample_poly

RATE = 16000
MAPPING = np.array([[0,0,0],[1,0,0],[0,1,0],[0,0,1],[1,1,0],[1,0,1],[0,1,1]], dtype=np.int8)


def unit(value):
    value = np.asarray(value, dtype=np.float32)
    norm = float(np.linalg.norm(value))
    if norm < 1e-8 or not np.isfinite(value).all():
        raise ValueError('声纹样本无效，请等待更清晰的单人发言后标记。')
    return value / norm


def speaker_similarity(vector, exemplars):
    """Balance the closest recording with agreement across the speaker's samples."""
    centroid = unit(np.mean(exemplars, axis=0))
    closest = max(float(vector @ sample) for sample in exemplars)
    return .7 * closest + .3 * float(vector @ centroid)


@contextmanager
def open_audio(path):
    try:
        source = sf.SoundFile(path)
    except sf.LibsndfileError:
        if sys.platform != 'darwin' or Path(path).suffix.lower() != '.caf':
            raise
        # Core Audio can read an open-ended final CAF data chunk after a crash.
        # Some libsndfile versions reject that valid layout. Work on a local
        # disposable copy so the retained meeting audio stays byte-for-byte intact.
        with tempfile.TemporaryDirectory() as directory:
            decoded = str(Path(directory) / 'decoded.wav')
            subprocess.run(['/usr/bin/afconvert', '-f', 'WAVE', '-d', 'LEF32@16000',
                            os.fspath(path), decoded], check=True, capture_output=True)
            with sf.SoundFile(decoded) as source:
                yield source
        return
    with source:
        yield source


def read_mono(source, frames=-1):
    data = source.read(frames, dtype='float32', always_2d=True).mean(axis=1)
    rate = source.samplerate
    if data.size and rate != RATE:
        divisor = math.gcd(rate, RATE)
        data = resample_poly(data, RATE // divisor, rate // divisor)
    return np.ascontiguousarray(data, dtype=np.float32)


def audio(path):
    with open_audio(path) as source:
        return read_mono(source)


def replay_chunks(path):
    with open_audio(path) as source:
        rate = source.samplerate
        # Decode bounded blocks even for hours of multichannel lossless audio.
        # Whole seconds of context preserve the filter phase and samples at
        # block edges when resampling; never insert silence between packets.
        padding = rate if rate != RATE else 0
        block_frames = 10 * rate
        for start in range(0, source.frames, block_frames):
            end = min(start + block_frames, source.frames)
            left = max(0, start - padding)
            source.seek(left)
            decoded = read_mono(source, min(end + padding, source.frames) - left)
            offset = (start - left) * RATE // rate
            count = ((end - start) * RATE + rate - 1) // rate
            block = decoded[offset:offset + count]
            if len(block) != count:
                raise ValueError('录音未能完整读取。')
            for pos in range(0, count, RATE):
                yield block[pos:pos + RATE]


def runs(mask):
    padded = np.pad(mask.astype(np.int8), (1,1))
    edges = np.diff(padded)
    return list(zip(np.where(edges == 1)[0], np.where(edges == -1)[0]))


class Engine:
    def __init__(self, root, profiles):
        root = Path(root)
        options = ort.SessionOptions()
        options.intra_op_num_threads = 2
        options.inter_op_num_threads = 1
        self.seg = ort.InferenceSession(str(root / 'sherpa-onnx-pyannote-segmentation-3-0/model.onnx'), options, providers=['CPUExecutionProvider'])
        meta = self.seg.get_modelmeta().custom_metadata_map
        self.window = int(meta['window_size'])
        self.shift = int(meta['receptive_field_shift'])
        self.field = int(meta['receptive_field_size'])
        model = root / 'embedding.onnx'
        self.model_id = hashlib.sha256(model.read_bytes()).hexdigest()
        config = sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(model), num_threads=2, provider='cpu')
        if not config.validate(): raise ValueError('声纹模型配置无效。')
        self.extractor = sherpa_onnx.SpeakerEmbeddingExtractor(config)
        self.path = Path(profiles)
        self.profiles = []
        self.sessions = {}
        self.profile_aliases = {}
        if self.path.exists():
            saved = json.loads(self.path.read_text())
            if saved.get('model') != self.model_id: raise ValueError('声纹模型已变化，请迁移或重新确认声纹。')
            self.profiles = saved['profiles']
            self.sessions = saved.get('sessions',{})
            self.profile_aliases = saved.get('profileAliases',{})
        self.reset()

    def reset(self, meeting_id='temporary', observation_offset=0):
        self.buffer = np.zeros(0, np.float32)
        self.total = 0
        self.last_inference = 0
        self.previous_window_end = 0
        self.last_saved = 0
        self.observation_offset = observation_offset
        self.meeting_id = meeting_id
        self.bank = self.sessions.setdefault(meeting_id,{'clusters':[], 'aliases':{}, 'history':[]})
        self.unknown = self.bank['clusters']
        self.recent_regions = {}
        self.pending_candidates = []
        self.recent_turns = []
        self.confirmed_candidates = []

    def canonical(self, identity, bank=None):
        bank = bank or self.bank
        seen = set()
        while (identity in bank['aliases'] or identity in self.profile_aliases) and identity not in seen:
            seen.add(identity); identity = bank['aliases'].get(identity,self.profile_aliases.get(identity))
        return identity

    def profile_vectors(self, profile):
        return [unit(v) for v in (profile.get('exemplars') or ([profile['embedding']] if profile.get('embedding') else []))]

    def label(self, identity):
        identity = self.canonical(identity)
        for p in self.profiles:
            if p['id'] == identity: return p['name']
        for c in self.unknown:
            if c['id'] == identity: return f"说话人 {c['number']}"
        return '未知说话人'

    def roster(self):
        return [{k:p[k] for k in ('id','name','seconds')} for p in self.profiles]

    def apply_directory(self, names, aliases):
        """Replay explicit, ID-based contact edits from the desktop library."""
        def stable(identity):
            return isinstance(identity,str) and identity and identity != 'unknown' and not identity.startswith(('guest','split:','manual:','name:'))
        if not isinstance(names,dict) or not isinstance(aliases,dict):
            raise ValueError('人员目录格式错误。')
        if any(not stable(i) or not isinstance(n,str) or not n.strip() or len(n)>60 for i,n in names.items()):
            raise ValueError('人员名称或身份无效。')
        profiles = {p['id']:p for p in self.profiles}
        redirects = dict(self.profile_aliases, **aliases)
        targets = {}
        for source, dest in aliases.items():
            if not stable(source) or not stable(dest): raise ValueError('无效的人员合并。')
            seen = {source}
            while dest in redirects:
                if dest in seen: raise ValueError('人员合并包含循环。')
                seen.add(dest); dest = redirects[dest]
            if dest not in names and dest not in profiles: raise ValueError('保留的参会人不存在。')
            targets[source] = dest
        updates = {i:name.strip() for i,name in names.items() if i not in redirects and profiles.get(i,{}).get('name') != name.strip()}
        targets = {s:t for s,t in targets.items() if self.profile_aliases.get(s) != t or s in profiles}
        if not updates and not targets: return self.roster()
        before = copy.deepcopy((self.profiles,self.profile_aliases,self.sessions))
        try:
            for identity, name in updates.items():
                if identity in profiles: profiles[identity]['name'] = name
                else:
                    profile = {'id':identity,'name':name,'seconds':0,'exemplars':[],'quarantined':[],'origins':[]}
                    self.profiles.append(profile); profiles[identity] = profile
            for source, target in targets.items():
                old = profiles.get(source)
                if old:
                    kept = profiles[target]
                    anchor = self.profile_vectors(kept)
                    accepted = []
                    for i,vector in enumerate(self.profile_vectors(old)):
                        sample = {'id':f'directory:{source}:{i}','seconds':0,'embedding':vector.tolist()}
                        if anchor and max(float(vector@v) for v in anchor) < .4:
                            kept.setdefault('quarantined',[]).append(sample)
                        else: accepted.append(sample)
                    if accepted:
                        self.learn_profile(kept,accepted)
                        kept['seconds'] += old.get('seconds',0) * len(accepted) / max(1,len(self.profile_vectors(old)))
                    kept.setdefault('quarantined',[]).extend(old.get('quarantined',[]))
                    kept.setdefault('origins',[]).extend(old.get('origins',[]))
                    self.profiles.remove(old)
                self.profile_aliases[source] = target
            modified = set(updates) | set(targets) | set(targets.values())
            for bank in self.sessions.values():
                bank['history'] = [edit for edit in bank.get('history',[]) if not modified.intersection((edit.get('source'),edit.get('target')))]
            self.save()
        except Exception:
            self.profiles,self.profile_aliases,self.sessions = before
            self.bank = self.sessions[self.meeting_id]; self.unknown = self.bank['clusters']
            raise
        return self.roster()

    def save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        tmp = self.path.with_suffix('.tmp')
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd,'w') as f: json.dump({'model':self.model_id,'profiles':self.profiles,'sessions':self.sessions,'profileAliases':self.profile_aliases},f)
        os.replace(tmp,self.path)
        os.chmod(self.path,0o600)

    def embedding(self, samples):
        if len(samples) < int(.8 * RATE): return None
        stream = self.extractor.create_stream()
        stream.accept_waveform(sample_rate=RATE, waveform=np.ascontiguousarray(samples,np.float32))
        stream.input_finished()
        if not self.extractor.is_ready(stream): return None
        return unit(self.extractor.compute(stream))

    def segment(self, samples):
        valid = len(samples)
        x = np.pad(samples,(0,max(0,self.window-valid)))[:self.window]
        out = self.seg.run(None,{self.seg.get_inputs()[0].name:x.reshape(1,1,-1).astype(np.float32)})[0][0]
        probabilities = np.exp(out - np.max(out,axis=1,keepdims=True))
        probabilities /= probabilities.sum(axis=1,keepdims=True)
        classes = probabilities.argmax(axis=1)
        labels = MAPPING[classes]
        speech = (1-probabilities[:,0]) > .6
        pair_probability = probabilities[:,4:].sum(axis=1)
        overlap = (pair_probability > .55) & (labels.sum(axis=1) >= 2)
        labels[~speech] = 0
        frames = min(len(labels), max(0,int((valid-self.field/2)/self.shift)))
        labels, overlap = labels[:frames], overlap[:frames]
        # Ignore isolated neural spikes shorter than 200 ms, not all short speech.
        for a,b in runs(overlap):
            if (b-a)*self.shift/RATE < .2: overlap[a:b] = False
        # A confirmed interruption often fades at either edge. Follow the same
        # pair while it remains the most probable class, without triggering
        # a new interruption from weak evidence or changing speaker identities.
        for pair in (4,5,6):
            edges = (classes[:frames] == pair) & (pair_probability[:frames] >= .40)
            for start,end in runs(edges):
                if overlap[start:end].any(): overlap[start:end] = True
        return labels, overlap, probabilities[:frames]

    def isolated(self, samples, labels, track, probabilities=None):
        mask = (labels[:,track] == 1) & (labels.sum(axis=1) == 1)
        if probabilities is not None: mask &= (probabilities[:,4:].sum(axis=1)<.2) & ((1-probabilities[:,0])>.8)
        pieces = []
        for a,b in runs(mask):
            start = max(0,int(a*self.shift+self.field/2))
            end = min(len(samples),int(b*self.shift+self.field/2))
            if end-start >= int(.25*RATE): pieces.append(samples[start:end])
        return np.concatenate(pieces) if pieces else np.zeros(0,np.float32)

    @staticmethod
    def region_overlap(left, right):
        return sum(max(0, min(b,d)-max(a,c)) for a,b in left for c,d in right)

    @staticmethod
    def region_seconds(regions):
        return sum(b-a for a,b in regions)

    def coalesce_anonymous(self):
        # Only combine independently supported anonymous clusters. Human-confirmed
        # identities and named profiles are never silently merged.
        active = [c for c in self.unknown if c['id'].startswith('guest-') and not c.get('confirmed')
                  and self.canonical(c['id']) == c['id'] and len(c['samples']) >= 3
                  and self.region_seconds(c['coverage']) >= 5]
        for i,left in enumerate(active):
            if self.canonical(left['id']) != left['id']: continue
            a = np.array([unit(o['embedding']) for o in left['samples']])
            for right in active[i+1:]:
                if self.canonical(right['id']) != right['id']: continue
                pair = sorted([left['id'],right['id']])
                if any(sorted(set(self.canonical(x) for x in link)) == pair for link in self.bank.get('cannotLinks',[])): continue
                b = np.array([unit(o['embedding']) for o in right['samples']])
                if float(unit(a.mean(axis=0)) @ unit(b.mean(axis=0))) < .88: continue
                cross = a @ b.T
                if min(float(np.quantile(cross.max(axis=1),.25)),float(np.quantile(cross.max(axis=0),.25))) < .80: continue
                self.bank['aliases'][right['id']] = left['id']
                merged = sorted(left['coverage']+right['coverage'])
                coverage = []
                for start,end in merged:
                    if coverage and start <= coverage[-1][1]: coverage[-1][1] = max(coverage[-1][1],end)
                    else: coverage.append([start,end])
                left['coverage'] = coverage
                merged_samples = left['samples'] + right['samples']
                left['samples'] = merged_samples if len(merged_samples)<=20 else [merged_samples[0]]+merged_samples[-19:]
                # Future windows should also recognise the just-resolved track.
                if right['id'] in self.recent_regions: self.recent_regions[left['id']] = self.recent_regions[right['id']]
                a = np.array([unit(o['embedding']) for o in left['samples']])

    def accept_cluster(self, cluster, vector, seconds, regions, score):
        self.last_match_source = cluster['id']
        self.recent_regions[self.canonical(cluster['id'])] = regions or []
        observation = self.add_observation(cluster,vector,seconds,regions)
        identity = self.canonical(cluster['id'])
        profile = next((p for p in self.profiles if p['id']==identity),None)
        if cluster.get('confirmed') and observation and profile and score>=.80:
            self.learn_profile(profile,[observation])
        identity = self.canonical(cluster['id'])
        return (identity,self.label(identity),score)

    def corroborate_candidate(self, vector, regions):
        now = max(b for _,b in regions)
        self.pending_candidates = [p for p in self.pending_candidates if now-p['last'] <= 20]
        similar = [(float(vector @ p['vector']),p) for p in self.pending_candidates]
        similarity, pending = max(similar, key=lambda item:item[0], default=(-1,None))
        if similarity < .75:
            self.pending_candidates.append({'vector':vector,'regions':regions,'last':now})
            self.pending_candidates = self.pending_candidates[-10:]
            return None
        # Sliding windows revisit the same audio. Require a genuinely new
        # stretch of speech, and retain the first independent voice sample.
        fresh = self.region_seconds(regions)-self.region_overlap(regions,pending['regions'])
        if fresh < .55 or self.region_seconds(pending['regions']) + fresh < 2.4:
            return None
        self.pending_candidates = [p for p in self.pending_candidates if p is not pending]
        return pending

    def match(self, vector, seconds=0, regions=None, simultaneous_ids=(), distinct_ids=()):
        self.last_match_source = 'unknown'
        if vector is None or (regions is not None and seconds < 1.2): return ('unknown','未知说话人',0.0)
        grouped = {}
        excluded_score = -1
        for c in self.unknown:
            vectors = [unit(v['embedding']) for v in c['samples']]
            if not vectors: continue
            score = speaker_similarity(vector, vectors)
            identity = self.canonical(c['id'])
            if identity in distinct_ids:
                excluded_score = max(excluded_score, score)
                continue
            if identity not in grouped or score>grouped[identity][0]: grouped[identity] = (score,c)
        # The same clean audio reappears in successive 10 s sliding windows.
        # Use its absolute time overlap as continuity evidence, not as new people.
        if regions:
            shared = sorted([(self.region_overlap(regions,self.recent_regions.get(identity,[])),score,c)
                             for identity,(score,c) in grouped.items()],key=lambda x:x[0],reverse=True)
            if shared and shared[0][0]>=.8 and shared[0][1]>=.55 and (len(shared)==1 or shared[0][0]-shared[1][0]>=.4):
                _,score,c = shared[0]
                if self.canonical(c['id']) in simultaneous_ids: return ('unknown','未知说话人',0.0)
                return self.accept_cluster(c,vector,seconds,regions,score)
        # Naming a cluster must not give it priority over stronger anonymous
        # meeting voices. Compare identities across both banks, counting a
        # named cluster and its saved exemplars as evidence for one person.
        profile_scores = {}
        for p in self.profiles:
            if self.canonical(p['id']) != p['id']: continue
            # A profile created solely from this meeting contains the same
            # observations as its local cluster. Naming alone is not new
            # acoustic evidence for applying the looser saved-person threshold.
            origins = p.get('origins',[])
            if origins and all(origin.get('meeting') == self.meeting_id for origin in origins) and p['id'] in grouped:
                continue
            vectors = self.profile_vectors(p)
            if vectors:
                score = speaker_similarity(vector, vectors)
                if p['id'] in distinct_ids:
                    excluded_score = max(excluded_score, score)
                else:
                    profile_scores[p['id']] = score
        scores = {identity:score for identity,(score,_) in grouped.items()}
        for identity,score in profile_scores.items():
            scores[identity] = max(scores.get(identity,-1),score)
        ranked = sorted(scores,key=scores.get,reverse=True)
        best = scores[ranked[0]] if ranked else -1
        if ranked:
            identity = ranked[0]
            local_score, cluster = grouped.get(identity,(-1,None))
            saved_score = profile_scores.get(identity,-1)
            evidence = max(local_score if local_score >= .72 else -1, saved_score if saved_score >= .62 else -1)
            runner_up = scores[ranked[1]] if len(ranked)>1 else -1
            if evidence >= 0 and evidence-runner_up >= .08:
                if identity in simultaneous_ids: return ('unknown','未知说话人',0.0)
                if cluster is None:
                    cluster = next((c for c in self.unknown if self.canonical(c['id'])==identity),None)
                if cluster is None:
                    # Keep the recording's source ID distinct from the saved
                    # person, so a later local correction can target this voice.
                    cluster = self.new_cluster()
                    self.bank['aliases'][cluster['id']] = identity
                return self.accept_cluster(cluster,vector,seconds,regions,evidence)
        if seconds < 1.2:
            return ('unknown','未知说话人',max(0,best))
        # A contrast with A establishes nothing about a different local
        # speaker B. Keep plausible but uncertain local matches unresolved.
        plausible_local = any(score >= .60 for score,_ in grouped.values())
        if best >= .60 and (plausible_local or not distinct_ids or best >= .72 or not regions):
            return ('unknown','未知说话人',best)
        pending = None
        # Keep the original immediate discovery path for a sufficiently
        # long voice that is clearly dissimilar to every existing identity.
        disputed = distinct_ids and max(best, excluded_score) >= .60
        if regions and (seconds < 2.4 or disputed):
            pending = self.corroborate_candidate(vector,regions)
            if pending is None:
                return ('unknown','未知说话人',max(0,best))
        cluster = self.new_cluster()
        if pending:
            self.add_observation(cluster,pending['vector'],self.region_seconds(pending['regions']),pending['regions'])
            self.remember_confirmed_candidate(cluster, pending, vector)
        return self.accept_cluster(cluster,vector,seconds,regions,0.0)

    def new_cluster(self):
        number = max([c['number'] for c in self.unknown] or [0])+1
        while any(p['name']==f'说话人 {number}' for p in self.profiles): number += 1
        c = {'id':'guest-'+str(uuid.uuid4()),'number':number,'samples':[], 'coverage':[]}
        self.unknown.append(c)
        return c

    def add_observation(self, cluster, vector, seconds, regions):
        if seconds < 1.2: return
        regions = regions or []
        # Repeated sliding windows must not inflate enrollment duration.
        new_seconds = 0
        for start,end in regions:
            remaining = [(start,end)]
            for old_start,old_end in cluster['coverage']:
                pieces = []
                for a,b in remaining:
                    if old_end <= a or old_start >= b: pieces.append((a,b))
                    else:
                        if a < old_start: pieces.append((a,old_start))
                        if b > old_end: pieces.append((old_end,b))
                remaining = pieces
            new_seconds += sum(b-a for a,b in remaining)
        if cluster['samples'] and new_seconds < .8: return
        observation = {'id':str(uuid.uuid4()),'embedding':vector.tolist(),'seconds':round(new_seconds if regions else seconds,3),'regions':regions}
        cluster['samples'].append(observation)
        cluster['samples'] = cluster['samples'][-12:]
        coverage = sorted(cluster['coverage']+regions)
        merged = []
        for a,b in coverage:
            if merged and a <= merged[-1][1]: merged[-1][1] = max(merged[-1][1],b)
            else: merged.append([a,b])
        cluster['coverage'] = merged
        return observation

    def learn_profile(self, profile, observations):
        templates = profile.get('exemplars') or ([profile['embedding']] if profile.get('embedding') else [])
        anchor = copy.deepcopy(templates[0]) if templates else None
        learned = set(profile.get('learned',[]))
        fresh = [o for o in observations if o.get('id') not in learned]
        vectors = self.profile_vectors(profile)+[unit(o['embedding']) for o in fresh]
        profile['exemplars'] = [v.tolist() for v in (vectors if len(vectors)<=20 else [vectors[0]]+vectors[-19:])]
        if anchor is not None and profile['exemplars']: profile['exemplars'][0] = anchor
        profile['embedding'] = unit(np.mean(vectors,axis=0)).tolist() if vectors else None
        profile['seconds'] = round(profile.get('seconds',0)+sum(o['seconds'] for o in fresh),3)
        profile['learned'] = (list(learned)+[o.get('id') for o in fresh])[-200:]

    def identity_names(self, bank):
        names = {c['id']:f"说话人 {c['number']}" for c in bank['clusters'] if self.canonical(c['id'],bank)==c['id']}
        names.update({p['id']:p['name'] for p in self.profiles})
        return names

    def snapshot_action(self, bank, target_id, source_id):
        before = next((copy.deepcopy(p) for p in self.profiles if p['id']==target_id),None)
        bank['history'].append({'aliases':dict(bank['aliases']),'target':target_id,'before':before,'source':source_id,'globalSourceAlias':self.profile_aliases.get(source_id),'beforeSource':next((copy.deepcopy(p) for p in self.profiles if p['id']==source_id),None),'clusters':copy.deepcopy(bank['clusters'])})
        bank['history'] = bank['history'][-10:]

    def name_or_merge(self, meeting_id, source, name='', target=None, new_person=False):
        bank = self.sessions.get(meeting_id)
        if not bank: raise ValueError('尚未采集到声纹，请先让参会者正常发言。')
        raw_source = source
        source = self.canonical(source,bank)
        cluster = next((c for c in bank['clusters'] if c['id']==source or self.canonical(c['id'],bank)==source),None)
        if source == 'unknown': raise ValueError('该片段尚无可靠声纹，等待更清晰的单人发言后再标记。')
        target_cluster = None
        if target:
            target = self.canonical(target,bank)
            if target == source: raise ValueError('这两个身份已经是同一个人。')
            target_cluster = next((c for c in bank['clusters'] if c['id']==target),None)
            profile = next((p for p in self.profiles if p['id']==target),None)
            if not target_cluster and not profile: raise ValueError('目标人员不存在。')
            source_profile = next((p for p in self.profiles if p['id']==source),None)
            if source_profile and target_cluster:
                # Whichever side the user clicks, keep the established named person.
                source,target = target,source
                cluster = target_cluster; target_cluster = None; profile = source_profile
        else:
            name = name.strip()
            if not name or len(name)>60: raise ValueError('请输入 1–60 个字的姓名。')
            existing = None if new_person else next((p for p in self.profiles if p['id']==source),None)
            target = source if existing else str(uuid.uuid4())
            profile = existing
            if new_person: source = raw_source
        if not cluster and not any(p['id']==source for p in self.profiles): raise ValueError('该匿名说话人样本尚未就绪。')
        self.snapshot_action(bank,target,source)
        if target_cluster:
            baseline = [unit(v['embedding']) for v in target_cluster['samples']]
        else:
            if not profile:
                profile = {'id':target,'name':name,'seconds':0,'exemplars':[],'quarantined':[],'origins':[]}
                self.profiles.append(profile)
            if name: profile['name'] = name
            baseline = self.profile_vectors(profile)
        observations = cluster['samples'] if cluster else [dict(embedding=v.tolist(),seconds=0,regions=[]) for v in self.profile_vectors(next(p for p in self.profiles if p['id']==source))]
        accepted = []; quarantined = []
        for observation in observations:
            vector = unit(observation['embedding'])
            if baseline and max(float(vector@v) for v in baseline)<.4:
                quarantined.append(observation); continue
            accepted.append(observation)
        if target_cluster:
            target_cluster['samples'] = (target_cluster['samples']+accepted)[-12:]
            if cluster: target_cluster['coverage'] += cluster['coverage']
            target_cluster.setdefault('quarantined',[]).extend(quarantined)
        else:
            # Multiple verified exemplars preserve near/far/channel variation rather
            # than replacing the old voice with a single averaged centroid.
            self.learn_profile(profile,accepted)
            profile.setdefault('quarantined',[]).extend(quarantined)
            profile.setdefault('origins',[]).append({'meeting':meeting_id,'cluster':source})
        if source != target: bank['aliases'][source] = target
        if cluster: cluster['confirmed'] = True
        # Merging two named people is explicit: preserve the target, redirect the source.
        if not new_person and source != target and any(p['id']==source for p in self.profiles):
            self.profile_aliases[source] = target
            self.profiles = [p for p in self.profiles if p['id'] != source]
        self.save()
        return {'type':'identity','meetingID':meeting_id,'mappings':dict(self.profile_aliases,**bank['aliases']),'profiles':self.roster(),'learned':len(accepted),'quarantined':len(quarantined),'canUndo':True,'localOnly':new_person,'names':self.identity_names(bank)}

    def undo_identity(self, meeting_id):
        bank = self.sessions.get(meeting_id)
        if not bank or not bank['history']: raise ValueError('没有可撤销的标记或合并。')
        action = bank['history'].pop(); bank['aliases'] = action['aliases']; bank['clusters'] = action['clusters']
        if action.get('globalSourceAlias'): self.profile_aliases[action['source']] = action['globalSourceAlias']
        else: self.profile_aliases.pop(action['source'],None)
        if self.meeting_id == meeting_id: self.unknown = bank['clusters']; self.bank = bank
        self.profiles = [p for p in self.profiles if p['id'] != action['target']]
        if action['before']: self.profiles.append(action['before'])
        if action.get('beforeSource') and action['source'] != action['target']:
            self.profiles = [p for p in self.profiles if p['id'] != action['source']]+[action['beforeSource']]
        self.save()
        return {'type':'identity','meetingID':meeting_id,'mappings':dict(self.profile_aliases,**bank['aliases']),'profiles':self.roster(),'canUndo':bool(bank['history']),'undone':True,'names':self.identity_names(bank)}

    def infer(self, samples, offset=0):
        started = time.perf_counter()
        labels, overlap, probabilities = self.segment(samples)
        identities = [None] * 3
        sources = ['unknown'] * 3
        clean_tracks = [self.isolated(samples,labels,k,probabilities) for k in range(3)]
        # A single person cannot occupy both sides of a confirmed interruption.
        # Match the better-supported track first and leave a conflicting match
        # unknown, before it can contribute samples to that person's voiceprint.
        vectors = [self.embedding(clean) for clean in clean_tracks]
        # Different local tracks can alternate without ever talking at once.
        # Independently clean, acoustically dissimilar tracks should not both
        # inherit the same person's ID from a previous mixed sliding window.
        distinct = {(i,j) for i in range(3) for j in range(3) if i != j
                    and min(len(clean_tracks[i]),len(clean_tracks[j])) >= 1.2*RATE
                    and vectors[i] is not None and vectors[j] is not None
                    and float(vectors[i] @ vectors[j]) < .68}
        if distinct:
            banks = [[unit(o['embedding']) for o in c['samples']] for c in self.unknown if c['samples']]
            banks += [self.profile_vectors(p) for p in self.profiles if p.get('embedding') or p.get('exemplars')]
            def priority(track):
                vector = vectors[track]
                # The first sample precedes later windows that can mix both
                # turns. Use it to break competing claims on the same ID.
                score = max((.5*speaker_similarity(vector,b)+.5*float(vector@b[0]) for b in banks),default=0) if vector is not None else -1
                return (score,len(clean_tracks[track]))
            order = sorted(range(3),key=priority,reverse=True)
        else:
            order = sorted(range(3), key=lambda k: len(clean_tracks[k]), reverse=True) if overlap.any() else range(3)
        for k in order:
            clean = clean_tracks[k]
            mask = (labels[:,k] == 1) & (labels.sum(axis=1) == 1) & (probabilities[:,4:].sum(axis=1)<.2) & ((1-probabilities[:,0])>.8)
            regions = [[self.observation_offset+offset+(a*self.shift+self.field/2)/RATE,self.observation_offset+offset+(b*self.shift+self.field/2)/RATE] for a,b in runs(mask) if (b-a)*self.shift/RATE >= .25]
            simultaneous_ids = {identity[0] for other,identity in enumerate(identities)
                                if identity is not None and np.any(overlap & (labels[:,k] == 1) & (labels[:,other] == 1))}
            distinct_ids = {identity[0] for other,identity in enumerate(identities)
                            if identity is not None and identity[0]!='unknown' and (k,other) in distinct}
            identities[k] = self.match(vectors[k],len(clean)/RATE,regions,simultaneous_ids,distinct_ids)
            sources[k] = self.last_match_source
        links = self.bank.setdefault('cannotLinks',[])
        for first in range(3):
            for second in range(first+1,3):
                ids = sorted(set([self.canonical(identities[first][0]),self.canonical(identities[second][0])]))
                if len(ids)==2 and 'unknown' not in ids and np.count_nonzero((labels[:,first]==1)&(labels[:,second]==1))*self.shift/RATE>=.2 and ids not in links: links.append(ids)
        self.coalesce_anonymous()
        identities = [(self.canonical(identity),self.label(identity) if identity!='unknown' else name,score) for identity,name,score in identities]
        events = []; last = None
        for frame in range(len(labels)):
            tracks = tuple(np.where(labels[frame] == 1)[0].tolist())
            key = (tracks,bool(overlap[frame]))
            time_start = offset + (frame*self.shift+self.field/2)/RATE
            time_end = min(offset+len(samples)/RATE,time_start+self.shift/RATE)
            if not tracks: last = None; continue
            names = [identities[k][1] for k in tracks]
            ids = [identities[k][0] for k in tracks]
            score = min(identities[k][2] for k in tracks)
            if last == key and events: events[-1]['end'] = time_end
            else:
                events.append({'start':time_start,'end':time_end,'speakers':names,'speakerIDs':ids,'sourceIDs':[sources[k] for k in tracks],'confidence':round(score,4),'overlap':bool(overlap[frame])})
                last = key
        events = [e for e in events if e['end']-e['start']>=.12]
        return {'type':'turns','mappings':dict(self.profile_aliases,**self.bank['aliases']),'names':self.identity_names(self.bank),'replaceFrom':offset,'end':offset+len(samples)/RATE,'events':events,'inferenceSeconds':round(time.perf_counter()-started,4)}

    def remember_confirmed_candidate(self, cluster, pending, vector):
        # Pending observations use meeting time; outgoing turns use time since
        # the current recording started, including when a meeting is resumed.
        ranges = [(a - self.observation_offset, b - self.observation_offset) for a,b in pending['regions']]
        self.confirmed_candidates.append((cluster['id'], ranges, float(pending['vector'] @ vector)))

    def recover_initial_turn(self, turn):
        if turn['overlap'] or turn['speakerIDs'] != ['unknown']:
            return turn
        start, end = turn['start'], turn['end']
        matches = []
        for source, ranges, score in self.confirmed_candidates:
            covered = self.region_overlap([(start, end)], ranges)
            if covered > 0:
                matches.append((source, score, covered))
        if len(matches) != 1:
            return turn
        source, score, covered = matches[0]
        # Allow small shifts at a segmentation edge, never an adjacent reply.
        if end - start - covered > min(.10, .15 * (end - start)):
            return turn
        identity = self.canonical(source)
        return dict(turn, sourceIDs=[source], speakerIDs=[identity],
                    speakers=[self.label(identity)], confidence=round(score, 4))

    def publish_confirmed_turns(self, result):
        # An independent reply can confirm a pending voice after its first
        # clean observation has scrolled out of the inference window.
        boundary = result['replaceFrom']
        cutoff = (self.total - self.window) / RATE - 22
        prefix = [dict(turn, end=min(turn['end'], boundary)) for turn in self.recent_turns
                  if turn['start'] < boundary and turn['end'] > cutoff]
        self.confirmed_candidates = [entry for entry in self.confirmed_candidates if entry[1][-1][1] > cutoff]
        current = result['events']
        if self.confirmed_candidates:
            revised = [self.recover_initial_turn(turn) for turn in prefix]
            current = [self.recover_initial_turn(turn) for turn in current]
            first = next((i for i,(old,new) in enumerate(zip(prefix,revised)) if old is not new),len(prefix))
            if first < len(prefix):
                result['replaceFrom'] = revised[first]['start']
            result['events'] = revised[first:] + current
            prefix = revised
        self.recent_turns = prefix + current
        return result

    def infer_buffer(self):
        start = self.total - len(self.buffer)
        result = self.infer(self.buffer, start / RATE)
        # The very left edge has lost all preceding acoustic context. For that
        # second, keep the earlier window's estimate if it actually covered it.
        if start > 0 and self.previous_window_end > start:
            boundary = min(start + RATE, self.previous_window_end) / RATE
            result['replaceFrom'] = boundary
            result['events'] = [dict(event, start=max(event['start'], boundary))
                                for event in result['events'] if event['end'] > boundary]
        self.previous_window_end = self.total
        return self.publish_confirmed_turns(result)

    def push(self, samples, rate):
        if rate != RATE:
            divisor = math.gcd(rate,RATE); samples = resample_poly(samples,RATE//divisor,rate//divisor)
        self.buffer = np.concatenate([self.buffer,samples])[-self.window:]
        self.total += len(samples)
        if self.total-self.last_inference < 2*RATE: return None
        self.last_inference = self.total
        result = self.infer_buffer()
        if time.monotonic()-self.last_saved > 10:
            self.save(); self.last_saved = time.monotonic()
        return result


def main():
    engine = Engine(sys.argv[1],sys.argv[2])
    print(json.dumps({'type':'ready','profiles':engine.roster()}),flush=True)
    for line in sys.stdin:
        request = {}
        try:
            request = json.loads(line)
            command = request['command']
            if command == 'audio':
                result = engine.push(np.frombuffer(base64.b64decode(request['pcm']),dtype='<f4'),int(request['rate']))
            elif command == 'reset': engine.reset(request.get('meetingID',request.get('sessionID','temporary')),request.get('offset',0)); result = {'type':'reset'}
            elif command == 'flush':
                result = engine.infer_buffer() if len(engine.buffer) else {'type':'flushed'}
                engine.save()
            elif command == 'replay':
                if request.get('rebuild'):
                    bank = engine.sessions.get(request['meetingID'])
                    if bank:
                        named = {p['id'] for p in engine.profiles}
                        keep = [c for c in bank['clusters'] if c.get('confirmed') or engine.canonical(c['id'],bank) in named]
                        aliases = {source:target for source,target in bank['aliases'].items() if engine.canonical(target,bank) in named}
                        bank['clusters'] = keep; bank['aliases'] = aliases
                        bank['algorithmVersion'] = 2
                engine.reset(request['meetingID'])
                for path in request['paths']:
                    for samples in replay_chunks(path):
                        update = engine.push(samples,RATE)
                        if update:
                            update['sessionID'] = request['sessionID']
                            print(json.dumps(update,ensure_ascii=False),flush=True)
                if len(engine.buffer):
                    update = engine.infer_buffer()
                    update['sessionID'] = request['sessionID']
                    print(json.dumps(update,ensure_ascii=False),flush=True)
                engine.save()
                result = {'type':'replayed','meetingID':request['meetingID'],'sessionID':request['sessionID']}
            elif command == 'contact':
                name = request['name'].strip()
                if not name or len(name)>60: raise ValueError('请输入有效姓名。')
                engine.sessions.setdefault(request['meetingID'],{'clusters':[],'aliases':{},'history':[]})
                person = {'id':str(uuid.uuid4()),'name':name,'seconds':0,'exemplars':[],'quarantined':[],'origins':[]}
                engine.profiles.append(person); engine.save()
                result = {'type':'contact','meetingID':request['meetingID'],'personID':person['id'],'personName':name,'profiles':engine.roster()}
            elif command == 'directory':
                result = {'type':'profiles','profiles':engine.apply_directory(request['names'],request['aliases'])}
            elif command == 'label':
                result = engine.name_or_merge(request['meetingID'],request['source'],request.get('name',''),request.get('target'),request.get('newPerson',False))
            elif command == 'undo': result = engine.undo_identity(request['meetingID'])
            elif command == 'delete':
                engine.profiles = [p for p in engine.profiles if p['id'] != request['id']]; engine.save()
                result = {'type':'profiles','profiles':engine.roster()}
            else: raise ValueError('未知声纹命令。')
            if result is not None:
                if 'requestID' in request: result['requestID'] = request['requestID']
                if 'sessionID' in request: result['sessionID'] = request['sessionID']
                print(json.dumps(result,ensure_ascii=False),flush=True)
        except Exception as error:
            print(json.dumps({'type':'error','message':str(error),'requestID':request.get('requestID')}),flush=True)

if __name__ == '__main__':
    main()
