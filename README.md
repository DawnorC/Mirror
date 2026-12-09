# Mirror

一个基于 HarmonyOS NEXT 的镜子应用，使用前置摄像头提供实时预览和常用镜面控制。

## 功能

- 前后摄像头切换与前置镜像
- 1×–10× 变焦：预设倍率、变焦环和侧边滑杆
- 补光亮度与色温调节
- 支持设备上的智感握姿侧边布局
- 可选的人脸俯仰矫正；不可用时回退到普通预览

## 开发

使用 DevEco Studio 打开仓库根目录，并安装与工程配置匹配的 HarmonyOS SDK。首次构建时，在 DevEco Studio 中配置本机调试签名；签名文件和密码不属于本仓库。

应用包名：`com.example.mirror`。项目使用 ArkTS、Stage 模型和单个 `entry` 模块。

## 兼容性

项目面向 HarmonyOS NEXT 手机。智感握姿、人脸分析、相机画面和沉浸材质等能力取决于设备与系统版本；模拟器结果不代表所有真机表现。

## License

本项目采用 MIT License，详见 [LICENSE](LICENSE)。
