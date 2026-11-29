20261109

1. 录制结束后只保留一个 MP4 文件，自动清理 screen.mov 与两条 WAV 临时素材。
2. 所有录制直接输出到 ~/Movies/FaceTime Recorder/，文件名为 2026-11-09-FaceTime-1.mp4，同一天重复录制编号递增。
3. 导出失败时保留临时素材与诊断文件，便于排查。
4. 版本号更新为 1.1.0 (3)。
5. 修复：开始录制时 FaceTime 尚未运行会误走系统音频通道（该通道被系统排除通话音频），改为等待 avconferenced 出现后自动接入。
6. 新增采集看门狗：通话接通时 FaceTime 会切换到语音处理音频图，导致对方声音与麦克风同时中断；检测到 5 秒无数据后自动重建采集并继续写入同一文件，时间轴用静音补齐。
7. 版本号更新为 1.2.0 (4)。

20261108

1. 新增 FaceTime 通话画面录制（ScreenCaptureKit，Retina 2×，H.264，VideoToolbox 硬件编码）。
2. 新增对方声音录制：读取 avconferenced 进程音频 tap，48kHz 立体声，直接旁路，不修改 FaceTime、不接管系统输出。
3. 新增本地麦克风录制，并对麦克风做高通、均衡、+20dB 增益、压缩和限幅处理。
4. 新增边录边听：通话声音仍由 Mac 扬声器输出，录制过程不影响正常通话。
5. 新增暂停 / 继续：画面与两条音轨同步停写，继续后音画保持对齐。
6. 新增单文件 MP4 输出，内含三条音轨：混音（默认播放）、对方声音、麦克风（后两条默认不播放，可单独提取）。
7. 新增保存流程：停止后显示保存中状态，完成后显示已保存并可一键打开视频。
8. 界面改为 392×78 的极简小窗：仅「对方声音」「麦克风」两个勾选项、状态灯、计时和录制 / 暂停 / 继续 / 停止按钮。
9. 新增应用图标与应用版本号 1.0.0 (1)。
10. 修复麦克风 3 声道导致的录音 0 帧问题；修复视频首帧时间戳导致的音画不同步。


## 1.4.0（8）：持续保存与自动更新

- 每分钟处理一组音视频，后台追加到同一个碎片化 MP4；停止时只保存尾段。
- 计时显示总时长，下方进度条显示已提交成片的占比。
- 每段解码、轨道和时间轴检查通过后，同步成片和检查点，再删除对应原始片段。
- 剩余空间不足 2 GB 提醒，不足 512 MB 停止采集；保留 64 MB 实际收尾空间。
- 修复对方音频回调中的 Swift 独占访问崩溃。
- 本地测试使用 Apple Development；网上分发必须使用 Developer ID Application 签名并通过 Apple 公证。
- 去除分段 AAC 编码的负时间戳预留帧，关闭视频帧重排序，避免分钟边界的音轨重叠。
- 首帧延迟和窗口静止时延续最近画面，保证视频覆盖音轨首尾。
- 使用分片实际时间轴校验总时长，避免长录制停止后误报；真正失败时保留素材并显示“需检查”。

保存目录为 `~/Movies/FaceTime Recorder`。失败会话保存在隐藏的 `.recording-*` 目录中；当前版本尚无自动恢复入口，请勿删除失败素材。

验证：82 项核心/集成测试通过，覆盖音频回调、40 段拼接时间轴、暂停继续、低空间停止、保存失败保留素材和分钟边界。


自动更新：启动及每小时从 `https://facetimerecorder.mddxz.top/updates/appcast.xml` 检查签名更新；发现新版后提示安装。录制、暂停和保存期间延后检查及重启安装。更新覆盖当前应用，不并排安装历史版本。首次需要手动安装支持更新的 1.4.0。

发布要求：Developer ID Application 签名、安全时间戳、Hardened Runtime、禁用调试授权、Apple 公证通过、附加并验证公证票据、Gatekeeper 校验通过，全部完成后才生成 Sparkle 签名并上传网站。开发证书或未公证的包不能发布。

首次配置需要有权限的 Apple Developer Program 账号创建 Developer ID Application 证书并安装到本机钥匙串。公证凭据使用本地终端的 `xcrun notarytool store-credentials facetime-notary` 交互式保存到钥匙串；不要把密码或私钥写入仓库或聊天。

发布步骤：

1. 递增 project.yml 的版本及 build（已发布的 1.4.0 / 8 不可覆盖），准备对应版本的 Releases 文本。
2. `Scripts/build.sh Release`（没有分发证书会直接停止）。
3. `python3 Scripts/publish-release.py --app "build/Build/Products/Release/FaceTime Recorder.app" --notes Releases/新版本.txt --notary-profile facetime-notary --deploy`。

脚本在临时副本上提交公证，等待 Apple 接受并检查公证日志，附加票据后重新打包；最后签名的 ZIP 包含公证票据。若已通过 Xcode 完成公证并附加票据，可不传 --notary-profile，但仍强制验证票据和 Gatekeeper。公证或校验失败不会上传安装包、feed 或 release.json。Apple 公证凭据及独立 Ed25519 更新私钥均留在 Mac，只上传公开安装包、签名 feed 和版本信息。

公网入口为 35.212.137.1，网站和下载文件保存在树莓派 `/opt/sites/facetimerecorder`；发布后校验公网版本和 SHA-256。当前官网 1.4.0（8）是尚未公证的开发签名包，下载后可能被 macOS 拦截；本流程修改尚未产生新的公证版本。
