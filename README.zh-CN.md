# RayLiminal

[English](README.md)

RayLiminal 是基于 Godot 4.5 构建的三自由度（3DoF）工作区，可以显示屏幕和应用。无需连接眼镜也可运行。未开启追踪时，视角保持不动。RayLiminal 与网页版 RayNeoPlus 工作台是两个独立的项目。

<img width="1920" height="1080" alt="image" src="https://github.com/user-attachments/assets/b0e4bb9c-758a-4a12-9a76-60115cc64304" />

## 运行

在 Godot 4.5 中导入 `project.godot`，打开主场景后按 F6，或在任意场景中按 F5。也可以在 RayLiminal 项目目录中运行以下命令。

```sh
godot --path .
```

选择显示器后点击「显示 3D 场景」。在目标显示器的工具栏上添加和排列面板、重新居中，或用「面板工具」设置间距及重置布局。主窗口用于显示器选择、追踪和语言设置。

## Android 外接显示器

连接眼镜或显示器，然后在「工作区 → 选择显示器」中选择它。请通过 ADB 启动 Shizuku，然后从眼镜工具栏打开已安装的应用。授权后，RayLiminal 会自动连接 Shizuku。首次打开应用列表时，手机会显示授权提示。手机上的**触控板**默认以竖屏全屏打开。点击**旋转**可切换横竖屏，点击**应用**或**布局**可切换应用操作与窗口排列模式，也可直接访问**打开应用**、**重新居中**和**窗口工具**。移除 RayLiminal 屏幕时，系统会关闭该虚拟显示器上的 Android 任务。

在眼镜的应用列表中，点击应用旁的「设置」，可选择标准、可调整大小的窗口或手机小屏布局。RayLiminal 会记住每个应用的选择，并在下次将它打开到新屏幕时应用。小屏布局使用约 420 dp 宽的竖屏。Android 成功以可调整大小的窗口打开应用后，可通过「窗口工具 → 在此屏幕打开应用」在同一屏幕上再打开其他应用。新增应用只在当前会话中共享此虚拟显示器。

在 Android 设置中配对蓝牙鼠标和键盘，或使用兼容的 USB 集线器连接。外接工作区启动后，鼠标可移动工作区光标，滚轮可滚动，键盘输入会发送到选中的应用。手机触控板上的 **Send text** 会输入草稿，**Enter** 会输入草稿并按下回车。草稿为空时也可以按回车。如果应用在横屏下显示异常，请选中它的屏幕，再选择「窗口工具 → 转为竖屏」。

在 Android 13 上启动有线外接输出并连接 Shizuku 后，可在触控板中点击 **Phone screen off** 关闭手机屏幕。屏幕熄灭后仍可使用触控板。点击 **Phone screen on** 可恢复显示，也可用侧键将手机屏幕关闭后再打开。此功能已在一台运行 Android 13 的三星手机上实测。[显示器电源说明](docs/android-display-power.md)

外接输出会启动前台服务以维持会话。Android 暂停 Godot 的手机窗口时，外接显示器会在最后的窗口位置继续显示收到的应用画面。Godot 场景恢复后，头部追踪和布局更新也会恢复。持续输出取决于手机是否保持外接显示器和应用渲染界面处于活动状态。

## Linux 屏幕

在 RayLiminal 中打开「安装」页面，选择安装所需依赖并确认系统提示。然后打开「工作区」页面，选择眼镜或外接显示器，再点击「输出 3D 场景」。在 Plasma Wayland 上，可在同一页面管理屏幕权限。若没有与当前 KWin 版本匹配的指针效果，安装程序会在本机编译。更新指针后，如果主窗口提示，请注销并重新登录，KWin 才会使用新版本。提示中会说明在此之前无法使用的功能。

请在眼镜工具栏中选择「添加屏幕」。屏幕会显示为一个空窗口，用法与显示器相同，可按需添加多个。「移除屏幕」或标题栏上的 x 可将其移除。

