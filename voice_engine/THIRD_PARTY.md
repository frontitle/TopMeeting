# Local voice models and runtime

- Segmentation: pyannote/segmentation-3.0, converted ONNX release from k2-fsa/sherpa-onnx. MIT, copyright CNRS. Its LICENSE is bundled alongside model.onnx.
  - https://huggingface.co/pyannote/segmentation-3.0
  - https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-segmentation-models
- Speaker embeddings: wespeaker_zh_cnceleb_resnet34.onnx, provided in sherpa-onnx speaker-recongition-models release. Chinese CN-Celeb speaker-verification checkpoint. Do not assume the application license replaces upstream code/model/data conditions.
  - https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models
  - https://github.com/wenet-e2e/wespeaker
- Runtime: sherpa-onnx, ONNX Runtime, NumPy, SciPy and SoundFile. Exact installed versions are pinned in requirements.lock.txt; their wheel metadata contains their upstream licenses.
- The seven-class powerset mapping follows the MIT-licensed sherpa-onnx Python segmentation example (Xiaomi Corp., Fangjun Kuang, 2024). The surrounding incremental/profile/IPC implementation is specific to TopMeeting.
  - https://github.com/k2-fsa/sherpa-onnx/blob/master/scripts/pyannote/segmentation/speaker-diarization-onnx.py
- Test real speech: 0-four-speakers-zh.wav from the official sherpa-onnx segmentation-model release. Not bundled or redistributed with the application. A controlled overlap test mixes two held-out segments from this recording; it is not a recording of a live argument.

Audio processing, voice profiles and speech inference run on the device. The optional text-analysis route uses speaker-attributed meeting text.

### Offline interruption review

MossFormer2_SS_16K separates two voices on the device. The original weights are from Alibaba Speech Lab and ClearerVoice-Studio, licensed under Apache-2.0. The ONNX conversion and metadata are by the publisher of iazShadow, also under Apache-2.0. The TopMeeting source distribution does not include the weights.

- [Original model](https://huggingface.co/alibabasglab/MossFormer2_SS_16K/tree/407cb030cd66340918ebb6c8cc63b18f8592cdbe)
- [ONNX conversion, license and attribution](https://huggingface.co/iazShadow/mossformer2-ss-16k-onnx/tree/291614c7539242b840e9662f18f8b2d551255461)
- `mossformer2_ss_16k.onnx` SHA-256 `4eee2e8b4bbff1f2af598755a9743b177f5852743abf3b7c0e807948df59e7ff`
