# MotionPlayer

MotionPlayer 是一款 macOS 实时音频调试播放器。支持本地音频文件，以及 macOS 14.2 及以上版本的系统音频采集；系统音频通过 Core Audio 进程音频 tap 获取，不需要添加音频文件或虚拟声卡。音频在本机实时分析，不保存。文件播放继续使用 `AVAudioEngine` PCM tap，不依赖整首歌曲的离线频谱预分析。

## 当前界面

- **控制面板**：切换本地文件或系统音频。文件模式支持播放与定位；系统音频模式可直接开始或停止采集，显示采样率、声道、采集时长，并提供权限排查提示。控制面板显示实时 RMS、Peak、Bass、BPM 和分析配置。
- **实时调试台**：以专业监视器布局展示时域电平包络、对数频谱、8 段分频电平、节拍估计、立体声场、能量历史、瞬态历史和诊断指标。
- 两个窗口共享同一份实时特征快照；调试台不会读取预生成的整首频谱图。首次采集系统声音时，请在 macOS 提示中允许系统录音权限。macOS 13 仍可使用本地文件模式。

## 实时特征

- 基础电平：RMS、Peak、dBFS、Crest Factor、静音门
- 频域：96 点对数频谱、8 段能量、频谱重心、频谱通量、平坦度、带宽、主导频率
- 动态：Fast / Medium / Slow Energy、Energy Delta、Activity、Punch
- 节奏：BPM、Beat Phase、Beat Pulse、Beat Confidence
- 立体声：左右电平、Stereo Width、Balance、Correlation
- 链路信息：采样率、声道数、FFT 2048、Hop 512、UI 约 30 Hz 更新

## 构建

```sh
swift build -c release
```

创建 macOS 应用包：

```sh
bash scripts/build-app.sh
```
