#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status,
# treat unset variables as an error, and catch pipeline failures.
set -Eeuo pipefail

# Define operational directories relative to this script location
KERNEL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$KERNEL_DIR"

OUT_DIR="$KERNEL_DIR/out"
TC_DIR="$KERNEL_DIR/toolchains"
CLANG_DIR="$TC_DIR/clang-r547379"
ANYKERNEL_DIR="$KERNEL_DIR/AnyKernel3"

# Configurations matching your hardware target
CONFIG_FILE="samurai_defconfig"
DEFCONFIG_FILE="$KERNEL_DIR/arch/arm64/configs/$CONFIG_FILE"
KERNEL_NAME="samurai-4.14.357"

ANYKERNEL_REPO="https://github.com/zahid5656/AnyKernel3.git"
ANYKERNEL_BRANCH="main"

# Global compilation flags (The Final Verdict applied)
export ARCH=arm64
export SUBARCH=arm64
export KBUILD_BUILD_USER=samurai
export KBUILD_BUILD_HOST=titanXnayem
export KBUILD_BUILD_VERSION=1

# Output styling elements
GREEN='\033[1;32m'
RED='\033[1;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

info() { echo -e "${GREEN}[INFO] $*${NC}"; }
warn() { echo -e "${YELLOW}[WARN] $*${NC}"; }
fail() { echo -e "${RED}[ERROR] $*${NC}" >&2; exit 1; }

# Install critical underlying compilation systems locally if missing
install_dependencies() {
    info "Verifying local system toolchain package state..."
    local apt=(apt-get)
    if command -v sudo >/dev/null 2>&1; then apt=(sudo apt-get); fi

    "${apt[@]}" update -qq
    "${apt[@]}" install -y -qq bc bison build-essential ccache cpio curl \
        device-tree-compiler flex gcc-aarch64-linux-gnu gcc-arm-linux-gnueabi \
        git libelf-dev libncurses-dev libssl-dev python3 rsync unzip wget zip zlib1g-dev
}

# Fetch crDroid Optimized Clang (r547379) locally if not cached
download_clang() {
    if [[ -x "$CLANG_DIR/bin/clang" ]]; then
        info "Using existing cached Clang framework instance at: $CLANG_DIR"
        return
    fi
    rm -rf "$CLANG_DIR"
    mkdir -p "$TC_DIR"
    info "Downloading AOSP Clang toolchain target distribution (r547379)..."
    git clone --depth=1 https://gitlab.com/alphadroid-project/prebuilts_clang_host_linux-x86_clang-r547379.git "$CLANG_DIR"
    [[ -x "$CLANG_DIR/bin/clang" ]] || fail "Clang engine deployment verification failed!"
}

# Integrate Core KernelSU-Next (Legacy 3.2 Track)
integrate_ksu_next() {
    info "Checking KernelSU-Next integration tracks..."
    curl -LSs "https://githubusercontent.com" | bash -s legacy
    [[ -d "KernelSU-Next/.git" ]] || fail "KernelSU-Next submodule mapping failed!"
    KSU_SHORT=$(git -C KernelSU-Next rev-parse --short=12 HEAD)
    export KSU_SHORT
}

