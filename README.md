# 灵动岛视频 DIV 1.0.0

把灵动岛变成视频播放器：系统有活动（录屏 / 放音乐 / 倒计时 / 来电）时，岛里循环播放你导入的视频当底图。

## 安装

1. 用 Sileo / Filza 安装 `1.0.0-DIV.deb`（rootless，roothide 可用）
2. 装完 `killall -9 SpringBoard`（注销一次）
3. 设置 → 灵动岛视频

## 用法

1. 「选择视频」→ 右上角 `+ 导入` → 从「文件」里挑 mp4 / mov（可多选）
2. 回到「显示位置」选：共用背景 / 展开背景 / 小圆岛
3. 开始录屏或放首歌，岛长出来就能看到视频

视频文件放在 `/var/mobile/Library/DIV/videos`，也可以用 Filza 直接丢进去再点「重新加载视频」。

## 参数说明

| 项 | 作用 |
|---|---|
| 缩放 | 1.0 = 铺满（等比裁切）；>1 放大裁得更狠；<1 会露黑边 |
| 圆角 | 1.0 = 完全跟着岛的形状变成胶囊；0 = 方角 |
| 压暗 | 盖一层半透明黑，让系统图标/文字看清 |
| 贴图层级 | 默认「最底层」（视频在系统内容下面）。若视频被系统黑底盖住，改「最上层」 |
| 什么时候显示 | 默认只要有岛就显示；也可限定只在录屏时 |

## 为什么有时看不到

灵动岛**平时是空的**，只有系统有活动时才会长出来。没有活动 = 没有岛 = 视频没地方贴，这是系统行为，不是插件故障。

## 排障

```sh
div-check            # 看 dylib / 版本 / 视频目录 / 运行日志
```

- 装完没反应：`killall -9 SpringBoard`，再 `div-check` 看运行版本
- 视频被黑色底盖住：设置里把「贴图层级」改「最上层」，配合「压暗」使用
- 没声音：故意的，插件静音播放，避免抢走你正在听的歌
- 发烫：视频压小一点（600×600 以内、10 秒内）

## 目录结构

```
Tweak.xm              插件本体（SpringBoard 注入）
DIVPrefs/             设置面板（PreferenceLoader bundle）
layout/               安装布局（postinst 建视频目录 + div-check）
.github/workflows/    GitHub Actions 出包
```

## 构建

```sh
./build.sh      # 本地需要 Theos + macOS
./release.sh    # 出源码包
```

版本号必须三处一致：`control` 的 `Version:`、`VERSION.txt`、`DIVPrefs/Resources/Info.plist`。
