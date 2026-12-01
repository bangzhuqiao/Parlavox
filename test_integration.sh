#!/bin/bash
# 会议同译助手 集成测试脚本
# 运行: bash test_integration.sh
# 不需要图形界面，测试所有可验证的功能

PASS=0; FAIL=0; WARN=0
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

pass() { echo -e "${GREEN}✅ PASS${NC} $1"; ((PASS++)); }
fail() { echo -e "${RED}❌ FAIL${NC} $1"; ((FAIL++)); }
warn() { echo -e "${YELLOW}⚠️  WARN${NC} $1"; ((WARN++)); }

echo "========================================"
echo "  会议同译助手 集成测试 v0.9.6"
echo "========================================"
echo ""

# ── 1. 编译检查 ──────────────────────────────
echo "▶ 1. 编译检查"
cd ~/dev/BilingualCaption
if swift build -c release 2>&1 | grep -q "Build complete"; then
    pass "swift build release 编译成功"
else
    fail "编译失败"
fi

# ── 2. 单元测试 ──────────────────────────────
echo ""
echo "▶ 2. 单元测试"
TEST_RESULT=$(swift test 2>&1 | tail -3)
if echo "$TEST_RESULT" | grep -q "passed"; then
    PASSED=$(echo "$TEST_RESULT" | grep -o '[0-9]* test.*passed' | head -1)
    pass "单元测试: $PASSED"
else
    fail "单元测试失败: $TEST_RESULT"
fi

# ── 3. WhisperKit 模型路径 ──────────────────────────────
echo ""
echo "▶ 3. WhisperKit 模型状态（路径: ~/Documents/huggingface/）"
WHISPER_BASE=~/Documents/huggingface/models/argmaxinc/whisperkit-coreml

MODELS=("openai_whisper-large-v3_turbo" "openai_whisper-large-v3-v20240930_626MB" "openai_whisper-small")
for model in "${MODELS[@]}"; do
    MODEL_DIR="$WHISPER_BASE/$model"
    if [ -d "$MODEL_DIR" ]; then
        # 检查关键文件
        if [ -d "$MODEL_DIR/AudioEncoder.mlmodelc" ]; then
            SIZE=$(du -sh "$MODEL_DIR" 2>/dev/null | cut -f1)
            pass "模型已下载: $model ($SIZE)"
        else
            warn "模型目录存在但文件不完整: $model"
        fi
    else
        warn "模型未下载: $model"
    fi
done

# ── 4. UserDefaults 配置 ──────────────────────────────
echo ""
echo "▶ 4. UserDefaults 配置"
BUNDLE_ID="com.bilingual.caption"

MODEL_ID=$(defaults read $BUNDLE_ID whisperModelId 2>/dev/null)
if [ -n "$MODEL_ID" ]; then
    # 验证设置的模型实际存在
    if [ -d "$WHISPER_BASE/$MODEL_ID/AudioEncoder.mlmodelc" ]; then
        pass "whisperModelId: $MODEL_ID (已验证文件存在)"
    else
        fail "whisperModelId: $MODEL_ID (文件不存在！模型设置错误)"
    fi
else
    warn "whisperModelId 未设置（首次使用）"
fi

HF_MIRROR=$(defaults read $BUNDLE_ID hfMirrorURL 2>/dev/null || echo "https://huggingface.co")
pass "下载源: $HF_MIRROR"

