## v1.6.6

### 新增 (New)

* 软件关闭时自动清理缩略图缓存（按 64MB 容量上限删除最旧条目），占用有界且缓存跨会话保留
* 缩略图大小限制机制：生成时缩放至 320px 宽、单文件缓存体积超限自动重建
* CI 流水线新增 `flutter test` 测试步骤及缩略图单元测试用例

### 删除 (Removed)

* 移除无法通过默认模板运行的初始 `widget_test.dart`

### 修改 (Changed)

* 版本号升级至 1.6.6
* 更新器对话框退出应用改为走窗口关闭流程（同步清理缩略图缓存）

### 优化 (Improved)

* 缩略图 seek 改为跳转最近关键帧，避免精确 seek 在大文件软解码下逐帧解码数十秒，生成速度恢复至秒级
* 缩略图缓存命中不再读取源视频文件元数据，本地磁盘与外界磁盘重开应用时均毫秒级显示
* 缩略图生成帧缩放至缩略图尺寸后再截图，大文件（4K/2GB+）的截图与编码耗时大幅下降，滚动到新条目数秒内响应
* 缩短截图等待与重试间隔、收紧生成超时，加快单文件生成节奏

### 修复 (Fixed)

* 修复打开播放队列或存储界面时因缩略图生成崩溃导致应用卡死闪退的问题（缩略图播放器改为软件解码，避免视频滤镜处理硬件解码帧时崩溃）
* 修复部分文件缩略图生成失败后重试依旧无法加载的问题
* 修复文件数量较多时缩略图仅加载前几个、后续条目不自动刷新的问题

## v1.6.5

### 新增 (New)

* 缩略图缓存图片损坏或解码失败时自动纳入重试链路：点击重试会清除无效缓存并重新执行完整生成流程

### 删除 (Removed)

* 无

### 修改 (Changed)

* 版本号升级至 1.6.5

### 优化 (Improved)

* 重试请求与进行中的生成任务合并（加入等待而非丢弃），确保用户点击重试时能完整重置状态、重新执行全链路生成
* 共享播放器连续生成后出现静默失败时自动重建，避免劣化状态导致后续缩略图全部失败且重试无效
* 视频时长信息缺失时降级为截取首帧，提升特殊封装格式文件的缩略图成功率

### 修复 (Fixed)

* 修复部分文件缩略图生成失败后重试依旧无法加载的问题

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
