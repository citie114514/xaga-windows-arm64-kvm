# AltasVM ARM64 来宾显卡驱动 · Test03

这组三个补丁用于 Windows ARM64 来宾的 VirtIO-GPU WDDM 内核驱动。上游为 [Droid-VM/virtio-drivers-windows-rs](https://github.com/Droid-VM/virtio-drivers-windows-rs/tree/c386080b7f412d0666a1009d3343d5ce49e5efe6) 的 `wingpu` 分支，作者和贡献者见上游提交历史。上游工作区 `Cargo.toml` 标注 `CC BY-NC-SA`，这组改动沿用该许可。

**实验版本，安装时有蓝屏报告。** 目前缺少可读转储，无法确认故障点。Test03c 只调整证书导入，内核代码相同。此目录不含用户态驱动、Android 渲染后端、签名或安装包。编译通过不能证明 PanVK 或 AHardwareBuffer 渲染成功。

## 从上游重建

在 Linux 或 WSL 中，从本目录开始。使用新检出的源码目录，按顺序应用补丁。

```bash
set -eu
patches="$PWD"
work=$(mktemp -d)
git clone --branch wingpu https://github.com/Droid-VM/virtio-drivers-windows-rs.git "$work/kmd"
cd "$work/kmd"
git checkout --detach c386080b7f412d0666a1009d3343d5ce49e5efe6
for patch in 01-arm64 02-venus 03-checkpoints; do
    git apply --check "$patches/$patch.patch"
    git apply "$patches/$patch.patch"
done
```

1. `01-arm64` 选择 `aarch64-pc-windows-msvc`，只重建 `core` 和 `alloc`。
2. `02-venus` 将系统上下文的 capset 和掩码从 Virgl2 改为 Venus。
3. `03-checkpoints` 在被动级别记录最多 96 个 `T03_` 检查点。`seen` 为累计位掩码，分页、呈现、提交、虚拟提交、设置根页表、查询根页表大小依次对应 `01/02/04/08/10/20`（十六进制）。只有后续检查点才会记录这些位，日志为空不能排除已执行过相关回调。

复核环境使用 Rust nightly `1.103.0-nightly (6f5af70d5 2026-12-25)`、`rust-src`、`clang-cl`（Clang 18）、libclang 和 `llvm-lib`。将 `Microsoft.Windows.SDK.CPP` 和 `Microsoft.Windows.WDK.ARM64` 两个 NuGet 包的 `c` 目录合并为 SDK 根目录。包版本均为 `10.0.26100.6584`，内部头文件和库目录版本为 `10.0.26100.0`。

按上游 README 配置源码根目录的 `ewdk.env`，设置 `VCTOOLSDIR`、`WINSDKDIR`、`WINSDKVER=10.0.26100.0` 和 `VFSOVERLAY`。Clang 的 VFS 映射需要忽略大小写，将 `/winsys/sdk/Include` 指向 SDK 的 `Include`。准备好 Cargo 依赖缓存后运行以下命令，首次联网获取依赖时去掉 `--offline`。

```bash
cargo build --offline --locked -p virtio-gpu-wddm-rs --features bringup-diagnostics
cp target/aarch64-pc-windows-msvc/debug/virtio_gpu_wddm_rs.dll virtio_wddm_rs.sys
```

链接配置已包含 `/DRIVER`、`/KERNEL` 和 `/ENTRY:driver_entry`。复制得到的是未签名的内核映像。保留同一次构建的 PDB 供转储分析，另行打包和测试签名。
