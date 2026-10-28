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
