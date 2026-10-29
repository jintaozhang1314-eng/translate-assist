#!/usr/bin/env python3
"""Numerical CPU smoke checks; this does not assess visual quality or Android performance."""
from pathlib import Path
import argparse,hashlib,json,time
import numpy as np
import onnxruntime as ort
root=Path(__file__).resolve().parents[1]/'app/src/main/assets/models'
parser=argparse.ArgumentParser();parser.add_argument('--reference-cache',type=Path);args=parser.parse_args()
report={'runtime':ort.__version__,'provider':'CPUExecutionProvider'}
options=ort.SessionOptions();options.intra_op_num_threads=2;options.inter_op_num_threads=1;options.enable_cpu_mem_arena=False
rng=np.random.default_rng(42)
encoder=ort.InferenceSession(str(root/'identity-fp16.onnx'),options,providers=['CPUExecutionProvider'])
print('Encoder',[(i.name,i.shape,i.type) for i in encoder.get_inputs()],flush=True)
identity_image=rng.uniform(-1,1,(1,3,112,112)).astype('float32')
t=time.monotonic();embedding=encoder.run(None,{encoder.get_inputs()[0].name:identity_image})[0]
assert embedding.shape==(1,512) and np.isfinite(embedding).all()
report['identity_seconds']=time.monotonic()-t
del encoder
emap=np.fromfile(root/'emap.bin',dtype='<f4').reshape(512,512)
latent=embedding/np.linalg.norm(embedding);latent=latent@emap;latent/=np.linalg.norm(latent)
swapper=ort.InferenceSession(str(root/'swapper-fp16.onnx'),options,providers=['CPUExecutionProvider'])
print('Swapper',[(i.name,i.shape,i.type) for i in swapper.get_inputs()],flush=True)
target=rng.uniform(0,1,(1,3,128,128)).astype('float32')
t=time.monotonic();output=swapper.run(None,{'target':target,'source':latent.astype('float32')})[0]
assert output.shape==(1,3,128,128) and np.isfinite(output).all()
report['swap_seconds']=time.monotonic()-t
other=rng.normal(size=(1,512)).astype('float32');other/=np.linalg.norm(other)
second=swapper.run(None,{'target':target,'source':other})[0]
report['identity_change_mean_absolute_difference']=float(np.abs(output-second).mean())
assert report['identity_change_mean_absolute_difference']>1e-5
report['shape']=list(output.shape);report['finite']=True
report['model_hashes']={n:hashlib.sha256((root/n).read_bytes()).hexdigest() for n in ['identity-fp16.onnx','swapper-fp16.onnx']}
if args.reference_cache:
 reference=ort.InferenceSession(str(args.reference_cache/'w600k_r50.onnx'),options,providers=['CPUExecutionProvider'])
 expected=reference.run(None,{reference.get_inputs()[0].name:identity_image})[0]
 report['fp16_identity_cosine']=float((embedding@expected.T).item()/(np.linalg.norm(embedding)*np.linalg.norm(expected)))
 assert report['fp16_identity_cosine']>.995
 del reference
 reference=ort.InferenceSession(str(args.reference_cache/'inswapper_128.onnx'),options,providers=['CPUExecutionProvider'])
 expected=reference.run(None,{'target':target,'source':latent.astype('float32')})[0]
 report['fp16_swap_mean_absolute_error']=float(np.abs(expected-output).mean())
 assert report['fp16_swap_mean_absolute_error']<.02
 del reference
# Real restoration and semantic-fusion networks, with their production normalization.
for name in ['gfpgan_1.4.onnx','bisenet_resnet_34.onnx']:
 session=ort.InferenceSession(str(root/name),options,providers=['CPUExecutionProvider'])
 pixels=rng.uniform(0,1,(1,3,512,512)).astype('float32')
 if name.startswith('gfpgan'): model_input=pixels*2-1
 else: model_input=(pixels-np.array([.485,.456,.406],dtype='float32')[None,:,None,None])/np.array([.229,.224,.225],dtype='float32')[None,:,None,None]
 start=time.monotonic();result=session.run(None,{'input':model_input})[0]
 assert np.isfinite(result).all()
 if name.startswith('gfpgan'): assert result.shape==(1,3,512,512)
 else: assert result.shape==(1,19,512,512)
 report[name]={'shape':list(result.shape),'finite':True,'cpu_seconds':time.monotonic()-start,'sha256':hashlib.sha256((root/name).read_bytes()).hexdigest()}
 del session,result
path=Path(__file__).resolve().parents[1]/'validation/model-smoke.json';path.parent.mkdir(exist_ok=True);path.write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report,indent=2),flush=True)