**在 Plasma Wayland 上**，屏幕是当前桌面会话的虚拟显示器。将鼠标移到屏幕上，用 KDE 自带的启动器打开应用，也可像在真实显示器之间那样移动窗口。KDE 的显示器布局会与眼镜中的屏幕位置保持一致：左右或上下相邻的屏幕在 KDE 中也相邻，因此可以在它们之间拖动窗口和文件。真实显示器的位置不变。启动器和新窗口会在正在使用的屏幕上打开。移除屏幕后，其中的窗口会回到桌面，应用继续运行。要在屏幕和工具栏之间移动鼠标，需要启用 KDE 的 **RayLiminal Spatial Pointer** 桌面特效。KDE 只会请求一次鼠标和键盘操作权限。桌面上出现询问之前，眼镜工具栏会先提示。请选择允许，并保持选项为选中状态。之后重启 RayLiminal 也会沿用该权限。KDE 按启动方式分别保存权限，因此从应用菜单改为终端启动时会再询问一次。在 Plasma 6.6 上，添加第二个、第三个屏幕时也会各询问一次，因为每个屏幕需要有自己的应用名称，KDE 才能区分它们。为此，RayLiminal 会在 `~/.local/share/applications` 中放入 `RayLiminal2.desktop` 等隐藏的小文件。

**在其他桌面上**，屏幕是独立的 X11 显示器，带有一个小型窗口管理器。桌面自带的启动器无法在其中打开应用，因此由 RayLiminal 的启动器打开。添加屏幕时启动器会自动打开。之后可用「窗口工具 → 打开应用」在同一屏幕上再打开应用，用「窗口工具 → 切换应用」依次切换。桌面上已打开的窗口无法移到这里，移除屏幕时其中的应用会关闭。

在眼镜中点击屏幕，然后选择「窗口工具 → 屏幕分辨率」，即可单独更改该屏幕的设置。工作区会记住此设置。Android 和 RayLiminal 管理的 Windows 虚拟屏幕会就地调整显示器分辨率。Windows 菜单只列出当前方向可用的预设。通过「捕获现有显示器」打开的屏幕保留 Windows 系统显示模式，此设置仅限制捕获画面。Linux 的实际画面大小取决于源画面，包括 Xvfb 和较旧版本的 Plasma。

「窗口工具 → 工作区」还可通过系统对话框使用「分享整个显示器」和「分享桌面窗口」，分享的内容只能查看。

## 眼镜内控制

Linux 或 Android 开启外接显示输出后，使用眼镜中的工具栏添加屏幕（Android 上为打开应用）、切换布局模式和重新居中。关闭窗口时会保留其他窗口的位置。

- 在 Linux 上，将鼠标移到眼镜的输出画面。在**应用**模式下，可点击、滚动和输入。在**布局**模式下，按住左键拖动可移动面板，按住右键拖动可旋转，滚轮可缩放，Shift 加滚轮可调整距离。按 F2 切换模式，按 F3 重新居中。
- 在 Plasma 上，**Meta+Shift+G** 可在眼镜和桌面之间切换键盘和鼠标，所有窗口保持打开。切换到桌面后，眼镜画面会显示提示条，点击该画面也可返回。如果没有打开屏幕，请自行将鼠标移出眼镜屏幕。可在「系统设置 → 键盘 → 快捷键」的 KWin 项中更改该快捷键。**Meta+Shift+Backspace** 可移除所有屏幕，应用继续运行。
- 在 Linux 上，**Meta+Shift+X** 可关闭眼镜画面，Esc 键会发送给屏幕上的应用。在 Plasma 上，可在与 Meta+Shift+G 相同的位置更改该快捷键。也可在主窗口中点击**显示器 → 停止输出**关闭画面。
- 在 Android 上，启动外接输出后，在手机上点击**触控板**。滑动移动光标，轻触执行点击。在应用模式下双指滑动可滚动，在布局模式下双指捏合可缩放面板。单指长按可拖动。在布局模式下，双指轻触可开始旋转面板，再轻触一次结束。也可使用触控板上的文本输入框或返回按钮。Android 和 Shizuku 权限提示会显示在手机上。

## Windows 屏幕

需要虚拟屏幕时，在 RayLiminal 的 Windows 管理界面点击「安装 → 安装虚拟显示器驱动」，并允许 Windows 管理员提示。程序会下载并校验指定版本的签名驱动。首次安装会准备四个虚拟显示器。点击工作区的「添加屏幕」时会临时连接一个，移除屏幕或退出时会将其断开。已经安装驱动时，程序会使用现有设置。

在「工作区」页面选择实体显示器并点击「输出 3D 场景」，也可以进入 VR。在「窗口工具 → 工作区」中可选择「捕获现有显示器」。如果没有安装虚拟显示器驱动，「添加屏幕」会直接打开现有显示器列表。屏幕使用当前的 Windows 桌面会话，应用可以在显示器之间移动。部分应用的快捷键、标题栏操作或原始输入需要原生桌面焦点。

