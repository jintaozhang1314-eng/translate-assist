"""Identity anchored tracking with a bounded, identity checked continuity path."""
import numpy as np


def norm(value):
    value = np.asarray(value, np.float32)
    return value / max(1e-8, np.linalg.norm(value))


def overlap(a, b):
    area = lambda box: np.maximum(0, box[2:] - box[:2]).prod()
    intersection = np.maximum(0, np.minimum(a[2:], b[2:]) - np.maximum(a[:2], b[:2])).prod()
    return float(intersection / max(1, area(a) + area(b) - intersection))


class TargetTracker:
    def __init__(self, anchor=None):
        self.anchor = norm(anchor) if anchor is not None else None
        self.recent = None
        self.box = None
        self.misses = 0
        self.reason = 'no_face'
        self.thumbnail = None

    def choose(self, faces, embedding, fps, image=None, single_subject=False):
        cut = False
        if image is not None:
            import cv2
            thumbnail = cv2.resize(image, (32, 32)).astype('float32')
            cut = self.thumbnail is not None and np.abs(thumbnail-self.thumbnail).mean() > 255*.25
            self.thumbnail = thumbnail
        if cut:
            self.recent = None
            self.box = None
        self.misses += 1
        if not faces:
            self.reason = 'no_face'
            return None
        if single_subject:
            if len(faces) != 1:
                self.reason = 'ambiguous'
                return None
            face = faces[0]
            if self.anchor is None:
                self.anchor = norm(embedding(face))
            self.box = face['box'].copy()
            self.misses = 0
            self.reason = 'selected'
            return face
        if self.anchor is None:
            area = lambda f: np.maximum(0, f['box'][2:]-f['box'][:2]).prod()
            ordered = sorted(faces, key=area, reverse=True)
            if len(ordered) > 1 and area(ordered[0]) < area(ordered[1])*1.8:
                self.reason = 'ambiguous'
                return None
            face = ordered[0]
            vector = norm(embedding(face))
            self.anchor = vector.copy()
        else:
            candidates = [(float(norm(vector := embedding(face)) @ self.anchor), face, norm(vector)) for face in faces]
            candidates.sort(key=lambda item: item[0], reverse=True)
            score, face, vector = candidates[0]
            if len(candidates) > 1 and score-candidates[1][0] < .08:
                self.reason = 'ambiguous'
                return None
            if score < .35:
                # A pose change can differ from frame 1 while matching the recent identity.
                # Never bridge a cut, long gap, multiple subjects or unrelated embedding.
                continuous = (len(faces) == 1 and self.recent is not None and self.box is not None
                              and self.misses <= max(1, fps//3) and score >= .15
                              and overlap(face['box'], self.box) >= .4
                              and float(vector @ self.recent) >= .5)
                if not continuous:
                    self.reason = 'identity'
                    return None
        self.recent = vector.copy() if self.recent is None else norm(self.recent*.5+vector*.5)
        self.box = face['box'].copy()
        self.misses = 0
        self.reason = 'selected'
        return face
