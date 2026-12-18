## v1.6.5

### 新增 (New)

* 视频进度条拖动实时预览：拖动进度条时在滑块上方显示对应时间点的实时画面小窗与目标时间，相邻时间段自动预加载
* 新增缩略图性能基准测试套件与极端边界稳定性测试套件，CI 构建成功后依次执行功能回归、性能基准、稳定性三类测试

### 删除 (Removed)

* 无

### 修改 (Changed)

* 版本号升级至 1.6.5
* 进度条交互调整：拖动过程中视频不再跟随滑块实时跳转，仅展示实时预览画面；松开鼠标完成拖动后才跳转至目标位置，并按自动播放设置恢复播放
* 缩略图缓存图片损坏或解码失败时纳入重试链路：点击重试会清除无效缓存并重新执行完整生成流程

### 优化 (Improved)

* 重构缩略图加载与生成逻辑：直接获取原生视频帧像素并在本地降采样生成 320px 宽缩略图，单张生成进入秒级，内存占用与编码耗时明显降低
* 优化解码器配置：缩略图播放器关闭音频解码与磁盘缓存、跳过环路滤波并采用关键帧快速定位，兼容性与生成效率提升
* 缩略图生成改为双解码槽位并行调度，列表首屏缩略图填充速度提升；缓存命中与内存预览命中均毫秒级响应
* 进度条预览帧采用内存 LRU 缓存并自动丢弃快速拖动产生的过期请求，拖动预览更流畅
* 应用退出时按 64MB 上限自动清理最旧的缩略图缓存，缓存跨会话保留且占用有界
* 缩略图缓存目录首次使用时自动创建，缓存命中不再读取源视频文件元数据

### 修复 (Fixed)

* 修复本地磁盘与 U 盘视频缩略图长时间无法加载、失败率过高的问题
* 修复进度条实时预览画面无法显示、拖动预览不可用的问题
* 修复部分文件缩略图生成失败后重试依旧无法加载的问题
* 修复更新器对话框退出应用时未走窗口关闭流程、缩略图缓存清理未执行的问题

## v1.6.4

### 新增 (New)

* 缩略图懒加载与失败重试机制：仅对可视区域条目按需生成，加载中显示进度提示，失败自动重试一次并支持点击重试
* CI 流水线新增 `flutter test` 测试步骤及 100/500/1000+ 文件场景验证用例

### 删除 (Removed)

* 移除无法通过默认模板运行的初始 `widget_test.dart`

### 修改 (Changed)

* 版本号升级至 1.6.4

### 优化 (Improved)

* 缩略图生成队列改为 LIFO 优先级调度，滚动到的最新条目优先生成，解决文件较多时仅前几个文件加载、后续文件长时间无法显示的问题
* 缩略图按可视区域增量加载，超出可视区域条目由列表自动回收渲染资源，避免大量文件时的内存占用与卡顿

### 修复 (Fixed)

* 修复文件数量较多时缩略图仅加载前几个、后续条目不自动刷新的问题

## v1.6.3

### 新增 (New)

* 无

### 删除 (Removed)

* 无

### 修改 (Changed)

* 版本号升级至 1.6.3

### 优化 (Improved)

* 缩略图缓存命中时即时显示，不再排队等待其他缩略图生成，存储界面已生成的缩略图可立即展示
* 使用共享常驻隐藏播放器生成缩略图，避免为每个文件重复创建 mpv 实例与渲染上下文，生成速度大幅提升
* 每个文件生成完成后自动卸载媒体资源，降低长时间生成时的内存占用

### 修复 (Fixed)

* 修复播放队列与存储界面缩略图时有时无、显示延迟过长的问题

## v1.6.2

### 新增 (New)

* 无

### 删除 (Removed)

* 无

### 修改 (Changed)

* 版本号升级至 1.6.2

### 优化 (Improved)

* 缩略图生成时为临时播放器附加 VideoController（离屏渲染上下文），本地磁盘与外界磁盘的视频均可稳定生成并显示缩略图

