# 小蓝 · 桌面宠物

一只住在桌面上的蓝发小家伙。无边框、逐像素透明、始终置顶：会呼吸、会跟着鼠标歪头、戳一下会说话、拎起来松手会掉回桌面底部。

<img src="assets/cutout_preview.png" width="720" alt="小蓝 sprite">

## 快速开始

双击 **`run.bat`** 就好。

- 她默认出现在主屏右下角、贴着任务栏。
- 退出：右键她 → **退出**，或者双击 `stop.bat`。
- 如果 Windows 提示脚本执行策略的问题，`run.bat` 里已经带了 `-ExecutionPolicy Bypass`，不用改系统设置。

## 怎么玩

| 操作 | 反应 |
| --- | --- |
| 单击 | 被戳一下，弹一句台词 |
| 双击 | 原地转一圈 |
| 按住拖动 | 拎起来（会歪头）；松手后自由落体，落到桌面底部并弹一下 |
| 鼠标停在附近 | 微微放大、朝鼠标那边倾斜 |
| 什么都不做 | 呼吸、摇摆、偶尔自己蹦一下；每隔几分钟自言自语 |
| 右键 | 菜单：说句话 / 大小 / 重力模式 / 自动吐槽 / 始终置顶 / 关于 / 退出 |

透明区域是**点击穿透**的：只有她身上画出来的像素才会接收鼠标点击，空白处不会挡住你下面的窗口。

## 自定义

**改台词** — `assets/strings.json`（UTF-8）。每个分类都可以随便加句子，改完重启即可：

```json
"lines": { "poke": ["难道说……", "……"], "idle": ["……"] }
```

分类对应：`poke` 被戳、`idle` 主动/手动说话、`drag` 关掉重力后放下、`land` 落地、`spin` 转圈、`about` 关于。

**换形象** — 直接替换 `assets/pet.png`（带透明通道的 PNG，程序按高度等比缩放）。

**用别的图重做** — 把新图存成 `assets/pet_source.png`，然后：

```powershell
# 需要 Python 3 + Pillow
python tools/cutout.py
```

脚本会抠掉接近白色的背景、只保留人物主体（自动去掉漫画速度线和文字），羽化边缘并输出 `assets/pet.png`，同时生成 `assets/cutout_preview.png` 预览。

**默认状态** — `settings.json` 会在退出时自动保存（大小、重力、自动吐槽、置顶）。

**开机自启** — `Win+R` 输入 `shell:startup`，把 `run.bat` 的快捷方式丢进去。

## 文件

```
DesktopPet/
├─ run.bat              启动（双击）
├─ stop.bat             强制关闭
├─ DesktopPet.ps1       程序本体（纯 ASCII，Windows PowerShell 5.1 + WPF）
├─ settings.json        退出时自动保存的偏好
├─ pet.log              异常日志，排错先看它
├─ assets/
│  ├─ pet.png           抠好的角色贴图（749×760，带 alpha）
│  ├─ pet_source.png    原始素材
│  ├─ strings.json      所有台词
│  └─ cutout_preview.png 深色/浅色/棋盘格背景下的贴图预览
└─ tools/
   ├─ cutout.py         抠图脚本（背景 → 透明）
   └─ capture.ps1       开发用：截取宠物窗口附近的画面
```

## 实现要点

- 纯 Windows PowerShell 5.1 + WPF，没有任何第三方依赖，单文件程序。
- `AllowsTransparency` 分层窗口 + 逐像素 alpha，所以边缘和投影是真正透明的。
- `WM_NCHITTEST` 钩子在 C# 里实现：把鼠标位置换算到贴图坐标查 120px 宽的 alpha 网格，透明处返回 `HTTRANSPARENT`。
- 60fps `DispatcherTimer` 驱动呼吸/摇摆/倾斜/物理；台词气泡是独立的透明置顶小窗，会跟着宠物移动。
- 脚本保持 ASCII，所有中文都在 `strings.json` 里 —— 这样 Windows PowerShell 5.1 不会因为编码问题把中文读成乱码导致语法错误。

## 已知限制

- 需要 Windows 10/11（WPF 与 .NET Framework 4.x 系统自带）。
- 大小切换只改变显示尺寸，不会重新采样贴图；`assets/pet.png` 是 760px 高，日常 190–400px 显示足够清晰。
