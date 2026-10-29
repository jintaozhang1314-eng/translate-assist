from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import numpy as np
from tracking import TargetTracker


def face(vector, x=0):
    return {'box': np.array([x, 0, x+100, 100], np.float32), 'vector': np.array(vector, np.float32)}


def test_slow_pose_change_keeps_same_identity_over_many_frames():
    tracker = TargetTracker()
    for angle in np.linspace(0, 1.35, 1000):
        candidate = face([np.cos(angle), np.sin(angle)])
        assert tracker.choose([candidate], lambda f: f['vector'], 15) is candidate
    # The last pose has <.35 similarity with the initial anchor, but recent identity is stable.
    assert np.cos(1.35) < .35


def test_does_not_follow_unrelated_person_or_jump_or_long_gap():
    for scenario in ('unrelated', 'jump', 'gap', 'multiple', 'cut'):
        tracker = TargetTracker()
        first = face([1, 0]);tracker.choose([first], lambda f: f['vector'], 15, np.zeros((32,32,3), np.uint8))
        for angle in np.linspace(0, 1.1, 20):
            tracker.choose([face([np.cos(angle), np.sin(angle)])], lambda f: f['vector'], 15)
        candidate = face([.2, .98])
        candidates = [candidate]
        image = None
        if scenario == 'unrelated': candidate['vector'] = np.array([0, -1], np.float32)
        if scenario == 'jump': candidate['box'] += 300
        if scenario == 'gap':
            for _ in range(8): tracker.choose([], lambda f: f['vector'], 15)
        if scenario == 'multiple': candidates.append(face([0, -1], 300))
        if scenario == 'cut': image = np.full((32,32,3), 255, np.uint8)
        assert tracker.choose(candidates, lambda f: f['vector'], 15, image) is None, scenario


def test_rejection_reasons():
    tracker = TargetTracker()
    assert tracker.choose([], lambda f: f['vector'], 15) is None
    assert tracker.reason == 'no_face'
    assert tracker.choose([face([1, 0]), face([0, 1], 200)], lambda f: f['vector'], 15) is None
    assert tracker.reason == 'ambiguous'
