#!/bin/bash
# 构建 release 二进制并手工组装 WeChatMover.app，最后 ad-hoc 签名。
# 双架构（arm64 + x86_64）通用包：Apple 芯片与 Intel Mac 均可运行。
# 使用 --show-bin-path 兼容传统 SwiftPM（.build/<arch>-apple-macosx/release）
# 与新版 SwiftBuild（.build/out/Products/Release，避免先后覆盖或误打包旧缓存）。
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build
rm -f "build/WeChatMover-arm64" "build/WeChatMover-x86_64" "build/WeChatMover-universal"

echo "==> swift build -c release --arch arm64"
swift build -c release --arch arm64
ARM_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
cp "$ARM_DIR/WeChatMover" "build/WeChatMover-arm64"

echo "==> swift build -c release --arch x86_64"
swift build -c release --arch x86_64
X86_DIR="$(swift build -c release --arch x86_64 --show-bin-path)"
cp "$X86_DIR/WeChatMover" "build/WeChatMover-x86_64"

echo "==> lipo 合并为通用二进制"
lipo -create "build/WeChatMover-arm64" "build/WeChatMover-x86_64" -output "build/WeChatMover-universal"
lipo -info "build/WeChatMover-universal"
rm -f "build/WeChatMover-arm64" "build/WeChatMover-x86_64"

APP="build/WeChatMover.app"
echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "build/WeChatMover-universal" "$APP/Contents/MacOS/WeChatMover"
rm -f "build/WeChatMover-universal"   # 中间产物，并入 .app 后删除
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "Resources/GitHub-Mark.png" "$APP/Contents/Resources/GitHub-Mark.png"

echo "==> ad-hoc 签名"
codesign --force --sign - "$APP"

echo "✅ 完成: $APP"