### 修复 (Fixed)

* 修复 mpv `vo=null` 输出丢弃视频帧导致截图命令始终失败、缩略图无法生成的问题

## v1.6.1

### 新增 (New)

* 存储界面列表对当前播放中的视频应用专属配色与高亮，与播放队列风格保持一致

### 删除 (Removed)

* 无

### 修改 (Changed)

* 版本号升级至 1.6.1

### 优化 (Improved)

* 优化缩略图生成流程：增加媒体元数据与视频帧就绪等待、截图重试，并新增 mpv `screenshot-to-file` 兜底路径，确保各视频缩略图可靠生成
* 缩略图按显示尺寸解码渲染，降低列表滚动时的内存与渲染开销

### 修复 (Fixed)

* 修复缩略图生成失败导致列表中仅显示文件图标的问题

## v1.6.0

### 新增 (New)

* 播放队列与存储界面的文件菜单新增「删除本地文件」选项，支持一键快速删除本地视频文件及其关联字幕
* 播放队列与存储界面的视频列表新增缩略图预览，无需逐个播放即可识别内容

### 删除 (Removed)

* 移除 CI 流水线中的 Android 构建与发布（本版本仅针对 Windows 发布）

### 修改 (Changed)

* 版本号升级至 1.6.0
* 合并上游 dev 分支的依赖更新与修复，适配最新 Flutter stable（更新 google_fonts、media_kit 等依赖，pure_ftp 使用上游修复分支）

### 优化 (Improved)

* 优化播放队列与存储界面的文件操作体验，删除与预览操作不再需要跳转文件夹

### 修复 (Fixed)

* 无

## v1.5.2

### Changelog

* Migrate to MPL-2.0 license
* Add more media type support
* Fix key open subtitle and audio track issue
* Fix popup layer cannot be closed with `Esc` key issue

### 更新日志

* 迁移到 MPL-2.0 许可证
* 添加更多媒体类型支持
* 修复按键打开字幕和音频轨道的问题
* 修复弹出层无法使用 `Esc` 键关闭的问题

## v1.5.1

### Changelog

* Adjusted the playback control bar style in compact layout
* Clicking “Check update” in the Microsoft Store version redirects to the Store page
* Fixed forward and backward issues

### 更新日志

* 调整了紧凑布局下的播放控制栏样式
* 微软商店版本中点击检查更新将跳转至商店页面
* 修复了快退快进的问题

## v1.5.0

### Changelog

* Updated app icon
* Added a stop and an exit button
* Added a playback-speed selector that activates with a touch-and-hold gesture
* Fixed URI handling
* Improved stability and performance

### 更新日志

* 更换应用图标
* 添加停止按钮和退出按钮
* 添加触控长按激活的播放速度选择器
* 修复 uri 处理
* 优化了稳定性和性能

## v1.4.2

### Changelog

* Fix audio cover issue
* Improve uri handling

### 更新日志

* 修复音频封面问题
* 改进 uri 处理

## v1.4.1

### Changelog

* Dynamic FTP streaming url

### 更新日志

* FTP 串流使用动态 url

## v1.4.0

### Changelog

* Supports FTP storage
* Supports adding local folders to the storage list
* Storage list support remote disk and network shortcuts on Windows
* Add Windows installer

### 更新日志

* 支持 FTP 存储
* 支持添加本地文件夹到存储列表
* Windows 版本存储列表支持远程磁盘和网络快捷方式
* 添加 Windows 版本安装器

## v1.3.4

### Changelog

* The Android version allows you to set the screen orientation.
* Add playback speed button.
* Add hotkeys: Step forward `+`, Step backward `-`.

### 更新日志

* 安卓版本可以设置屏幕方向。
* 添加播放速度按钮。
* 添加快捷键：帧进 `+`，帧退 `-`。

## v1.3.3

### Changelog

* Fix issue of not being able to continue playback after startup

### 更新日志

* 修复启动后无法继续播放的问题

## v1.3.2

