"""Offline SCRFD, ArcFace, INSwapper, GFPGAN and BiSeNet inference; BGR frames."""
from pathlib import Path
import hashlib
import json
import time
import cv2
import numpy as np
import onnxruntime as ort
from diagnostics import call
from runtime import configure_dlls
from tracking import TargetTracker

ARC = np.array([[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
                [41.5493, 92.3655], [70.7299, 92.2041]], np.float32)
FFHQ = np.array([[.37691676, .46864664], [.62285697, .46912813], [.50123859, .61331904],
                 [.39308822, .72541100], [.61150205, .72490465]], np.float32) * 512


def normalize(x):
    norm = np.linalg.norm(x)
    if not np.isfinite(norm) or norm < 1e-8:
        raise ValueError('人脸特征无效')
    return x / norm


def alignment(points, size):
    dst = FFHQ.copy() if size == 512 else ARC.copy()
    if size == 128:
        dst[:, 0] += 8
    center, target = points.mean(0), dst.mean(0)
    p, q = points - center, dst - target
    denominator = (p * p).sum()
    if denominator < 1e-6:
        raise ValueError('人脸关键点无效')
    a = (p * q).sum() / denominator
    b = (p[:, 0] * q[:, 1] - p[:, 1] * q[:, 0]).sum() / denominator
    return np.array([[a, -b, target[0] - a * center[0] + b * center[1]],
                     [b, a, target[1] - b * center[0] - a * center[1]]], np.float32)


def area(box):
    return float(np.maximum(0, box[2:] - box[:2]).prod())


def iou(a, b):
    inter = float(np.maximum(0, np.minimum(a[2:], b[2:]) - np.maximum(a[:2], b[:2])).prod())
    return inter / max(1, area(a) + area(b) - inter)


def select_target(faces, reference, embed):
    # Stateless compatibility helper; video processing retains a TargetTracker instance.
    tracker = TargetTracker(reference)
    face = tracker.choose(faces, embed, 15)
    return face, tracker.anchor


class Engine:
    def __init__(self, directory, cuda=True):
        directory = Path(directory)
        manifest = json.loads((directory / 'manifest.json').read_text(encoding='utf-8'))
        for name, entry in manifest['files'].items():
            with (directory / name).open('rb') as stream:
                if hashlib.file_digest(stream, 'sha256').hexdigest() != entry['sha256']:
                    raise RuntimeError(f'模型校验失败：{name}')
        if cuda:
            configure_dlls()
            if hasattr(ort, 'preload_dlls'):
                ort.preload_dlls()
            if 'CUDAExecutionProvider' not in ort.get_available_providers():
                raise RuntimeError('未找到 CUDA。请安装 NVIDIA 驱动及 requirements.txt，禁止自动退回 CPU')
        if cuda and 'swapper-fp32.onnx' not in manifest['files']:
            raise RuntimeError('电脑 GPU 模式请先运行 .venv\\Scripts\\python.exe upgrade_precision.py，启用原始 FP32 模型')
        self.signature = hashlib.sha256((directory / 'manifest.json').read_bytes()).hexdigest()
        self.sessions = {}
        for key, name in [('detect', 'det_10g.onnx'), ('identity', 'identity-fp32.onnx' if 'identity-fp32.onnx' in manifest['files'] else 'identity-fp16.onnx'),
                          ('swap', 'swapper-fp32.onnx' if 'swapper-fp32.onnx' in manifest['files'] else 'swapper-fp16.onnx'), ('restore', 'gfpgan_1.4.onnx'),
                          ('parse', 'bisenet_resnet_34.onnx')]:
            options = ort.SessionOptions()
            options.intra_op_num_threads = 2
            options.inter_op_num_threads = 1
            options.enable_cpu_mem_arena = False
            options.enable_mem_pattern = False
            memory_mb = {'detect': 384, 'identity': 768, 'swap': 1536, 'restore': 1536, 'parse': 768}[key]
            providers = [('CUDAExecutionProvider', {'gpu_mem_limit': memory_mb * 1024 * 1024,
                          'arena_extend_strategy': 'kSameAsRequested', 'cudnn_conv_algo_search': 'DEFAULT', 'use_tf32': '0',
                          'cudnn_conv_use_max_workspace': '0'})] if cuda else ['CPUExecutionProvider']
            session = ort.InferenceSession(str(directory / name), options, providers=providers)
            if cuda and session.get_providers()[0] != 'CUDAExecutionProvider':
                raise RuntimeError(f'{key} 未成功启用 CUDA，停止处理；不会退回 CPU')
            session.disable_fallback()
            self.sessions[key] = session
        self.emap = np.fromfile(directory / 'emap.bin', dtype='<f4').reshape(512, 512)
        self.cuda = cuda
        self.reference = None
        self.latent = None
        self.previous_mask = None
        self.previous_points = None
        self.previous_box = None

    def run(self, key, inputs):
        result = call(f'{key} 模型推理', self.sessions[key].run, None, inputs)[0]
        if not np.isfinite(result).all():
            raise RuntimeError(f'{key} 输出含 NaN/Inf；已拒绝保存无效换脸结果。请确认 PC FP32 模型与 CUDA/cuDNN 环境')
        return result

    def detect(self, image, threshold=.65):
        h, w = image.shape[:2]
        scale = min(640 / w, 640 / h)
        small = cv2.resize(image, (max(1, int(w * scale)), max(1, int(h * scale))))
        padded = np.zeros((640, 640, 3), np.uint8)
        padded[:small.shape[0], :small.shape[1]] = small
        session = self.sessions['detect']
        outputs = call('detect 人脸检测模型', session.run, None, {session.get_inputs()[0].name: cv2.dnn.blobFromImage(
            padded, 1 / 128, (640, 640), (127.5, 127.5, 127.5), swapRB=True)})
        faces = []
        for level, stride in enumerate([8, 16, 32]):
            centers = (np.stack(np.mgrid[:640 // stride, :640 // stride][::-1], -1) * stride).reshape(-1, 2)
            centers = np.repeat(centers, 2, axis=0)
            scores = outputs[level].reshape(-1)
            distances = outputs[level + 3].reshape(-1, 4) * stride
            boxes = np.concatenate([centers - distances[:, :2], centers + distances[:, 2:]], 1) / scale
            points = (outputs[level + 6].reshape(-1, 5, 2) * stride + centers[:, None, :]) / scale
            for index in np.where(scores > threshold)[0]:
                box, pts = boxes[index], points[index]
                box[[0, 2]] = np.clip(box[[0, 2]], 0, w)
                box[[1, 3]] = np.clip(box[[1, 3]], 0, h)
                if area(box) > 64 and np.isfinite(pts).all():
                    faces.append({'box': box, 'points': pts.astype('float32'), 'score': float(scores[index])})
        ordered = sorted(faces, key=lambda f: f['score'], reverse=True)
        kept = []
        for face in ordered:
            if all(iou(face['box'], other['box']) < .4 for other in kept):
                kept.append(face)
        return kept

    def embedding(self, image, face):
        crop = cv2.warpAffine(image, alignment(face['points'], 112), (112, 112))
        session = self.sessions['identity']
        value = self.run('identity', {session.get_inputs()[0].name: cv2.dnn.blobFromImage(
            crop, 1 / 127.5, (112, 112), (127.5, 127.5, 127.5), swapRB=True)})
        return normalize(value.reshape(-1))

    def source(self, photo, reference=None):
        faces = sorted(self.detect(photo), key=lambda f: area(f['box']), reverse=True)
        if not faces or (len(faces) > 1 and area(faces[0]['box']) < area(faces[1]['box']) * 1.8):
            raise ValueError('照片需有清晰、单一主体人脸')
        self.latent = normalize(self.embedding(photo, faces[0])[None] @ self.emap).astype('float32')
        self.reference = np.asarray(reference, np.float32) if reference is not None else None
        self.tracker = TargetTracker(self.reference)
        self.last_reason = "no_face"
        self.previous_mask = None
        self.previous_points = None
        self.previous_box = None

    def video_faces(self, image, single, fps):
        faces = self.detect(image, .55 if single else .65)
        if single and not faces and self.tracker.box is not None and self.tracker.misses < fps:
            # Same 640x640 network input; magnify the recent region instead of increasing VRAM.
            x1, y1, x2, y2 = self.tracker.box
            cx, cy = (x1+x2)/2, (y1+y2)/2
            side = max(x2-x1, y2-y1)*2.5
            h, w = image.shape[:2]
            left, top = max(0, int(cx-side/2)), max(0, int(cy-side/2))
            right, bottom = min(w, int(cx+side/2)), min(h, int(cy+side/2))
            if right-left > 16 and bottom-top > 16:
                faces = self.detect(image[top:bottom, left:right], .55)
                for detected in faces:
                    detected['box'] += np.array([left, top, left, top], np.float32)
                    detected['points'] += np.array([left, top], np.float32)
        return faces

    def process(self, image, options):
        single = options.get('singleSubject', False)
        fps = options.get('fps', 5)
        faces = self.video_faces(image, single, fps)
        face = self.tracker.choose(faces, lambda f: self.embedding(image, f), fps, image, single_subject=single)
        self.reference = self.tracker.anchor
        self.last_reason = self.tracker.reason
        if face is None:
            self.previous_mask = None
            self.previous_points = None
            self.previous_box = None
            return image, False
        face = dict(face)
        if self.previous_points is not None and iou(face['box'], self.previous_box) > .25:
            face['points'] = face['points'] * .8 + self.previous_points * .2
        else:
            self.previous_mask = None
        self.previous_points = face['points'].copy()
        self.previous_box = face['box'].copy()
        h, w = image.shape[:2]
        matrix = alignment(face['points'], 128)
        target = cv2.warpAffine(image, matrix, (128, 128))
        swapped = self.run('swap', {'target': cv2.dnn.blobFromImage(target, 1 / 255, (128, 128), swapRB=True),
                                    'source': self.latent})[0].transpose(1, 2, 0)[:, :, ::-1] * 255
        yy, xx = np.mgrid[:128, :128]
        t = np.clip((1 - np.sqrt(((xx - 64) / 56.32) ** 2 + ((yy - 67.84) / 60.16) ** 2)) / .18, 0, 1)
        mask = (t * t * (3 - 2 * t)).astype('float32')
        inverse = cv2.invertAffineTransform(matrix)
        alpha = cv2.warpAffine(mask, inverse, (w, h))[:, :, None]
        base = np.clip(cv2.warpAffine(swapped, inverse, (w, h)) * alpha + image * (1 - alpha), 0, 255).astype('uint8')
        if not options['restore'] and not options['semanticBlend']:
            return base, True
        matrix = alignment(face['points'], 512)
        original = cv2.warpAffine(image, matrix, (512, 512)).astype('float32')
        result = cv2.warpAffine(base, matrix, (512, 512)).astype('float32')
        if options['restore']:
            value = self.run('restore', {'input': cv2.dnn.blobFromImage(result, 1 / 127.5, (512, 512),
                             (127.5, 127.5, 127.5), swapRB=True)})[0].transpose(1, 2, 0)[:, :, ::-1]
            result = np.clip((value + 1) * 127.5, 0, 255) * options['strength'] + result * (1 - options['strength'])
        yy, xx = np.mgrid[:512, :512]
        t = np.clip((1 - np.sqrt(((xx - 256) / 225.28) ** 2 + ((yy - 271.36) / 240.64) ** 2)) / .18, 0, 1)
        mask = (t * t * (3 - 2 * t)).astype('float32')
        if options['semanticBlend']:
            rgb = original[:, :, ::-1] / 255
            tensor = ((rgb - np.array([.485, .456, .406], np.float32)) / np.array([.229, .224, .225], np.float32))
            labels = self.run('parse', {'input': tensor.transpose(2, 0, 1)[None]})[0].argmax(0)
            semantic = np.isin(labels, [1, 2, 3, 4, 5, 10, 11, 12, 13]).astype('float32')
            semantic = cv2.erode(semantic, np.ones((3, 3), np.uint8))
            kernel = options['feather'] * 2 + 1
            semantic = cv2.blur(cv2.blur(semantic, (kernel, kernel)), (kernel, kernel))
            mask *= np.clip((semantic - .15) / .85, 0, 1)
        if (mask > .5).sum() < 512 * 512 / 50:
            self.last_reason = "mask"
            return image, False
        if self.previous_mask is not None:
            mask = mask * .85 + self.previous_mask * .15
        self.previous_mask = mask
        inner = mask > .85
        if inner.any():
            result = np.clip(result + np.clip((original - result)[inner].mean(0), -20, 20), 0, 255)
        alpha = cv2.warpAffine(mask, cv2.invertAffineTransform(matrix), (w, h))[:, :, None]
        output = cv2.warpAffine(result, cv2.invertAffineTransform(matrix), (w, h)) * alpha + image * (1 - alpha)
        return np.clip(output, 0, 255).astype('uint8'), True