## RayNeo GT / GT Max 头部追踪

Linux、Android 和 Windows 均通过 USB 直接读取 IMU 原始报告，并使用 RayLiminal 的共用追踪代码。通过 USB-C 连接眼镜，关闭其他眼镜控制应用，然后开启**眼镜追踪**。状态栏提示正在追踪后，请面向正前方，点击**重新居中**或按 R。预览和外接屏幕上的 3D 场景使用相同的头部朝向。追踪中断时画面会保持最后的姿态，收到有效数据后会重新居中。

### USB 访问权限

在 Linux 上，如果状态栏提示 USB 访问被拒绝，请点击旁边的**允许眼镜追踪**并确认系统提示，然后断开眼镜并重新连接。

在 Android 上，请在系统提示中允许访问 USB 设备。追踪使用 Android 的 USB 主机功能，无需 Shizuku。在 Windows 上，请将 `rayliminal-tracking.exe` 和 `RayLiminal.exe` 放在同一文件夹。辅助程序通过 Windows HID 驱动打开 GT 系列的控制接口。

USB 适配器负责访问设备并开启或关闭 IMU 数据流。`tracking/rayneo_imu.gd` 负责数据包分帧、主板识别、时间戳处理、坐标轴转换和结合重力的陀螺仪数据融合。当前滤波器利用重力校正俯仰和滚转，偏航仍可能漂移。还需要使用实机验证 GT Max 在 Linux 和 Windows 上能否读取 HID 报告、Android 输出视频时能否访问 USB，以及三个平台上的坐标轴方向、漂移和重新连接表现。

