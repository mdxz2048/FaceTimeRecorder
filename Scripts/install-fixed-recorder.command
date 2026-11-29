#!/bin/zsh
set -euo pipefail

project_root="/Users/lvzhipeng/Documents/ChatGPT/facetime"
installed_app="/Users/lvzhipeng/Applications/FaceTime Recorder.app"
built_app="$project_root/build/Build/Products/Debug/FaceTime Recorder.app"

# Run this from the desktop so macOS can present any signing authorization.
# No passwords are requested by this script, and no keychain ACL is changed.
print '正在构建并使用原有 Apple Development 证书签名…'
if ! xcodebuild -project "$project_root/FaceTimeRecorder.xcodeproj" \
    -scheme FaceTimeRecorder -configuration Debug \
    -derivedDataPath "$project_root/build" build; then
    print '\n构建或签名失败：现有应用未替换。请保留此窗口的错误信息。'
    read -r '?按回车结束。'
    exit 1
fi
codesign --verify --deep --strict "$built_app"
if pgrep -x 'FaceTime Recorder' >/dev/null; then
    print '\n录制程序仍在运行。请先停止录制并正常退出，再重新双击本脚本。'
    read -r '?按回车结束。'
    exit 1
fi
print '\n签名校验成功，正在替换安装版…'
ditto "$built_app" "$installed_app"
codesign --verify --deep --strict "$installed_app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$built_app" || true
rm -r "$built_app"
print '\n修复版安装完成；只保留应用目录里的一份安装版。'
open "$installed_app"
read -r '?按回车关闭本窗口。'