# ── 5. Ollama 连接 ──────────────────────────────
echo ""
echo "▶ 5. Ollama 翻译服务"
if curl -s --max-time 2 http://localhost:11434/api/tags > /dev/null 2>&1; then
    MODELS_JSON=$(curl -s http://localhost:11434/api/tags 2>/dev/null)
    MODEL_COUNT=$(echo "$MODELS_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); print(len(d.get('models',[])))" 2>/dev/null)
    pass "Ollama 在线，共 $MODEL_COUNT 个模型"

    # 检查推荐模型
    if echo "$MODELS_JSON" | python3 -c "import sys,json; d=json.load(sys.stdin); names=[m['name'] for m in d.get('models',[])]; print('OK' if any('qwen' in n for n in names) else 'MISSING')" 2>/dev/null | grep -q "OK"; then
        pass "Qwen 模型可用"
    else
        warn "未找到 Qwen 模型（需要: ollama pull qwen3.5:9b）"
    fi
else
    warn "Ollama 未运行（翻译功能不可用，需要: ollama serve）"
fi

# ── 6. 系统权限状态 ──────────────────────────────
echo ""
echo "▶ 6. 系统权限"
# 通过 tccutil 检查权限
MIC_STATUS=$(python3 -c "
import subprocess
r = subprocess.run(['sqlite3', '/Library/Application Support/com.apple.TCC/TCC.db',
  \"SELECT allowed FROM access WHERE service='kTCCServiceMicrophone' AND client='com.bilingual.caption'\"],
  capture_output=True, text=True)
print('granted' if '1' in r.stdout else 'unknown')
" 2>/dev/null)
if [ "$MIC_STATUS" = "granted" ]; then
    pass "麦克风权限: 已授权"
else
    warn "麦克风权限: 未知（首次运行时会请求）"
fi

SPEECH_STATUS=$(python3 -c "
import subprocess
r = subprocess.run(['sqlite3', '/Library/Application Support/com.apple.TCC/TCC.db',
  \"SELECT allowed FROM access WHERE service='kTCCServiceSpeechRecognition' AND client='com.bilingual.caption'\"],
  capture_output=True, text=True)
print('granted' if '1' in r.stdout else 'unknown')
" 2>/dev/null)
if [ "$SPEECH_STATUS" = "granted" ]; then
    pass "语音识别权限: 已授权"
else
    warn "语音识别权限: 未知（首次运行时会请求）"
fi

# ── 7. SFSpeechRecognizer 可用性 ──────────────────────────────
echo ""
echo "▶ 7. 语音识别引擎"
cat > /tmp/test_speech.swift << 'EOF'
import Speech; import Foundation
let sema = DispatchSemaphore(value: 0)
SFSpeechRecognizer.requestAuthorization { status in
    print(status == .authorized ? "✅ en-US 授权" : "⚠️ 未授权(\(status.rawValue))")
    let zh = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    print(zh?.isAvailable == true ? "✅ zh-CN 可用" : "❌ zh-CN 不可用")
    sema.signal()
}
sema.wait()
EOF
swiftc -sdk $(xcrun --show-sdk-path --sdk macosx) \
    -framework Speech -framework Foundation \
    -target arm64-apple-macosx15.0 \
    /tmp/test_speech.swift -o /tmp/test_speech 2>/dev/null && \
    /tmp/test_speech 2>/dev/null | while read line; do
        if echo "$line" | grep -q "✅"; then pass "$line"
        elif echo "$line" | grep -q "❌"; then fail "$line"
        else warn "$line"; fi
    done

# ── 8. App Bundle 完整性 ──────────────────────────────
echo ""
echo "▶ 8. App Bundle 检查"
LATEST_DMG=$(ls -t ~/dev/BilingualCaption/dist/*.dmg 2>/dev/null | head -1)
if [ -n "$LATEST_DMG" ]; then
    BUNDLE_ID_CHECK=$(hdiutil attach "$LATEST_DMG" -nobrowse -quiet 2>/dev/null && \
        /usr/libexec/PlistBuddy -c "Print CFBundleExecutable" \
        "/Volumes/会议同译助手/会议同译助手.app/Contents/Info.plist" 2>/dev/null)
    hdiutil detach "/Volumes/会议同译助手/" -quiet 2>/dev/null || true

    if [ -n "$BUNDLE_ID_CHECK" ]; then
        pass "最新 DMG: $(basename $LATEST_DMG) | CFBundleExecutable: $BUNDLE_ID_CHECK"
    else
        warn "无法验证 DMG 内容"
    fi

    DMG_SIZE=$(ls -lh "$LATEST_DMG" | awk '{print $5}')
    pass "DMG 大小: $DMG_SIZE"
else
    warn "未找到 DMG 文件"
fi

# ── 总结 ──────────────────────────────
echo ""
echo "========================================"
echo -e "  测试结果: ${GREEN}$PASS 通过${NC} | ${YELLOW}$WARN 警告${NC} | ${RED}$FAIL 失败${NC}"
echo "========================================"
[ $FAIL -gt 0 ] && exit 1 || exit 0
