#!/bin/bash
# 下载 Spike 对决所需模型（走 hf-mirror，无需魔法网络）
# 模型落盘：~/.cache/asr-spike/
# 运行：bash Spike/fetch_spike_models.sh

set -e

CACHE="$HOME/.cache/asr-spike"
HF_MIRROR="${HF_MIRROR:-https://hf-mirror.com}"  # 可覆盖：HF_MIRROR=https://huggingface.co bash ...

mkdir -p "$CACHE/sensevoice" "$CACHE/zipformer"

echo "=== SenseVoice-Small int8 (≈230MB) ==="
BASE="$HF_MIRROR/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main"
for f in model.int8.onnx tokens.txt; do
  dest="$CACHE/sensevoice/$f"
  [ -f "$dest" ] && echo "  已存在: $dest" && continue
  echo "  下载: $f"
  curl -L --progress-bar "$BASE/$f" -o "$dest"
done

echo ""
echo "=== Zipformer bilingual zh-en transducer (≈100MB) ==="
ZF="sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20"
BASE="$HF_MIRROR/csukuangfj/$ZF/resolve/main"
for f in encoder-epoch-99-avg-1.int8.onnx decoder-epoch-99-avg-1.int8.onnx \
          joiner-epoch-99-avg-1.int8.onnx tokens.txt; do
  dest="$CACHE/zipformer/$f"
  [ -f "$dest" ] && echo "  已存在: $dest" && continue
  echo "  下载: $f"
  curl -L --progress-bar "$BASE/$f" -o "$dest"
done

echo ""
echo "=== WhisperKit small ==="
WK_CACHE="$HOME/Library/Caches/huggingface/models/argmaxinc/whisperkit-coreml"
MODEL="openai_whisper-small"
if [ -d "$WK_CACHE/$MODEL" ]; then
  echo "  已存在（App 缓存）: $WK_CACHE/$MODEL"
else
  echo "  未找到 WhisperKit small 本地缓存。"
  echo "  请先在 App 设置页将 Whisper 模型切换为「Small（推荐）」并等待下载完成。"
  echo "  缓存路径将为: $WK_CACHE/$MODEL"
fi

echo ""
echo "✅ 完成。测试录音请放到 Spike/fixtures/（gitignored）："
echo "   - fixtures/english.wav    纯英文会议 10~30 分钟，16kHz mono"
echo "   - fixtures/chinese.wav    纯中文会议 10~30 分钟，16kHz mono"
echo "   - fixtures/bilingual.wav  中英混合会议 10~30 分钟，16kHz mono"
echo "   - fixtures/hotwords.txt   客户/产品热词，每行一词"
echo ""
echo "转换命令: afconvert -f WAVE -d LEF32@16000 input.m4a output.wav"