协议参考资料包括采用 MIT 许可证的 [RayNeo USB SDK](https://github.com/wheaney/RayNeo-Air-3S-Pro-OpenVR)、[DroidDeck 的 Android USB 实现说明](https://github.com/Droid-Deck/DroidDeck/blob/main/docs/third-party/rayneo/README.md)和 [XR Linux Driver 的机型与坐标轴映射](https://github.com/wheaney/XRLinuxDriver/blob/main/src/devices/rayneo.c)。原生适配器和共用滤波器均在 RayLiminal 中实现。

RayLiminal 的启动器在 Android 上是工具栏中的「打开应用」，在 Plasma 以外的 Linux 桌面上位于「窗口工具」中。输入文字进行搜索，用方向键移动，按 Enter 打开选中的应用。最近使用的应用排在最前面。可通过窗口标题栏移动、最大化、还原或关闭窗口，并拖动右下角调整大小。标题栏上的圆形按钮，或「窗口工具 → 跟随头部转动」，可让一个窗口保持在视野内。小幅转头时窗口不动，转动较大时窗口会平稳跟上。拖动窗口可选择它在视野中的位置。用同样的方式关闭后，窗口会留在当前看到的位置。在 Android、Plasma 和 RayLiminal 管理的 Windows 虚拟屏幕上，旁边还有一个按钮，可将屏幕转为竖屏或转回横屏，其中的应用会按新的形状重新排列内容。工作区会记住这一设置。新窗口默认以 1920 × 1080、60 FPS 捕获，可在主界面设置，也可选择 20、30 或 120 FPS。Plasma 的虚拟显示器以 60 Hz 运行，因此屏幕最高为 60 FPS，分享的显示器或窗口可达到 120。在 Android 上，120 FPS 需要 Android 14 和以 120 Hz 运行的手机屏幕。在「窗口工具 → 工作区」中保存及载入命名工作区、调整间距或重置布局。载入的屏幕是空的。旧版本保存的每个应用窗口都会变成一个屏幕。

在空间显示器或 VR 中选择「窗口工具 → 工作区 → 显示运行状态」。浮层会显示工作区渲染帧率、捕获目标帧率，以及每个屏幕的新帧接收速率。如果捕获后端跳过重复帧，静止的屏幕可能显示 0 FPS。可在同一菜单关闭浮层。

## 原生 VR 模式

在 Linux 或 Windows 上将头显连接到 OpenXR 运行时。使用 WiVRn 时，请先将头显连接到服务器。点击**进入 VR**后，头显会显示空间工作区，桌面控制界面仍可使用。如果正在使用兼容性渲染器，点击**进入 VR**后会询问是否使用 Mobile 渲染器重启。重启后会恢复保存的布局，应用面板需要重新打开。点击**退出 VR**可停止头显渲染并保留桌面工作区。

从 Linux 压缩包直接启动 VR：

```sh
./RayLiminal.x86_64 --rendering-method mobile --xr-mode on -- --vr
```

从源码目录运行 `godot --path . --rendering-method mobile --xr-mode on -- --vr`。按住 A 或 X 约 0.7 秒，使用头显自己的重新居中功能，或点击**重新居中**可重置偏航角。VR 抵消头部位移，同时保留双眼间距。在使用 WiVRn 的 Quest 上，可以按住右手柄的 Oculus 或 Meta 键，让头显重新居中。RayLiminal 使用 OpenXR 的本地追踪空间接收该事件。

## 界面语言

使用**设置**中的语言选择菜单，可在英语和简体中文之间切换。选择**系统语言**后，界面语言会跟随操作系统。应用会将选择保存在本地。原生对话框和其他程序提供的诊断信息使用各自的语言设置。

应用内置的中文字体 RayLiminal Sans SC 是 [Noto Sans CJK SC](https://github.com/notofonts/noto-cjk/tree/main/Sans/OTF/SimplifiedChinese) 的子集，采用 [SIL 开放字体许可证](assets/OFL-RayLiminalSansSC.txt)。如果新增翻译使用了当前字体子集未覆盖的字形，请更新随应用附带的字体。

## 刷新率与采样率

RayNeo 标注的面板刷新率为 [2D 模式 120 Hz、3D 模式 60 Hz](https://www.rayneo.com/blogs/news/rayneo-gt-max-refresh-rate-ppd-explained)。GT Max 通过 USB 提供 IMU 数据的速率及延迟尚未确认。[RayNeo Spatial 报告](https://github.com/william2535/ray-neo-fix/releases)称，Air 4 Pro 在一套测试环境中约为 118 Hz。

## 项目结构

- `ui/` 存放主场景和控制界面。
- `spatial/` 存放 3D 工作区和演示面板。
- `displays/` 存放各平台的显示适配器和独立输出窗口。
- `tracking/` 存放共用的 USB 报告解析和 IMU 数据融合。

`spatial/spatial_workspace.gd` 管理面板摆放、透视摄像机和命中检测，并接收纹理及 Godot 坐标系下的四元数。渲染可以在复用面板纹理的同时响应头部朝向的变化。`ui/main.gd` 提供头部姿态和面板内容来源。Godot 将渲染结果呈现在应用窗口中。

各平台共用 Godot 渲染器。Android 提供虚拟显示和外接场景输出，Linux 在 Plasma 上提供虚拟显示器，在其他桌面上提供独立的 X11 显示器。Linux、Android 和 Windows 各自使用原生 USB 接口，并共用姿态处理代码。眼镜控制和固件功能仍需实现相应的原生接口。

## 冒烟测试

```sh
godot --headless --path . -- --smoke-test
godot --headless --path . --script tests/rayneo_tracking.gd
godot --headless --path . --script tests/vr_pose.gd
```

在图形桌面上或通过 Xvfb 运行测试时，可以去掉 `--headless`，额外检查渲染预览中是否包含面板。冒烟测试覆盖根据头部姿态选择面板、未开启追踪时视角保持不动、重新居中、显示画面、恢复演示纹理，以及编辑并重新加载面板变换。

## 构建测试包

请使用 Godot 4.5.1 及其配套的导出模板。要构建包含原生接口的 APK，请在 Godot 中配置 Android SDK、JDK 17 和调试签名密钥库，并在终端中设置 `ANDROID_SDK_ROOT` 和 `JAVA_HOME`。安装与 Godot 版本配套的 Android 构建模板，以及 Android SDK Platform 35、Build Tools 35.0.0 和 NDK 28.1.13356709。构建脚本会将原生接口、Shizuku Provider 及固定版本的依赖加入生成的 Gradle 项目，然后导出经过调试签名的 ARM64 APK。Windows 构建脚本需要支持 C++20 的 MinGW-w64 x86-64 工具链。分发时请将三个可执行文件和 `install-vdd.ps1` 放在一起。

```sh
mkdir -p dist
./linux_bridge/build.sh
./windows_bridge/build.sh
./android_bridge/build-apk.sh
```

在 Android 应用列表中，点按**固定**可将应用放在最近使用的应用上方。主窗口的**快捷键**设置可更改布局、重新居中、最大化和打开操作的按键。
