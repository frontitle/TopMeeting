$ErrorActionPreference = 'Stop'
$target = Join-Path $PWD 'runtime'
New-Item -ItemType Directory -Force $target | Out-Null
$version = '3.13.9'
$zip = Join-Path $env:TEMP "python-$version-embed-amd64.zip"
Invoke-WebRequest "https://www.python.org/ftp/python/$version/python-$version-embed-amd64.zip" -OutFile $zip
Expand-Archive -Force $zip $target
python -m pip install --disable-pip-version-check --only-binary=:all: --target "$target/Lib/site-packages" -r ../../voice_engine/requirements.lock.txt
if ($LASTEXITCODE -ne 0) { throw 'Python dependencies failed' }
python -m pip install --disable-pip-version-check --only-binary=:all: --no-deps --require-hashes --target "$target/Lib/site-packages" -r speech/requirements-windows.txt
if ($LASTEXITCODE -ne 0) { throw 'Windows audio decoder installation failed' }
Add-Content "$target/python313._pth" "`nLib/site-packages`nimport site"
Copy-Item speech/worker.py,speech/models.py,speech/recover.py,../../voice_engine/engine.py,../../voice_engine/overlap_recovery.py,../../voice_engine/speaker_split.py $target
python ../../scripts/fetch-overlap-model.py "$target/mossformer2_ss_16k.onnx"
if ($LASTEXITCODE -ne 0) { throw 'Local separation model unavailable' }
& "$target/python.exe" -c "import av, numpy, scipy, soundfile, onnxruntime, sherpa_onnx"
if ($LASTEXITCODE -ne 0) { throw 'Embedded runtime failed to import' }
$notices = Join-Path $target 'notices'
New-Item -ItemType Directory -Force $notices | Out-Null
Copy-Item speech/CODECS.md,../../voice_engine/THIRD_PARTY.md $notices
foreach ($name in @('COPYING.LGPLv3', 'COPYING.GPLv3')) {
    Invoke-WebRequest "https://raw.githubusercontent.com/FFmpeg/FFmpeg/n9.0.2/$name" -OutFile "$notices/$name"
}
& "$target/python.exe" -c "import av, json; print(json.dumps(av._core.library_meta, indent=2))" | Set-Content "$notices/ffmpeg-build.json"
if ($LASTEXITCODE -ne 0) { throw 'Unable to read runtime codec notices' }
