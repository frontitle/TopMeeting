"""Logic regressions for runaway online identity creation; no model or private audio."""
import copy
import numpy as np
from engine import Engine, RATE, unit


def cluster(identity,vector,number,regions=None):
    return {'id':identity,'number':number,'samples':[{'id':identity,'embedding':vector.tolist(),'seconds':6,'regions':regions or [[0,6]]}],'coverage':regions or [[0,6]]}


def engine(clusters=None):
    e=Engine.__new__(Engine);e.profiles=[];e.profile_aliases={};e.sessions={};e.meeting_id='logic'
    e.sessions['logic']={'clusters':clusters or [],'aliases':{},'history':[]}
    e.reset('logic')
    return e

# Two near-identical anonymous candidates used to create another ID on every call.
a=unit([1,0,0]);b=unit([.99,.08,0]);query=unit([1,.03,0])
e=engine([cluster('guest-a',a,1),cluster('guest-b',b,2)])
for _ in range(1500):
    ident,_,_=e.match(query,seconds=3)
    assert ident=='unknown'
assert len(e.unknown)==2

# One atypical sample must not make another speaker match the entire cluster.
usual = unit([.2,.98,0])
outlier = unit([.78,.63,0])
mixed = cluster('guest-mixed',usual,1)
mixed['samples'] = [dict(mixed['samples'][0]) for _ in range(6)]
mixed['samples'].append(dict(mixed['samples'][0],embedding=outlier.tolist()))
mixed_engine = engine([mixed])
assert mixed_engine.match(a,3,[[10,13]])[0] == 'unknown'
assert len(mixed_engine.unknown) == 1 and len(mixed['samples']) == 7

# Repeated absolute audio time supplies continuity, even when the ranking is tied.
e.recent_regions={'guest-a':[[0,6]],'guest-b':[[10,16]]}
assert e.match(query,3,[[1,4]])[0]=='guest-a'
assert len(e.unknown)==2

# Both tracks of a real interruption sometimes match the same voiceprint.
# Reject the second claim even if its vector or the sliding time anchor matches.
e=engine([cluster('guest-a',a,1)])
prior=copy.deepcopy(e.unknown)
assert e.match(a,3,[[10,13]],{'guest-a'})[0]=='unknown'
e.recent_regions={'guest-a':[[10,13]]}
assert e.match(a,3,[[10,13]],{'guest-a'})[0]=='unknown'
e.profiles=[{'id':'person-a','name':'A','exemplars':[a.tolist()],'seconds':6}]
e.bank['aliases']['guest-a']='person-a'
e.recent_regions={}
assert e.match(a,3,[[10,13]],{'person-a'})[0]=='unknown'
assert e.unknown==prior and e.last_match_source=='unknown'
assert e.match(a,3,[[10,13]])[0]=='person-a'

# Marking A used to let its saved profile (~.69) take B's near-perfect
# match. It must compete against all local voices before collecting samples.
voice_b = unit([.69,.724,0])
e=engine([cluster('guest-a',a,1),cluster('guest-b',voice_b,2)])
e.save=lambda:None
named = e.name_or_merge('logic','guest-a','A')['mappings']['guest-a']
before_a = copy.deepcopy(e.unknown[0])
assert e.match(voice_b,3,[[10,13]])[0]=='guest-b'
assert e.last_match_source=='guest-b' and e.unknown[0]==before_a
# A near tie stays unresolved, without enrolling that interval into either person.
prior=copy.deepcopy(e.unknown)
assert e.match(unit(a+voice_b),3,[[20,23]])[0]=='unknown'
assert e.last_match_source=='unknown' and e.unknown==prior
assert e.match(a,3,[[30,33]])[0]==named and e.last_match_source=='guest-a'
# Naming the only local voice cannot lower its acceptance threshold from .72
# to .62 when the saved profile was built from precisely the same evidence.
only=engine([cluster('guest-a',a,1)])
only.save=lambda:None
assert only.match(voice_b,3,[[10,13]])[0]=='unknown'
only.name_or_merge('logic','guest-a','A')
assert only.match(voice_b,3,[[10,13]])[0]=='unknown'
# A saved voice in a fresh meeting gets a local source that can be relabelled
# independently of the person's global UUID. Old direct-profile sources still work.
e.reset('new-meeting')
assert e.match(a,3,[[0,3]])[0]==named
new_source=e.last_match_source
assert new_source.startswith('guest-') and e.canonical(new_source)==named
assert e.match(a,3,[[10,13]])[0]==named and e.last_match_source==new_source
assert len(e.unknown)==1
e.reset('old-meeting')
e.unknown.append(cluster(named,a,1))
assert e.match(a,3,[[10,13]])[0]==named and e.last_match_source==named