# Grab SuSFS Source Files and Inject Runtime Inline Code Blocks
inject_susfs_engine() {
    info "Downloading SuSFS structural maps..."
    rm -rf "$KERNEL_DIR/susfs_source"
    git clone --depth=1 https://gitlab.com "$KERNEL_DIR/susfs_source"

    cp -r "$KERNEL_DIR/susfs_source/kernel"/* ./kernel/
    cp "$KERNEL_DIR/susfs_source/include/linux/susfs.h" ./include/linux/
    rm -rf "$KERNEL_DIR/susfs_source"

    info "Executing inline safe text injection patterns for SuSFS hooks..."
    # Safe checks: only inject if the unique string marker isn't present yet
    if ! grep -q "CONFIG_SUSFS" fs/open.c; then
        sed -i '/long do_sys_openat2/i #ifdef CONFIG_SUSFS\nextern int susfs_openat_check_path(int dfd, const char __user *filename);\n#endif' fs/open.c
        sed -i '/long do_sys_openat2/a {\n#ifdef CONFIG_SUSFS\n\tint error = susfs_openat_check_path(dfd, filename);\n\tif (error < 0) return error;\n#endif' fs/open.c
    fi

    if ! grep -q "CONFIG_SUSFS" fs/stat.c; then
        sed -i '/int vfs_statx/i #ifdef CONFIG_SUSFS\nextern int susfs_stat_check_path(int dfd, const char __user *filename, int flags);\n#endif' fs/stat.c
        sed -i '/int vfs_statx/a {\n#ifdef CONFIG_SUSFS\n\tint error = susfs_stat_check_path(dfd, filename, flags);\n\tif (error < 0) return error;\n#endif' fs/stat.c
    fi

    if ! grep -q "CONFIG_SUSFS" KernelSU-Next/kernel/ksu.c; then
        sed -i '/static int ksu_handle_faccessat/i #ifdef CONFIG_SUSFS\nextern bool susfs_is_susfs_path(struct path *path);\n#endif' KernelSU-Next/kernel/ksu.c
        sed -i '/ksu_handle_faccessat/a \ \ \ \ #ifdef CONFIG_SUSFS\n\ \ \ \ if (susfs_is_susfs_path(path)) return 0;\n\ \ \ \ #endif' KernelSU-Next/kernel/ksu.c
    fi
}

# Align compilation and optimization flags safely inside defconfig
configure_defconfig() {
    info "Rebuilding configuration matrix inside $CONFIG_FILE..."
    [[ -f "$DEFCONFIG_FILE" ]] || fail "Target defconfig file does not exist!"

    # Strip legacy or conflicting elements cleanly
    sed -i -e '/CONFIG_KPROBES/d' -e '/CONFIG_KRETPROBES/d' -e '/CONFIG_KPROBE_EVENTS/d' -e '/CONFIG_KSU/d' "$DEFCONFIG_FILE"
    sed -i -e '/CONFIG_CC_OPTIMIZE/d' -e '/CONFIG_LTO/d' -e '/CONFIG_THINLTO/d' "$DEFCONFIG_FILE"
    sed -i -e '/CONFIG_SUSFS/d' "$DEFCONFIG_FILE"

    # Write Kprobes structures
    {
        echo "CONFIG_KPROBES=y"
        echo "CONFIG_KRETPROBES=y"
        echo "CONFIG_KPROBE_EVENTS=y"
        echo "CONFIG_KSU=y"
        echo "CONFIG_KSU_KPROBES_HOOK=y"
        echo "# CONFIG_KSU_MANUAL_HOOK is not set"
        # Write SuSFS engine parameters
        echo "CONFIG_SUSFS=y"
        echo "CONFIG_SUSFS_SMART_HIDE=y"
        echo "CONFIG_SUSFS_HIDE_KSU=y"
        # Force stable fast -O2 execution + ThinLTO rules
        echo "CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE=y"
        echo "CONFIG_LTO=y"
        echo "CONFIG_LTO_CLANG=y"
        echo "CONFIG_THINLTO=y"
    } >> "$DEFCONFIG_FILE"
}

# Run build engine checks to verify configurations map cleanly to output
verify_and_compile() {
    export PATH="$CLANG_DIR/bin:$PATH"

    # Configure local CC compiler rules with ccache fallback
    if command -v ccache >/dev/null 2>&1; then
        export CC="ccache clang"
        ccache --set-config=max_size=10G >/dev/null 2>&1 || true
    else
        export CC="clang"
        warn "ccache not found. Initial build times will be slower."
    fi

    info "Generating internal out/.config parameters..."
    make O="$OUT_DIR" ARCH=arm64 "$CONFIG_FILE"

    info "Starting kernel compilation pipeline using $(nproc --all) computing cores..."
    make -j"$(nproc --all)" \
        O="$OUT_DIR" \
        ARCH=arm64 \
        CC="$CC" \
        LLVM=1 \
        LLVM_IAS=1 \
        CLANG_TRIPLE=aarch64-linux-gnu- \
        CROSS_COMPILE=aarch64-linux-gnu- \
        CROSS_COMPILE_ARM32=arm-linux-gnueabi-
}

# Collect compiled images and bundle inside flashable flash architecture zip
package_distribution() {
    local target_image=""
    if [[ -s "$OUT_DIR/arch/arm64/boot/Image.gz-dtb" ]]; then
        target_image="$OUT_DIR/arch/arm64/boot/Image.gz-dtb"
    elif [[ -s "$OUT_DIR/arch/arm64/boot/Image.gz" ]]; then
        target_image="$OUT_DIR/arch/arm64/boot/Image.gz"
    else
        fail "Compiled kernel binary image outputs could not be discovered!"
    fi

    info "Fetching AnyKernel3 template distribution structure..."
    rm -rf "$ANYKERNEL_DIR"
    git clone --depth=1 --branch "$ANYKERNEL_BRANCH" "$ANYKERNEL_REPO" "$ANYKERNEL_DIR"
    rm -rf "$ANYKERNEL_DIR/.git"

    cp -f "$target_image" "$ANYKERNEL_DIR/"
    if [[ -s "$OUT_DIR/arch/arm64/boot/dtbo.img" ]]; then
        cp -f "$OUT_DIR/arch/arm64/boot/dtbo.img" "$ANYKERNEL_DIR/"
    fi

    local timestamp
    timestamp=$(date +'%d%m%Y-%H%M')
    local zip_name="${KERNEL_NAME}-${timestamp}-LocalAutomated-${KSU_SHORT}.zip"

    info "Compressing deployment bundle: ${zip_name}"
    cd "$ANYKERNEL_DIR"
    zip -r9 "$KERNEL_DIR/$zip_name" ./* >/dev/null
    cd "$KERNEL_DIR"

    rm -rf "$ANYKERNEL_DIR"
    info "SUCCESS! Your flashable kernel ZIP is available at: $KERNEL_DIR/$zip_name"
}

# Runtime execution order
#install_dependencies
download_clang
#integrate_ksu_next
#inject_susfs_engine
#configure_defconfig
verify_and_compile
package_distribution
