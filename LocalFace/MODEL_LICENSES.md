# Model provenance and use restrictions

This experimental build is for **non-commercial research only**. It is not a commercially licensed face-swap product.

## InsightFace pretrained weights

Official sources, downloaded with HTTPS and pinned SHA-256 in `tools/prepare_models.py`:

- `inswapper_128.onnx`: https://github.com/deepinsight/insightface/releases/download/model-zoo/inswapper_128.onnx
- `buffalo_l.zip` / `w600k_r50.onnx`: https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_l.zip

The prepared package contains FP16 conversions of the swapper and matching buffalo_l identity encoder, plus the original swapper's 512×512 identity projection matrix. Inputs/outputs remain FP32. The model is 128×128 face generation; a 720p output video does not make the generated face a 720p neural face.

The upstream README states:

> The training data containing the annotation (and the models trained with these data) are available for non-commercial research purposes only.
>
> Both manual-downloading models from our github repo and auto-downloading models with our python-library follow the above license policy(which is for non-commercial research purposes only).

Source: https://github.com/deepinsight/insightface#license (checked 2026-10-29).

Upstream also directs users to contact `contact@insightface.ai` for inswapper licensing and `recognition-oss-pack@insightface.ai` for recognition model licensing. No commercial license or unrestricted model redistribution right is represented by this project. Commercial deployment, distribution outside the stated research scope, or app-store publication requires checking and obtaining the relevant rights separately.

InsightFace **code** is MIT-licensed; this does not remove the separate restrictions on the pretrained **weights**. Model size conversion does not change their license.

## Runtime and detection

- ONNX Runtime Android 1.20.0: MIT, Microsoft: https://github.com/microsoft/onnxruntime/blob/v1.20.0/LICENSE
- ML Kit bundled face detection 16.1.7: Google's applicable SDK/model terms: https://developers.google.com/ml-kit/terms
- The application has no Internet permission. Weight downloads happen on the build machine only; user photos/videos are processed on the device.

Always keep the visible AI FACE SWAP / RESEARCH output mark when evaluating this build. The application does not claim authentic footage or guarantee identity, expression, contour, occlusion, or temporal accuracy.

## Added face restoration and semantic fusion (0.3-enhanced)

- **GFPGAN 1.4**, TencentARC: 512×512 face restoration. The upstream GFPGAN license is Apache-2.0 except listed third-party components; the full upstream notice is bundled at `assets/licenses/GFPGAN-LICENSE`.
  - Upstream: https://github.com/TencentARC/GFPGAN
  - ONNX distribution: https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/gfpgan_1.4.onnx
  - Published CRC32: `5a6c6364`; pinned SHA-256: `accc4757b26bdb89b32b4d3500d4f79c9dff97c1dd7c7104bf9dcb95e3311385`.
- **BiSeNet ResNet-34**, face-parsing project by Yakhyokhuja Valikhujaev: 19-class facial semantic segmentation for masking and fusion. Upstream code is MIT; its full notice is bundled at `assets/licenses/face-parser-LICENSE`.
  - Upstream: https://github.com/yakhyo/face-parsing
  - ONNX distribution: https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/bisenet_resnet_34.onnx
  - Published CRC32: `35d17a50`; pinned SHA-256: `4a0b8c958a3c938913bd06a8365dbb3c8761afba6ecbf0d14b3b1f77eb230c96`.

The ONNX sources and model-specific metadata were inspected in FaceFusion commit `decc6c9d8f8e014878624452c6e8fe208726b4ec`. This project independently implements its inference and compositing pipeline; it does not copy FaceFusion application code. The added models remain FP32, preserving their numerical precision. These additional licenses do not remove InsightFace's non-commercial-research restriction on the complete package. Model licensing is not a guarantee of visual accuracy, occlusion handling or identity preservation.
