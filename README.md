# MotionPlayer

MotionPlayer 是一款 macOS 实时音频调试播放器。它使用 `AVAudioEngine` 播放音频，并在播放引擎的 PCM tap 中实时计算音频特征，不依赖整首歌曲的离线频谱预分析。

## 当前界面

- **控制面板**：选择音频、播放与定位，显示实时 RMS、Peak、Bass、BPM，并展示 FFT、Hop、窗口函数和历史缓冲配置。
- **实时调试台**：以专业监视器布局展示时域电平包络、对数频谱、8 段分频电平、节拍估计、立体声场、能量历史、瞬态历史和诊断指标。
- 两个窗口共享同一份实时特征快照；调试台不会读取预生成的整首频谱图。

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
