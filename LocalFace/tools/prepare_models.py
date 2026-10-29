#!/usr/bin/env python3
"""Fetch official research weights over verified HTTPS and prepare FP16 Android assets."""
import argparse, gc, hashlib, json, os, sys, urllib.request, zipfile, shutil, zlib
from pathlib import Path
import numpy as np
import onnx
from onnx import numpy_helper
from onnxconverter_common import float16

ROOT=Path(__file__).resolve().parents[1]
SOURCES={
 'inswapper_128.onnx':('https://github.com/deepinsight/insightface/releases/download/model-zoo/inswapper_128.onnx','e4a3f08c753cb72d04e10aa0f7dbe3deebbf39567d4ead6dce08e98aa49e16af'),
 'gfpgan_1.4.onnx':('https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/gfpgan_1.4.onnx','accc4757b26bdb89b32b4d3500d4f79c9dff97c1dd7c7104bf9dcb95e3311385'),
 'bisenet_resnet_34.onnx':('https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/bisenet_resnet_34.onnx','4a0b8c958a3c938913bd06a8365dbb3c8761afba6ecbf0d14b3b1f77eb230c96'),
 'buffalo_l.zip':('https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_l.zip','80ffe37d8a5940d59a7384c201a2a38d4741f2f3c51eef46ebb28218a7b0ca2f')}
IDENTITY_SHA='4c06341c33c2ca1f86781dab0e829f88ad5b64be9fba56e56bc9ebdefc619e43'
def digest(path):
 h=hashlib.sha256()
 with open(path,'rb') as f:
  for chunk in iter(lambda:f.read(1024*1024),b''):h.update(chunk)
 return h.hexdigest()
def verify(path,expected):
 if digest(path)!=expected:raise RuntimeError(f'Checksum mismatch: {path.name}; refusing to use artifact')
def main():
 parser=argparse.ArgumentParser();parser.add_argument('--cache',type=Path,default=ROOT/'.model-cache');args=parser.parse_args()
 args.cache.mkdir(parents=True,exist_ok=True)
 out=ROOT/'app/src/main/assets/models';out.mkdir(parents=True,exist_ok=True)
 locked=json.loads((out/'manifest.json').read_text()) if (out/'manifest.json').exists() else None
 for name,(url,sha) in SOURCES.items():
  path=args.cache/name
  if not path.exists():
   tmp=path.with_suffix(path.suffix+'.part');urllib.request.urlretrieve(url,tmp);verify(tmp,sha);tmp.replace(path)
  verify(path,sha)
 identity=args.cache/'w600k_r50.onnx'
 if not identity.exists():
  with zipfile.ZipFile(args.cache/'buffalo_l.zip') as z: identity.write_bytes(z.read('w600k_r50.onnx'))
 verify(identity,IDENTITY_SHA)
 manifest={'license':'InsightFace non-commercial research only; see MODEL_LICENSES.md','sources':{n:{'url':u,'sha256':s} for n,(u,s) in SOURCES.items()},'files':{}}
 for source,name in [(args.cache/'inswapper_128.onnx','swapper-fp16.onnx'),(identity,'identity-fp16.onnx')]:
  print('Converting',source.name,flush=True)
  model=onnx.load(source)
  if name.startswith('swapper'):
   emap=numpy_helper.to_array(model.graph.initializer[-1])
   if emap.shape!=(512,512):raise RuntimeError('Unexpected identity projection shape')
   (out/'emap.bin').write_bytes(emap.astype('<f4').tobytes())
  converted=float16.convert_float_to_float16(model,keep_io_types=True,disable_shape_infer=True)
  onnx.checker.check_model(converted)
  onnx.save(converted,out/name)
  del model,converted;gc.collect()
 for name in ['gfpgan_1.4.onnx','bisenet_resnet_34.onnx']:
  shutil.copyfile(args.cache/name,out/name)
 for name in ['swapper-fp16.onnx','identity-fp16.onnx','emap.bin','gfpgan_1.4.onnx','bisenet_resnet_34.onnx']:
  p=out/name;manifest['files'][name]={'sha256':digest(p),'bytes':p.stat().st_size}
 total=sum(f['bytes'] for f in manifest['files'].values())
 if total>1_900_000_000:raise RuntimeError(f'Model payload exceeds budget: {total}')
 if locked and any(manifest['files'].get(name)!=entry for name,entry in locked.get('files',{}).items()):raise RuntimeError('Converted model hashes differ from the committed manifest; refusing replacement')
 (out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
 print('Verified model payload bytes:',total,flush=True)
if __name__=='__main__':main()