# Replay two model tracks with a confirmed 400 ms intersection and the same
# peak embedding. The longer isolated track retains its ID regardless of index.
e=engine([cluster('guest-a',a,1)])
e.shift=320; e.field=640; e.observation_offset=0
labels=np.zeros((325,3),np.int8)
labels[:180,1]=1
labels[160:,0]=1
both=labels.sum(axis=1)==2
probs=np.zeros((len(labels),7))
probs[both,4]=1
e.segment=lambda samples:(labels,both,probs)
e.embedding=lambda samples:a if len(samples) else None
events=e.infer(np.zeros(104640,np.float32))['events']
assert {tuple(t['speakerIDs']) for t in events if t['overlap']}=={('unknown','guest-a')}
assert events[0]['speakerIDs']==['guest-a'] and events[-1]['speakerIDs']==['unknown']

# A mixed previous window placed A and B under A. Once the segmenter
# distinguishes clean alternating tracks, their shared time must not make
# B inherit A again. Two similar historical profiles cannot identify B.
speaker_a = unit([1,0,0])
speaker_b = unit([.55,.835,0])
saved = unit([0,.78,.625])
e=engine([cluster('guest-a',speaker_a,1)])
e.profiles=[{'id':i,'name':i,'exemplars':[saved.tolist()]} for i in ('saved-1','saved-2')]
e.shift=320; e.field=640; e.observation_offset=0
e.recent_regions={'guest-a':[[0,7]]}
def alternating_window(a_frames,b_frames):
    labels=np.zeros((a_frames+b_frames,3),np.int8)
    labels[:a_frames,2]=1
    labels[a_frames:,1]=1
    e.segment=lambda _: (labels,np.zeros(len(labels),bool),np.zeros((len(labels),7)))
    e.embedding=lambda pcm: (speaker_a if pcm.mean() > 0 else speaker_b) if len(pcm) else None
    pcm = np.ones(e.field+e.shift*len(labels),np.float32)
    pcm[e.field//2+a_frames*e.shift:] = -1
    return e.infer(pcm)['events']
assert [t['speakerIDs'][0] for t in alternating_window(150,85)]==['guest-a','unknown']
assert alternating_window(150,85)[-1]['speakerIDs']==['unknown']
turns=alternating_window(150,165)
second=turns[-1]['speakerIDs'][0]
assert turns[0]['speakerIDs']==['guest-a'] and second not in ('guest-a','unknown','saved-1','saved-2')
assert len(e.unknown)==2 and len(e.unknown[0]['samples'])==1
# Excluding A gives no evidence against another local speaker. Even
# repeated moderate matches to that other speaker must not create a third.
e=engine([cluster('guest-a',speaker_a,1),cluster('guest-b',saved,2)])
for i in range(4):
    assert e.match(speaker_b,2,[[5*i,5*i+2]],distinct_ids={'guest-a'})[0]=='unknown'
assert len(e.unknown)==2

# A later 10-second window should revise its overlapping predecessor only
# after one second of left context. Clip events that straddle the revision.
e=engine()
e.reset('window-edge')
e.window=10*RATE
e.save=lambda: None
def edge_inference(samples, offset):
    return {'replaceFrom':offset,'events':[
        {'start':offset,'end':offset+.5,'overlap':False},
        {'start':offset+.5,'end':offset+len(samples)/RATE,'overlap':True}]}
e.infer=edge_inference
pcm=np.zeros(2*RATE,np.float32)
for _ in range(5):
    assert e.push(pcm,RATE)['replaceFrom']==0
packet=e.push(pcm,RATE)
assert packet=={'replaceFrom':3,'events':[{'start':3,'end':12,'overlap':True}]}
e.push(pcm[:RATE//2],RATE)
assert e.infer_buffer()['replaceFrom']==3.5
# A gap longer than one window, or a fresh meeting, has no old estimate to keep.
assert e.push(np.zeros(12*RATE,np.float32),RATE)['replaceFrom']==14.5
e.reset('next-meeting')
assert e.push(pcm,RATE)['replaceFrom']==0

# A second independent observation can recover an already-published first
# reply. Resume offsets, simultaneous speech, and resolved IDs are preserved.
e = engine([cluster('guest-b', b, 2)])
e.reset('logic', observation_offset=100)
e.window, e.total = 10*RATE, 12*RATE
def turn(start, end, ids, overlap=False):
    return dict(start=start, end=end, speakerIDs=ids, sourceIDs=ids, overlap=overlap)
initial = [turn(7.7, 9.5, ['unknown']), turn(9.5, 10, ['unknown','guest-b'], True),
           turn(10.2, 10.6, ['guest-b']), turn(11, 11.5, ['unknown'])]
e.publish_confirmed_turns({'replaceFrom':0, 'events':initial})
e.total = 24*RATE
e.remember_confirmed_candidate(e.unknown[0], {'regions':[[107.72,109.49]], 'vector':b}, b)
later = turn(22, 24, ['guest-b'])
revised = e.publish_confirmed_turns({'replaceFrom':14, 'events':[later]})
assert revised['replaceFrom'] == 7.7 and revised['events'][0]['speakerIDs'] == ['guest-b']
assert revised['events'][1:] == initial[1:] + [later]
assert e.publish_confirmed_turns({'replaceFrom':15,'events':[later]})['replaceFrom'] == 15
# Re-evaluating the same part of an open window cannot lose the recovered ID.
assert e.publish_confirmed_turns({'replaceFrom':7.7, 'events':initial})['events'][0]['speakerIDs'] == ['guest-b']
e.reset('different-meeting')
assert not e.recent_turns and not e.confirmed_candidates

# Repeating the same short buffer is not independent evidence of a new speaker.
e=engine()
for _ in range(20):assert e.match(a,1.4,[[0,1.4]])[0]=='unknown'
assert len(e.unknown)==0
assert e.match(a,1.4,[[1.4,2.8]])[0]!='unknown'
assert len(e.unknown)==1

# Truly different clean voices can still increase the count; there is no cap of 3.
e=engine()
for i in range(5):
    v=np.eye(5,dtype=np.float32)[i]
    assert e.match(v,3,[[i*10,i*10+3]])[0]!='unknown'
assert len(e.unknown)==5

# High-confidence anonymous duplicate consolidation is reversible by human naming,
# and never merges two human-confirmed identities or simultaneous-speaker evidence.
left=cluster('guest-a',a,1,[[0,6]])
right=cluster('guest-b',b,2,[[10,16]])
for c in [left,right]:c['samples']=[dict(c['samples'][0],id=c['id']+str(i)) for i in range(3)]
e=engine(copy.deepcopy([left,right]));e.coalesce_anonymous();assert e.canonical('guest-b')=='guest-a'
e=engine(copy.deepcopy([left,right]));e.bank['cannotLinks']=[['guest-a','guest-b']];e.coalesce_anonymous();assert e.canonical('guest-b')=='guest-b'
e=engine(copy.deepcopy([left,right]));e.unknown[1]['confirmed']=True;e.coalesce_anonymous();assert e.canonical('guest-b')=='guest-b'
print('PASS: 1500 ambiguous observations create no new IDs; sliding-window continuity; unique-audio candidate support; no fixed participant cap; guarded anonymous consolidation')

# Global directory edits use IDs and survive duplicate names. Replaying a merge
# must not relearn samples or double count clean audio on every app launch.
directory_engine = engine()
directory_engine.save = lambda: None
directory_engine.apply_directory({'person-1':'林宁','person-2':'林宁','other':'林宁'}, {})
for identity in directory_engine.profiles[:2]:
    identity.update(exemplars=[a.tolist()],seconds=4)
directory_engine.apply_directory({'person-2':'林宁（设计）'}, {'person-1':'person-2','old-id':'person-2'})
frozen = copy.deepcopy(directory_engine.profiles)
assert directory_engine.canonical('person-1') == 'person-2'
assert directory_engine.match(a,3)[0] == 'person-2'
assert any(p['id']=='other' and p['name']=='林宁' for p in frozen)
directory_engine.apply_directory({'person-2':'林宁（设计）'}, {'person-1':'person-2','old-id':'person-2'})
assert directory_engine.profiles == frozen
try:
    directory_engine.apply_directory({}, {'person-2':'old-id'})
    raise AssertionError('Accepted an identity cycle')
except ValueError:
    pass
print('PASS directory rename, same-name independence, idempotent merge and recognition')
