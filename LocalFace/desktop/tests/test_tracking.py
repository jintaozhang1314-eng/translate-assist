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


def test_single_subject_ignores_identity_variation_but_rejects_multiple_faces():
    tracker = TargetTracker()
    first = face([1, 0])
    assert tracker.choose([first], lambda f: f['vector'], 15, single_subject=True) is first
    def must_not_embed(candidate):
        raise AssertionError('Single-subject continuation should not re-identify every frame')
    for _ in range(1000):
        candidate = face([-1, 0])
        assert tracker.choose([candidate], must_not_embed, 15, single_subject=True) is candidate
    assert tracker.choose([first, face([0, 1], 200)], must_not_embed, 15, single_subject=True) is None
    assert tracker.reason == 'ambiguous'


def test_roi_redetection_preserves_screen_coordinates_without_larger_input():
    from engine import Engine
    engine = Engine.__new__(Engine)
    engine.tracker = TargetTracker([1, 0])
    engine.tracker.box = np.array([100, 100, 200, 200], np.float32)
    calls = []
    def detect(image, threshold=.65):
        calls.append((image.shape, threshold))
        if len(calls) == 1:
            return []
        return [{'box': np.array([10, 10, 50, 50], np.float32), 'points': np.ones((5,2), np.float32)*20}]
    engine.detect = detect
    found = engine.video_faces(np.zeros((400,400,3), np.uint8), True, 15)
    assert len(calls) == 2
    assert calls[1] == ((250,250,3), .55)
    assert np.array_equal(found[0]['box'], [35,35,75,75])
    assert np.all(found[0]['points'] == 45)