### Changelog

* Support for custom https ports when adding WebDAV storage

### 更新日志

* 添加 WebDAV 存储时支持自定义 https 端口

## v1.3.1

### Changelog

* The data save location for the Windows version has been changed to `C:\Users\<user>\AppData\Roaming\nini22P\iris`
* Updated upstream dependencies and fixed the issue with switching subtitles in the FVP player backend

### 更新日志

* Windows 版本数据保存位置已修改为 `C:\Users\<user>\AppData\Roaming\nini22P\iris`
* 更新上游依赖，修复 FVP 播放器后端切换字幕的问题

## v1.3.0

### Changelog

* Add [FVP](https://github.com/wang-bin/fvp) player backend (Experimental, with unknown bugs)
* Adding volume adjust
* Add file sort
* Add hotkeys: Volume up ( `Arrow Up` ), Volume down ( `Arrow Down` ), Volume mute ( `Ctrl + M` ), Toggle always on top ( `F10` ), Close currently media file ( `Ctrl + C` ), Exit application ( `Alt + X` )
* Improved some visual effects

### 更新日志

* 添加 [FVP](https://github.com/wang-bin/fvp) 播放器后端（实验性，有未知bug）
* 添加音量调整
* 添加文件排序
* 添加快捷键：提升音量（ `Arrow Up` ）、降低音量（ `Arrow Down` ）、静音（`Ctrl + M`）、切换窗口置顶（ `F10` ）、关闭当前媒体文件（ `Ctrl + C` ）、退出应用（ `Alt + X` ）
* 改进了部分视觉效果

## v1.2.1

### Changelog

* Split APKs by architecture to reduce installation size.

### 更新日志

* 拆分不同架构的 APK 以减小安装包大小

## v1.2.0

### Changelog

* Support jumping to video playback from external clicks (Windows version can play by command line or dragging files to the window)
* Support adjusting brightness and volume gestures (Brightness gestures are not available on Windows version)
* Support playing online links
* Add an option to always start playback from the beginning
* On Android 11 and above, file reading is changed to using the "Manage All Files" permission
* Improved WebDAV connection test function
* Improved some visual effects

### 更新日志

* 支持从外部点击视频跳转播放（Windows 版本可以通过命令行或者拖拽文件到窗口播放）
* 支持调整亮度和音量手势（Windows 版本调整亮度手势不可用）
* 支持播放在线链接
* 添加总是从头开始播放的选项
* Android 11 以上读取文件时改为使用 `管理所有文件` 权限
* 改进 WebDAV 测试连接功能
* 改进了部分视觉效果

## v1.1.1

### Changelog

* Restore old update method for windows version (Double-click the `iris-updater.bat` in the same directory as the executable file to upgrade if you have problems updating.)

### 更新日志

* windows 版本恢复为旧的更新方式（更新出问题的可双击打开可执行文件同级目录下的 `iris-updater.bat` 升级）

## v1.1.0

### Breaking Changes

* All configurations will be cleared. Please reconfigure

### Changlog

* Display all local storage
* Support playback history
* Support random playback
* Support loop playback
* Support video zoom

### 重大变更

* 所有配置将被清空，请重新配置

### 更新日志

* 显示所有本地存储
* 支持播放历史
* 支持随机播放
* 支持循环播放
* 支持视频缩放

## v1.0.3

### Changelog

* Improve Windows version installation updates
* Fixes an issue where subtitles may not be found

### 更新日志

* 改进 Windows 版本安装更新
* 修复可能无法找到字幕的问题

## v1.0.2

### Changelog

* Support for switching built-in audio tracks
* Reduce package size for Windows version

### 更新日志

* 支持切换内置音轨
* 减小 Windows 版本包体大小

## v1.0.1

### Changelog

* Windows version support auto update

### 更新日志

* Windows 版本支持自动更新

## v1.0.0

### Changelog

* Supports WebDAV and local storage video playback

### 更新日志

* 支持 WebDAV 和本地存储视频播放
