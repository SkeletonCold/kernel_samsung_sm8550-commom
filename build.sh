#!/bin/bash
set -Eeuo pipefail

# Static constants
BUILD_START=$(date +"%s")
blue='\033[1;94m'
yellow='\033[1;33m'
nocol='\033[0m'
green='\033[1;32m'
red='\033[1;31m'
KERNELDIR=$PWD
trap 'error_handler $LINENO' ERR

echo -e " $yellow #####|                 Kernel Build Script                  |########$nocol "
echo -e " $yellow #####|     Choose Correct options as required when asked    |##########$nocol "
echo -e " $yellow #####| To use specific AOSP clang version, edit this script |######$nocol "
echo -e " $yellow #####|   and specify correct clang version and install dir  |#####$nocol "
echo -e " $yellow #####|   Configure PATCH_SUSFS, ENABLE_KSU[_NEXT], etc. at  |########$nocol "
echo -e " $yellow #####|       top of the script to enable KernelSU patches   |######### $nocol"
echo  # Blank line
echo  # Blank line

# -------------------------------- | Dependencies |--------------------------------------------------------------#
# Uncomment Next 4 lines to install all necessary dependencies for kernel Compiling.

#sudo apt-get update && sudo apt-get install -y \
#  build-essential libncurses-dev bison flex libssl-dev libelf-dev bc \
#  dwarves fakeroot git clang llvm lld lldb \
#  gcc-aarch64-linux-gnu gcc-arm-linux-gnueabihf gcc-arm-linux-gnueabi patch

# ---------------------------------------------------------------------------------------------------------------- #
# ---------------------------| EXPORTS and Directory Setup |------------------------------------------------------ #
KERNEL_DEFCONFIG="${KERNEL_DEFCONFIG:-gki_defconfig}"  # Looks for defconfig in arch/<exported_arch>/configs/
ANYKERNEL3_DIR=$PWD/AnyKernel3/ # Required by the function zip_kernel
AK3_REPO="${AK3_REPO:-https://github.com/akm-04/AnyKernel3.git}"
AK3_BRANCH="${AK3_BRANCH:-dm3q}"
MODULES_NAME="Kernel_Modules-Magisk"


# Setup the main directory where build tools are located / will be cloned
# Directory structure under $TOOLCHAIN_DIR:
#
# $TOOLCHAIN_DIR/
# ├── clang-<version>/       # e.g. clang-r547379
# │   └── bin/
# │       └── clang
# ├── gas/
# │   └── linux-x86/          # prebuilt GNU assembler
# └── build-tools/
#     └── path/
#         └── linux-x86/      # Android SDK build-tools
#
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-$HOME/Git/Clang}"

# Clang version Setup
CLANG_VERSION="${CLANG_VERSION:-clang-r547379}"
CLANG_DIR="$TOOLCHAIN_DIR/$CLANG_VERSION"
CLANG_BINARY="$CLANG_DIR/bin/clang"

# An array that stores all make command, edit it as required. These options will be used throughout the script
MAKE_FLAGS=( \
  O=out \
  CC=clang \
  LD=ld.lld \
  LLVM=1 \
  LLVM_IAS=1 \
)

# ---------------------------------------------------------------------------- #
#                                Function Options                              #
# ---------------------------------------------------------------------------- #

ARTIFACT="Image.gz"      # Final kernel artifact filename
# Make target: Image.gz (only the boot kernel) or all (upstream's default,
# also builds modules/dtbs). "all" is the exact target the upstream working
# release used, if Image.gz-only turns out to behave differently.
BUILD_TARGET="${BUILD_TARGET:-$ARTIFACT}"
BUILD_MODULES="${BUILD_MODULES:-n}"        # Build modules? (y = yes, n = no)
ENABLE_BREAKPOINTS="${ENABLE_BREAKPOINTS:-0}"     # Enable script breakpoints for manual steps verification (1 = on, 0 = off)

# Non-interactive mode (GitHub Actions / scripts). 1 = never prompt.
ASSUME_YES="${ASSUME_YES:-0}"
# Final zip name (without timestamp). If empty the script asks on stdin.
FINAL_KERNEL_ZIP="${FINAL_KERNEL_ZIP:-}"

# ---------------------------------------------------------------------------- #
#                                 SUSFS Patch                                  #
# ---------------------------------------------------------------------------- #

PATCH_SUSFS="${PATCH_SUSFS:-1}"            # Apply SUSFS patch? (1 = yes, 0 = no)
SUSFS_CHECKOUT_HASH="${SUSFS_CHECKOUT_HASH:-}"   # Specific commit SHA after cloning (empty = latest)
SUSFS_BRANCH="${SUSFS_BRANCH:-gki-android13-5.15}"
SUSFS_PATCH_FILE="${SUSFS_PATCH_FILE:-50_add_susfs_in_${SUSFS_BRANCH}.patch}"

# ---------------------------------------------------------------------------- #
#                   KernelSU-Next  |  SUKISU-NOVA  |  KernelSU                 #
#                (Enable **only one** of the following options)                #
# ---------------------------------------------------------------------------- #

## KernelSU-Next Options
ENABLE_KSU_NEXT="${ENABLE_KSU_NEXT:-0}"        # Use KernelSU-Next? (1 = yes, 0 = no)
KSU_NEXT_STABLE="${KSU_NEXT_STABLE:-1}"        # Select stable branch? (1 = stable, 0 = dev)
KSU_NEXT_MANUAL_HOOKS="${KSU_NEXT_MANUAL_HOOKS:-1}"  # Hooks style (1 = manual, 0 = kprobes)
KSUN_CHECKOUT_HASH="${KSUN_CHECKOUT_HASH:-}"    # Specific KernelSU-Next commit SHA

## SukiSU-Nova Options (https://github.com/SukiSU-Nova/SukiSU-Nova)
ENABLE_SUKISU="${ENABLE_SUKISU:-1}"            # Use SukiSU-Nova? (1 = yes, 0 = no)
SUKI_REPO="${SUKI_REPO:-https://github.com/SukiSU-Nova/SukiSU-Nova.git}"
# Empty = auto: "builtin-new" when PATCH_SUSFS=1 (that branch implements the
# SUSFS inline-hook ABI), otherwise "main".
SUKI_BRANCH="${SUKI_BRANCH:-}"
SUKI_CHECKOUT_HASH="${SUKI_CHECKOUT_HASH:-}"   # Specific commit/tag after cloning
ENABLE_KPM="${ENABLE_KPM:-0}"                  # Build Nova's in-tree KPM support (CONFIG_KPM)
# LTO mode: full (GKI default) | thin (much lower memory/time) | none
LTO_MODE="${LTO_MODE:-full}"
# CFI: on (default) | off (diagnostic; ThinLTO+CFI can bootloop on some trees)
CFI_MODE="${CFI_MODE:-on}"
# Debug info: full (default) | none (much lower Full-LTO link memory)
DEBUG_INFO_MODE="${DEBUG_INFO_MODE:-full}"

## Legacy external KernelSU binary patch (only for old SukiSU-Ultra trees).
PATCH_KPM="${PATCH_KPM:-0}"                    # 1 = run patch_linux on Image (NOT for Nova)
KPM_VERSION="${KPM_VERSION:-0.12.0}"           # Release tag of KPM binary

## KernelSU Options     | Note KernelSU-Next removed SUSFS support from their branch
ENABLE_KSU="${ENABLE_KSU:-0}"                  # Use original KernelSU? (1 = yes, 0 = no)
KSU_CHECKOUT_HASH="${KSU_CHECKOUT_HASH:-}"     # Specific KernelSU commit SHA

## Apatch Options
# Fetch release tags from here: https://github.com/bmax121/KernelPatch/releases
ENABLE_APATCH="${ENABLE_APATCH:-0}"            # Apply apatch patches? superkey will be asked when patching
APATCH_VER="${APATCH_VER:-0.12.0}"             # Release tag of Apatch binary
KPTOOLS_VER="${KPTOOLS_VER:-0.11.3}"           # Release tag of kptools binary

# --------------------- Variable verification and corrections -------------------------------------#

# --- ensure only one KernelSU variant is enabled ---
count=0
enabled_list=""

if [[ "$ENABLE_KSU" == "1" ]]; then
    count=$((count + 1))
    enabled_list="${enabled_list}KernelSU, "
fi

if [[ "$ENABLE_SUKISU" == "1" ]]; then
    count=$((count + 1))
    enabled_list="${enabled_list}SUKISU, "
fi

if [[ "$ENABLE_KSU_NEXT" == "1" ]]; then
    count=$((count + 1))
    enabled_list="${enabled_list}KernelSU-Next, "
fi

if [[ $count -gt 1 ]]; then
    # trim trailing ", "
    enabled_list=${enabled_list%??}
    echo -e "${red}Error:${nocol} Only one KernelSU variant may be enabled. You enabled: ${yellow}${enabled_list}${nocol}" >&2
    exit 1
fi

# ------------- ensure all assigned values are either 1 or 0 ---

if [[ "$ENABLE_KSU_NEXT" != "1" && "$ENABLE_KSU_NEXT" != "0" ]]; then
    echo -e "${yellow}Invalid ENABLE_KSU_NEXT variable value; defaulting to 0${nocol}" >&2
    ENABLE_KSU_NEXT=0
fi

if [[ "$ENABLE_SUKISU" != "1" && "$ENABLE_SUKISU" != "0" ]]; then
    echo -e "${yellow}Invalid ENABLE_SUKISU variable value; defaulting to 0${nocol}" >&2
    ENABLE_SUKISU=0
fi

if [[ "$ENABLE_KSU" != "1" && "$ENABLE_KSU" != "0" ]]; then
    echo -e "${yellow}Invalid ENABLE_KSU variable value; defaulting to 0${nocol}" >&2
    ENABLE_KSU=0
fi

if [[ "$PATCH_SUSFS" != "1" && "$PATCH_SUSFS" != "0" ]]; then
    echo -e "${yellow}Invalid PATCH_SUSFS variable value; defaulting to 0${nocol}" >&2
    PATCH_SUSFS=0
fi

# KernelSU-Next removed SUSFS branches, so if using KernelSU-Next do not apply susfs patches
if [[ "$ENABLE_KSU_NEXT" == "1" ]]; then
    PATCH_SUSFS=0
fi

# SukiSU-Nova: resolve the branch and normalise incompatible options
if [[ "$ENABLE_SUKISU" == "1" ]]; then
    if [[ -z "$SUKI_BRANCH" ]]; then
        if [[ "$PATCH_SUSFS" == "1" ]]; then
            SUKI_BRANCH="builtin-new"
        else
            SUKI_BRANCH="main"
        fi
    fi

    # "builtin" is the old SUSFS flavour whose sucompat ABI no longer matches
    # current susfs4ksu; "builtin-new" is the branch that implements the
    # static-key ABI used by the SUSFS inline hooks.
    if [[ "$PATCH_SUSFS" == "1" && "$SUKI_BRANCH" == "builtin" ]]; then
        echo -e "${yellow}Note:${nocol} 'builtin' is incompatible with current susfs4ksu; using 'builtin-new'." >&2
        SUKI_BRANCH="builtin-new"
    fi

    # "main" is the plain (non-SUSFS) Nova kernel.  The SUSFS-enabled kernel
    # flavour lives in the "builtin-new" branch of the same repository.
    if [[ "$PATCH_SUSFS" == "1" && "$SUKI_BRANCH" == "main" ]]; then
        echo -e "${yellow}Note:${nocol} SukiSU-Nova 'main' has no in-kernel SUSFS integration; using 'builtin-new'." >&2
        SUKI_BRANCH="builtin-new"
    fi

    if [[ "$PATCH_SUSFS" == "1" && "$SUKI_BRANCH" != "builtin-new" ]]; then
        echo -e "${red}Error:${nocol} SukiSU-Nova branch '${SUKI_BRANCH}' has no SUSFS integration." >&2
        echo -e "Use SUKI_BRANCH=builtin-new or set PATCH_SUSFS=0." >&2
        exit 1
    fi

    # KPM is compiled into Nova (CONFIG_KPM).  The old patch_linux step would
    # corrupt a Nova image, so it is always disabled here.
    if [[ "$PATCH_KPM" == "1" ]]; then
        echo -e "${yellow}Note:${nocol} Nova builds KPM in-tree; ignoring legacy PATCH_KPM binary patch." >&2
        PATCH_KPM=0
    fi

    if [[ "$ENABLE_APATCH" == "1" ]]; then
        echo -e "${yellow}Note:${nocol} Apatch cannot be combined with SukiSU-Nova; disabling ENABLE_APATCH." >&2
        ENABLE_APATCH=0
    fi

    echo -e "${green}SukiSU-Nova branch: ${SUKI_BRANCH}${nocol}"
fi

# If no KSU variant is enabled, never apply SUSFS
if [[ "$ENABLE_KSU_NEXT" == "0" && "$ENABLE_SUKISU" == "0" && "$ENABLE_KSU" == "0" ]]; then
    PATCH_SUSFS=0
fi

# -------------------------------------- Cloning Functions and setup enviroment ------------------------------------------------------#

# Toybox patch from build-tools gives issues when applying patches with fuzz.
# So force user debian patch binary
patch() {
#   Replace the path with your patch binary path | find path by running "which patch" in terminal.
#   $ which patch
#   /usr/bin/patch

    /usr/bin/patch "$@"
}
export -f patch

setup_env(){
    log_section "Setup Environment"

    # Ensure all toolchains are present
    clone_clang
    #clone_build_tools
    #clone_gas

    # Now export paths and variables
    #export PATH=$TOOLCHAIN_DIR/build-tools/path/linux-x86:$PATH
    #export PATH=$TOOLCHAIN_DIR/gas/linux-x86:$PATH
    export PATH="$CLANG_DIR/bin:$PATH"
    export KBUILD_COMPILER_STRING="$($CLANG_BINARY --version | head -n 1 | perl -pe 's/\(http.*?\)//gs' | sed -e 's/  */ /g' -e 's/[[:space:]]*$//')"

    export ARCH=arm64
    export SUBARCH=ARM64
    # Keep the environment identical to the upstream working build:
    # CROSS_COMPILE / CLANG_TRIPLE / TARGET_SOC were not set there, and
    # overriding them can change the clang target on this tree.
    # CC/LD/LLVM are passed through MAKE_FLAGS below.

    echo -e "${green}Environment set up done!${nocol}"
}

clone_clang() {
    log_section "Cloning Clang Function Start"
    if ! [ -x "$CLANG_BINARY" ]; then
        echo -e "${yellow}⚠️  Clang directory not found:${nocol} $CLANG_DIR"
        if [[ "$ASSUME_YES" != "1" ]] && [ -t 0 ]; then
            read -p "Press ENTER to clone to this path, or Ctrl+C to abort and edit the script to configure correct cloning directory: "
        fi
        echo -e "${red}Cloning clang at $CLANG_DIR ...${nocol}"
        mkdir -p "$CLANG_DIR"
# ----------------------------------------------------
# Link for cloning clang 20+
        CLANG_URL="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/main/${CLANG_VERSION}.tar.gz"
        if ! wget --tries=3 --show-progress -O "$CLANG_DIR/${CLANG_VERSION}.tar.gz" "$CLANG_URL"; then
            echo -e "${yellow}wget failed, retrying with curl...${nocol}"
            rm -f "$CLANG_DIR/${CLANG_VERSION}.tar.gz"
            if ! curl -L --retry 3 -o "$CLANG_DIR/${CLANG_VERSION}.tar.gz" "$CLANG_URL"; then
                echo -e "${red}Cloning failed! Aborting...${nocol}"
                exit 1
            fi
        fi
# ------------------------------------------------------------------------------
# Available clangs on this link 
# clang-3289846/ clang-r399163b/ clang-r416183b/ clang-r416183b1/ clang-r416183c/ clang-r416183c1/ clang-r428724/ clang-r433403/
#        if ! wget --show-progress -O "$CLANG_DIR/${CLANG_VERSION}.tar.gz" "https://android.googlesource.com/platform//prebuilts/clang/host/linux-x86/+archive/1c1069109f294e9ffbdc1ff8541394ab4b5d941d/${CLANG_VERSION}.tar.gz"; then
#            echo "${red}Cloning failed! Aborting...${nocol}"
#            exit 1
#        fi
# ------------------------------------------------------
        echo "${yellow}Cloning successful. Extracting the tar file...${nocol}"
        tar -xzf "$CLANG_DIR/${CLANG_VERSION}.tar.gz" -C "$CLANG_DIR"
        rm "$CLANG_DIR/${CLANG_VERSION}.tar.gz"
    fi

    echo -e "${green}Correct Clang version is cloned and setup at $CLANG_DIR ..${nocol}"
}

clone_gas(){
    log_section "Cloning gas Function Start"
    if ! [ -d "$TOOLCHAIN_DIR/gas/linux-x86" ]; then
        echo -e "${yellow}⚠️  gas directory not found:${nocol} $TOOLCHAIN_DIR/gas/linux-x86"
        read -p "Press ENTER to clone to this path, or Ctrl+C to abort and edit the script to configure correct cloning directory: "
        echo -e "${red}Cloning gas at $TOOLCHAIN_DIR/gas/linux-x86 ...${nocol}"
        mkdir -p "$TOOLCHAIN_DIR/gas"

        if ! git clone https://android.googlesource.com/platform/prebuilts/gas/linux-x86 \
            "$TOOLCHAIN_DIR/gas/linux-x86"; then
            echo -e "${red}Cloning gas failed! Aborting...${nocol}"
            exit 1
        fi

        echo -e "${green}gas successfully cloned!${nocol}"
    else
        echo -e "${green}gas already present at $TOOLCHAIN_DIR/gas/linux-x86${nocol}"
    fi
}

clone_build_tools(){
    log_section "Cloning build-tools Function Start"
    # check for the linux-x86 prebuilts inside build-tools
    if ! [ -d "$TOOLCHAIN_DIR/build-tools/path/linux-x86" ]; then
        echo -e "${yellow}⚠️  build-tools directory not found:${nocol} $TOOLCHAIN_DIR/build-tools/path/linux-x86"
        read -p "Press ENTER to clone to this path, or Ctrl+C to abort and edit the script to configure correct cloning directory: "
        echo -e "${red}Cloning build-tools at $TOOLCHAIN_DIR/build-tools ...${nocol}"
        mkdir -p "$TOOLCHAIN_DIR/build-tools"

        if ! git clone https://android.googlesource.com/platform/prebuilts/build-tools \
                       "$TOOLCHAIN_DIR/build-tools"; then
            echo -e "${red}Cloning build-tools failed! Aborting...${nocol}"
            exit 1
        fi

        echo -e "${green}build-tools successfully cloned!${nocol}"
    else
        echo -e "${green}build-tools already present at $TOOLCHAIN_DIR/build-tools/path/linux-x86${nocol}"
    fi
}


# -------------------------------------- Information and miscellaneous Functions ------------------------------------------------------#

log_section() {
  echo  # Blank line
  echo -e "${blue}#####################################################################${nocol}"
  echo -e "${yellow}========================================================${nocol}"
  echo -e "${green}$1${nocol}"
  echo -e "${yellow}========================================================${nocol}"
  echo -e "${blue}#####################################################################${nocol}"
  echo  # Blank line
  echo  # Blank line

}

start() {
    # Non-interactive callers (CI) can pass FINAL_KERNEL_ZIP in the environment.
    if [[ -n "$FINAL_KERNEL_ZIP" ]]; then
        FINAL_KERNEL_ZIP="${FINAL_KERNEL_ZIP//[[:space:]]/}"
        FINAL_KERNEL_ZIP="${FINAL_KERNEL_ZIP//$'\r'/}"
        if [[ "$FINAL_KERNEL_ZIP" != *.zip ]]; then
            FINAL_KERNEL_ZIP="${FINAL_KERNEL_ZIP}.zip"
        fi
        echo -e "Final Kernel name is set to $FINAL_KERNEL_ZIP"
        return 0
    fi

    if [[ "$ASSUME_YES" == "1" ]] || [ ! -t 0 ]; then
        FINAL_KERNEL_ZIP="SukiSU-Nova_kalama.zip"
        echo -e "${yellow}Non-interactive mode: defaulting final kernel name to $FINAL_KERNEL_ZIP${nocol}"
        return 0
    fi

    FINAL_KERNEL_ZIP=""
    while true; do
        read -rp "Enter final kernel zip name (format: <kernel_name>.zip): " FINAL_KERNEL_ZIP

        # Strip all whitespace and stray CR
        FINAL_KERNEL_ZIP="${FINAL_KERNEL_ZIP//[[:space:]]/}"
        FINAL_KERNEL_ZIP="${FINAL_KERNEL_ZIP//$'\r'/}"

        # 1) Reject truly empty input
        if [[ -z "$FINAL_KERNEL_ZIP" ]]; then
            echo -e "${yellow}Input cannot be empty.${nocol}"
            continue
        fi

        # 2) Append .zip only once
        if [[ "$FINAL_KERNEL_ZIP" != *.zip ]]; then
            FINAL_KERNEL_ZIP="${FINAL_KERNEL_ZIP}.zip"
        fi

        break
    done

    echo -e "Final Kernel name is set to $FINAL_KERNEL_ZIP"
}

error_handler() {
    local lineno="$1"
    echo
    echo -e "${red}❌ Error on line ${lineno}. Aborting...${nocol}"
    echo

    # Yellow explanatory text
    echo -e "${yellow}It looks like the build script exited early."
    echo -e "The compile error above is the real cause; the commands below are only cleanup helpers."
    echo -e "To clean your tree, run one of the following commands to undo KernelSU/Next/SUKISU changes:${nocol}"
    echo

    echo
    echo -e "  ${blue}# If you used SukiSU-Nova:${nocol}"
    echo -e "  ${nocol}rm -rf drivers/kernelsu KernelSU && sed -i '/kernelsu/d' drivers/Makefile drivers/Kconfig${nocol}"
    echo

    echo 
    echo -e "  ${blue}# If you used KernelSU‑Next:${nocol}"
    echo -e "  ${nocol}curl -LSs "https://raw.githubusercontent.com/rifsxd/KernelSU-Next/next-susfs/kernel/setup.sh" | bash -s -- --cleanup${nocol}"

    echo
    echo -e "  ${blue}# If you used stock KernelSU:${nocol}"
    echo -e "  ${nocol}curl -LSs "https://raw.githubusercontent.com/tiann/KernelSU/main/kernel/setup.sh" | bash -s -- --cleanup${nocol}"
    echo

    echo
    echo -e "${blue}To clean the changes caused by patches, run the following command.${nocol}"
    echo -e "${red}WARNING: This will reset your repo to a pristine state and "
    echo -e "destroy any uncommitted changes. Proceed with caution!${nocol}"
    echo

    echo -e "  ${yellow}git reset --hard HEAD && git clean -xfd${nocol}"
    echo

    exit 1
}

clean_kernel() {
    log_section "Clean_Kernel function start"
    cd "$KERNELDIR"

    # Always do clean build
    echo -e "$yellow**** Cleaning / Removing 'out' folder ****$nocol"
    rm -rf out
    mkdir -p out

    echo -e "$yellow**** Cleaning 'AnyKernel3' folder / any previous builds ****$nocol"
    rm -f "$ANYKERNEL3_DIR"/*.zip
    rm -rf "$ANYKERNEL3_DIR/$ARTIFACT"
    rm -rf "$ANYKERNEL3_DIR/Image"
    rm -rf "$ANYKERNEL3_DIR/Image.gz"
    rm -rf "$ANYKERNEL3_DIR/dtbo.img"

    # Only remove SUSFS sources if we’re patching SUSFS
    if [ "${PATCH_SUSFS:-0}" -eq 1 ]; then
        echo -e "$yellow**** Removing SUSFS folder/patch ****$nocol"
        rm -rf susfs4ksu "${SUSFS_PATCH_FILE:-50_add_susfs_in_gki-android13-5.15.patch}" KernelSU/10_enable_susfs_for_ksu.patch
        find fs include kernel security block mm scripts drivers -name '*.rej' -delete 2>/dev/null || true
    fi

    # Only remove KSU trees if any KSU variant is enabled
    if [ "${ENABLE_KSU_NEXT:-0}" -eq 1 ] || \
       [ "${ENABLE_SUKISU:-0}"    -eq 1 ] || \
       [ "${ENABLE_KSU:-0}"       -eq 1 ]; then
        echo -e "$yellow**** Removing KSU source folders ****$nocol"
        rm -rf KernelSU-Next
        cleanup_ksu_integration
    fi
}


zip_kernel() {
    log_section "Now zipping Kernel image into TWRP flashable zip"
    cd $KERNELDIR

    echo -e "$blue***********************************************"
    echo "   COMPILING FINISHED! NOW MAKING IT INTO FLASHABLE ZIP "
    echo -e "***********************************************$nocol"

    echo -e "$yellow**** Verify that $ARTIFACT is produced ****$nocol"
    ls $PWD/out/arch/arm64/boot/$ARTIFACT

    echo -e "$yellow**** Verifying AnyKernel3 Directory ****$nocol"

    if [ ! -d "$ANYKERNEL3_DIR" ]; then
        echo -e "${blue}|| AnyKernel3 not found, cloning branch '$AK3_BRANCH'…${nocol}"
        if ! git clone --depth 1 --branch "$AK3_BRANCH" "$AK3_REPO" "$ANYKERNEL3_DIR"; then
            echo -e "${red}❌ Failed to clone AnyKernel3 from $AK3_REPO (branch $AK3_BRANCH). Aborting.${nocol}"
            exit 1
        fi
        echo -e "${green}✅ Cloned AnyKernel3 ($AK3_BRANCH) into $ANYKERNEL3_DIR${nocol}"
    fi

    echo -e "$yellow**** Removing leftovers from anykernel3 folder ****$nocol"
    rm -rf "$ANYKERNEL3_DIR/$ARTIFACT"
    rm -rf "$ANYKERNEL3_DIR"/*.zip
    rm -rf "$ANYKERNEL3_DIR"/dtbo.img
    if [ ! -f "$KERNELDIR/out/arch/arm64/boot/$ARTIFACT" ]; then
        echo -e "$red**** Error: $ARTIFACT not found! Build failed. ****$nocol"
        exit 1
    fi

    # Generate today's date and time in the format YYYYMMDD_HHMMSS
    TIMESTAMP=$(date +"%Y%m%d_%H%M%S")

    # Append timestamp to the final kernel zip file name
    FINAL_KERNEL_ZIP_WITH_TIMESTAMP="${FINAL_KERNEL_ZIP%.*}_${TIMESTAMP}.zip"
    export FINAL_KERNEL_ZIP_WITH_TIMESTAMP

    # Apply KPM and apatch patches on generated kernel binary before zipping if selected.
    if [[ "$PATCH_KPM" == "1" ]]; then
        KPM_Patch
    elif [[ "$ENABLE_APATCH" == "1" ]]; then
        APATCH
    else
        echo -e "$yellow**** Copying $ARTIFACT to anykernel 3 folder ****$nocol"
        cp "$KERNELDIR/out/arch/arm64/boot/$ARTIFACT" "$ANYKERNEL3_DIR/"
    fi

    echo -e "$green**** Time to zip up! ****$nocol"
    cd $ANYKERNEL3_DIR/
    zip -r9 $FINAL_KERNEL_ZIP_WITH_TIMESTAMP * -x README $FINAL_KERNEL_ZIP_WITH_TIMESTAMP
    #cp $ANYKERNEL3_DIR/$FINAL_KERNEL_ZIP_WITH_TIMESTAMP $KERNELDIR/$FINAL_KERNEL_ZIP_WITH_TIMESTAMP

    echo -e "$green**** Done, generated flashable zip successfully ****$nocol"

    # Output the location of the generated zip file
    echo -e "$yellow**** Generated Zip File Location: $KERNELDIR/AnyKernel3/$FINAL_KERNEL_ZIP_WITH_TIMESTAMP ****$nocol"

    cd ..
}


summary() {
    log_section "Build Complete! Now Producing Summary ....."
    echo -e "$blue***********************************************"
            echo "         Summary for the Entire Build                 "
            echo -e "***********************************************$nocol"

    echo -e "$green**** Done, here is your checksum and other info ****$nocol"
    BUILD_END=$(date +"%s")
    DIFF=$(($BUILD_END - $BUILD_START))
    echo -e "$yellow Full Build completed in $(($DIFF / 60)) minute(s) and $(($DIFF % 60)) seconds.$nocol"
    echo -e "$yellow**** Generated Zip File Location: $KERNELDIR/AnyKernel3/$FINAL_KERNEL_ZIP_WITH_TIMESTAMP ****$nocol"
    echo -e "$blue**** Checksum for kernel zip ****$nocol"
    sha1sum "$KERNELDIR/AnyKernel3/$FINAL_KERNEL_ZIP_WITH_TIMESTAMP"

    if [[ "${ENABLE_APATCH:-0}" == "1" ]]; then
        echo -e "${green}***********************************************${nocol}"
        echo -e "${green}*${nocol} Apatch SUPERKEY: ${nocol}${SUPER_KEY}"
        echo -e "${green}*${nocol} ${yellow}Use: paste this value into the Apatch Manager on-device to gain root access${nocol}"
        echo -e "${green}***********************************************${nocol}"
    fi
    if [ "$BUILD_MODULES" == "y" ]; then
        echo -e "$green**** Checksum for Module zip ****$nocol" && sha1sum "$KERNELDIR/Mod/$MOD_NAME" && echo -e "$green**** Generated Module Zip File Location: $KERNELDIR/Mod/$MOD_NAME ****$nocol"
    fi
}


# ---------------------------------------------------- |Build Functions - Tweak parameters as needed| -------------------------------------------------#
build_kernel() {
    log_section "Now Building Kernel ....."
    cd $KERNELDIR
    # ----------------------Toolchain Info ----------------------------------
    echo -e "$green*** Using this Clang Version to compile kernel *** $nocol"
    clang --version

    #-----------------------Defconfig stuff-----------------------------------
    echo -e "$yellow**** Kernel defconfig is set to $KERNEL_DEFCONFIG ****$nocol"

    # LTO choice.  Full LTO is the GKI default but its vmlinux link can use
    # more than 16 GB on a 4-core GitHub runner; ThinLTO is a supported
    # Android option (CFI still works) and uses far less memory/time.
    case "${LTO_MODE:-full}" in
        full)
            echo -e "${blue}LTO mode: full${nocol}"
            ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" \
                --enable LTO --enable LTO_CLANG --enable LTO_CLANG_FULL --disable LTO_CLANG_THIN
            ;;
        thin)
            echo -e "${blue}LTO mode: thin${nocol}"
            ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" \
                --enable LTO --enable LTO_CLANG --enable LTO_CLANG_THIN --disable LTO_CLANG_FULL
            ;;
        none)
            echo -e "${yellow}LTO mode: none (CFI will be disabled by Kconfig)${nocol}"
            ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" \
                --enable LTO_NONE --disable LTO_CLANG_FULL --disable LTO_CLANG_THIN --disable LTO_CLANG
            ;;
        *)
            echo -e "${red}Error:${nocol} invalid LTO_MODE='${LTO_MODE}' (expected full, thin or none)." >&2
            exit 1
            ;;
    esac

    if [[ "$CFI_MODE" == "off" ]]; then
        echo -e "${yellow}CFI: disabled${nocol}"
        ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" --disable CFI_CLANG
    fi

    if [[ "$DEBUG_INFO_MODE" == "none" ]]; then
        echo -e "${yellow}Debug info: none (lower Full-LTO memory; BTF disabled)${nocol}"
        ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" \
            --enable DEBUG_INFO_NONE --disable DEBUG_INFO --disable DEBUG_INFO_BTF --disable DEBUG_INFO_BTF_MODULES
    fi

    # Samsung Knox kernel protections.  gki_defconfig already has UH/FIVE
    # unset, which keeps RKP/KDP/PROCA off, but make it explicit so the
    # stock control and the Nova build can never accidentally re-enable
    # them (gki_defconfig-stock does enable UH/FIVE/RKP/KDP/PROCA).
    for opt in UH RKP KDP KDP_CRED KDP_NS FIVE PROCA SECURITY_DEFEX KNOX_NCM
    do
        ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" --disable "$opt"
    done

    echo -e "$blue***********************************************"
    echo "       NOW MAKING _defconfig : $KERNEL_DEFCONFIG        "
    echo -e "***********************************************$nocol"
    #make O=out CC=clang $KERNEL_DEFCONFIG
    make \
        "${MAKE_FLAGS[@]}" \
        "$KERNEL_DEFCONFIG" \
        "-j$(nproc)" \
        2>&1 | tee build.log
    echo #blank line

    #------------------------Kernel Stuff-------------------------------------
    echo -e "$blue***********************************************"
    echo "         NOW COMPILING KERNEL!                  "
    echo -e "***********************************************$nocol"

    # Build only the boot image kernel (vmlinux + Image/Image.gz).  The
    # default "all" target also builds every external module and dtbs,
    # which are not packaged into the AnyKernel3 zip and only waste CI
    # time.  The vendor modules in the ROM are unaffected by this.
    make \
        "${MAKE_FLAGS[@]}" \
        "${BUILD_TARGET}" \
        "-j$(nproc)" \
        2>&1 | tee -a build.log   # append to the same log
    echo #blank line

    #---------------------------Build Summary------------------------------------
    BUILD_MID=$(date +"%s")
    MID_DIFF=$(($BUILD_MID - $BUILD_START))
    echo -e "$yellow Kernel Compiled in $(($MID_DIFF / 60)) minute(s) and $(($MID_DIFF % 60)) seconds.$nocol"
}


build_modules() {
    log_section "Building Modules Now"
    echo -e "Final Module name is set to $MODULES_NAME"
    echo # Blank line
    cd "$KERNELDIR"
    # Build modules if selected by the user
    if [[ "$BUILD_MODULES" == "y" ]]; then
        echo -e "|| Preparing NetErnel_modules folder in $KERNELDIR ||"

        # Ensure NetErnel_modules exists, clone if missing
        if [[ ! -d "$KERNELDIR/NetErnel_modules" ]]; then
            echo -e "${yellow}NetErnel_modules folder not found; cloning from GitHub...${nocol}"
            if git clone https://github.com/akm-04/NetErnels-Modules.git NetErnel_modules; then
                echo -e "${green}Cloned NetErnels-Modules into NetErnel_modules successfully.${nocol}"
            else
                echo -e "${red}**** Error: Failed to clone NetErnels-Modules repo. ****${nocol}"
                exit 1
            fi
        fi

        # At this point NetErnel_modules exists
        echo -e "|| Copying NetErnel_modules folder to Mod/ ||"
        rm -rf "$KERNELDIR/Mod"                # ensure a clean Mod/ directory
        if cp -r "$KERNELDIR/NetErnel_modules" "$KERNELDIR/Mod"; then
            echo -e "${green}Copied NetErnel_modules into Mod successfully.${nocol}"
        else
            echo -e "${red}**** Error: Failed to copy 'NetErnel_modules' to 'Mod' folder. ****${nocol}"
            exit 1
        fi
        if [ "$BUILD_MODULES" == "y" ]; then
            echo -e "$blue***********************************************"
            echo "         NOW Compiling Modules!                 "
            echo -e "***********************************************$nocol"

            echo -e "$green*** Using this Clang Version to compile module*** $nocol"
            clang --version
            echo -e "$yellow**** Kernel defconfig is set to $KERNEL_DEFCONFIG ****$nocol"
            echo -e "$blue***********************************************"
            echo "       NOW MAKING _defconfig : $KERNEL_DEFCONFIG        "
            echo -e "***********************************************$nocol"
            make \
                "${MAKE_FLAGS[@]}" \
                "$KERNEL_DEFCONFIG" \
                "-j$(nproc)" \
                2>&1 | tee -a build.log
            echo #blank line
            echo -e "$yellow**** Preparing Modules ****$nocol"
            make \
                "${MAKE_FLAGS[@]}" \
                modules_prepare \
                "-j$(nproc)" \
                INSTALL_MOD_PATH="$KERNELDIR/out/modules" \
                DEPMOD=depmod \
                2>&1 | tee -a build.log || {
                    echo "Error preparing modules"
                    exit 1
            }
            echo #blank line

            echo -e "$yellow**** Building Modules ****$nocol"
            make \
                "${MAKE_FLAGS[@]}" \
                modules \
                INSTALL_MOD_PATH="$KERNELDIR/out/modules" \
                DEPMOD=depmod \
                "-j$(nproc)" \
                2>&1 | tee -a build.log || {
                    echo "Error building modules"
                    exit 1
            }
            echo #blank line
            echo -e "$yellow**** Installing Modules ****$nocol"

            make \
                "${MAKE_FLAGS[@]}" \
                modules_install \
                INSTALL_MOD_PATH="$KERNELDIR/out/modules" \
                DEPMOD=depmod \
                "-j$(nproc)" \
                 2>&1 | tee -a build.log || {
                    echo "Error installing modules"
                    exit 1
            }
            modules_src_dir=$(echo "out/modules/lib/modules"/*)
            KVER=$(basename "$modules_src_dir")
            echo "Detected kernel version: $KVER"
            depmod -b "$KERNELDIR/out/modules" "$KVER"  \
                2>&1 | tee -a build.log
            echo #blank line
        fi

        echo -e "$blue***********************************************"
        echo "         Zipping Modules!                  "
        echo -e "***********************************************$nocol"

        if [ ! -d "Mod" ]; then
            echo -e "$red**** Error: 'Mod' folder not found. Make sure the build_modules step was executed correctly. ****$nocol"
            exit 1
        fi

        # Generate today's date and time in the format YYYYMMDD_HHMMSS
        TIMESTAMP=$(date +"%Y%m%d_%H%M%S")

        # Append timestamp to the module zip file name
        MODULES_NAME_WITH_TIMESTAMP="${MODULES_NAME%.*}_${TIMESTAMP}.zip"

        find "$KERNELDIR"/out/modules -type f -iname '*.ko' -exec cp {} Mod/system/lib/modules/ \; || {
            echo "Error copying modules"
            exit 1
        }
        cd $KERNELDIR
        cd Mod

        rm -rf system/lib/modules/placeholder
        zip -r9 $MODULES_NAME_WITH_TIMESTAMP . -x ".git*" -x "LICENSE.md" -x "*.zip"
        MOD_NAME="$MODULES_NAME_WITH_TIMESTAMP"
        # Print a message indicating success
        echo -e "$green**** Module.zip created successfully ****$nocol"

        # Output the location of the generated module.zip file
        echo -e "$green**** Generated Module Zip File Location: $KERNELDIR/Mod/$MOD_NAME ****$nocol"

        cd $KERNELDIR

        MODULES_MID=$(date +"%s")
        MODULES_DIFF=$(($MODULES_MID - $BUILD_START))
        echo -e "$yellow Modules Compiled in $(($MODULES_DIFF / 60)) minute(s) and $(($MODULES_DIFF % 60)) seconds.$nocol"

    else
        echo -e "$yellow**** Skipping building modules as per user choice ****$nocol"
    fi
}



# ------------------------------------- Patches -----------------------------------------------------------#

APPLY_PATCHES() {
    # Ensure we’re in the kernel root
    cd "$KERNELDIR" || { echo -e "${red}ERROR: Could not cd to $KERNELDIR${nocol}"; exit 1; }

    # 1) Install KernelSU (stock) if requested
    if [[ "$ENABLE_KSU" == "1" ]]; then
        log_section "Applying KernelSU (stock) setup"
        Enable_KernelSU
    fi

    # 2) Install KernelSU-Next if requested (chooses SUSFS vs stock branch internally)
    if [[ "$ENABLE_KSU_NEXT" == "1" ]]; then
        log_section "Applying KernelSU-Next setup"
        Enable_KernelSU-Next
    fi

    if [[ "$ENABLE_SUKISU" == "1" ]]; then
        log_section "Applying SukiSU-Nova setup"
        Enable_SUKISU_Nova
    fi

    # 3) Apply SUSFS patches (into main tree, and into KernelSU tree if enabled)
    if [[ "$PATCH_SUSFS" == "1" ]]; then
        log_section "Cloning and Applying SUSFS patches"
        SUSFS_Patch
    fi
}


# Apply the SUSFS patches into your kernel tree
SUSFS_Patch() {
    cd "$KERNELDIR" || exit 1
    if [[ "$PATCH_SUSFS" != "1" ]]; then
        return 0
    fi

    local susfs_patch="$SUSFS_PATCH_FILE"

    # The build script applies SUSFS itself; a tree that already carries
    # fs/susfs.c is dirty from an earlier build and must be reset first.
    if [ -f fs/susfs.c ] || [ -f include/linux/susfs.h ]; then
        echo -e "${red}Error:${nocol} fs/susfs.c already exists; this tree already has SUSFS applied." >&2
        echo -e "Reset the tree (git reset --hard) before building, or set PATCH_SUSFS=0." >&2
        exit 1
    fi

    # 1) Clone the susfs4ksu repo (contains fs code and patch)
    echo -e "${blue}Cloning susfs4ksu branch ${SUSFS_BRANCH} ...${nocol}"
    rm -rf susfs4ksu
    if ! git clone --depth 1 -b "$SUSFS_BRANCH" https://gitlab.com/simonpunk/susfs4ksu.git susfs4ksu; then
        echo -e "${red}Failed to clone susfs4ksu.${nocol}" >&2
        exit 1
    fi

    # 1.5) Optional checkout (needs the full history of the branch)
    if [[ -n "$SUSFS_CHECKOUT_HASH" ]]; then
        echo -e "${blue}Checking out susfs4ksu ${SUSFS_CHECKOUT_HASH} ...${nocol}"
        if ! ( cd susfs4ksu && git fetch --depth 1 origin "$SUSFS_CHECKOUT_HASH" && git checkout --detach "$SUSFS_CHECKOUT_HASH" ); then
            echo -e "${yellow}Shallow fetch of the commit failed, fetching full history ...${nocol}"
            ( cd susfs4ksu && git fetch --unshallow && git checkout --detach "$SUSFS_CHECKOUT_HASH" ) \
                || { echo -e "${red}[SUSFS] Checkout $SUSFS_CHECKOUT_HASH failed${nocol}"; exit 1; }
        fi
        cd "$KERNELDIR" || exit 1
    fi

    # 2) Copy over filesystem and headers
    echo -e "${yellow}Copying SUSFS filesystem and headers ...${nocol}"
    cp susfs4ksu/kernel_patches/fs/* fs/
    cp susfs4ksu/kernel_patches/include/linux/* include/linux/

    # 3) Apply the kernel-side patch, with conflict handling
    log_section "Applying SUSFS kernel patches"
    local patch_ok=1
    patch -p1 --fuzz=3 < "susfs4ksu/kernel_patches/${susfs_patch}" || patch_ok=0

    # with --fuzz=3 the 6-line copy_mnt_ns() hunk has no context lines left,
    # so patch(1) can insert "copy_flags |= CL_COPY_MNT_NS" into the wrong
    # function (copy_mount_options) on Samsung's fs/namespace.c.  Remove
    # every copy of the block and insert it at the real copy_flags block.
    if [ -f fs/namespace.c ]; then
        perl -0pi -e 's/\n#ifdef CONFIG_KSU_SUSFS_SUS_MOUNT\n\tcopy_flags \|= CL_COPY_MNT_NS;\n#endif \/\/ #ifdef CONFIG_KSU_SUSFS_SUS_MOUNT\n//g' fs/namespace.c
        perl -0pi -e 's/\tcopy_flags \|= CL_SHARED_TO_SLAVE;\n/\tcopy_flags |= CL_SHARED_TO_SLAVE;\n#ifdef CONFIG_KSU_SUSFS_SUS_MOUNT\n\tcopy_flags |= CL_COPY_MNT_NS;\n#endif \/\/ #ifdef CONFIG_KSU_SUSFS_SUS_MOUNT\n/' fs/namespace.c

        local cf_count
        cf_count=$(grep -c 'copy_flags |= CL_COPY_MNT_NS' fs/namespace.c || true)
        if [[ "$cf_count" != "1" ]]; then
            echo -e "${red}Error:${nocol} failed to place CL_COPY_MNT_NS in copy_mnt_ns() (count=$cf_count)." >&2
            exit 1
        fi
        if awk '/static void \*copy_mount_options/,/^}/' fs/namespace.c | grep -q 'copy_flags'; then
            echo -e "${red}Error:${nocol} copy_mount_options() still references copy_flags." >&2
            exit 1
        fi
        echo -e "${green}CL_COPY_MNT_NS placed in copy_mnt_ns().${nocol}"
    fi

    # Samsung's kalama fs/namespace.c carries <linux/fslog.h> and the
    # CONFIG_KDP_NS block, so the GKI hunk for the include area does not
    # apply.  This small patch inserts the identical SUSFS blocks at the
    # positions used by the Samsung tree.
    if [[ "$patch_ok" != "1" && -f fs/namespace.c.rej ]]; then
        echo -e "${yellow}Applying Samsung fs/namespace.c adaptation ...${nocol}"
        if patch -p1 < "$KERNELDIR/susfs_samsung_namespace.diff"; then
            rm -f fs/namespace.c.rej
            patch_ok=1
        else
            echo -e "${red}Failed to adapt fs/namespace.c for the Samsung tree.${nocol}" >&2
        fi
    fi

    if [[ "$patch_ok" != "1" ]] || [ -n "$(find fs include kernel security block mm scripts drivers -name '*.rej' -print -quit 2>/dev/null)" ]; then
        echo -e "${red}SUSFS patch failed with conflicts.${nocol}" >&2
        find . -name '*.rej' -print 2>/dev/null | head -20 >&2
        exit 1
    fi
    echo -e "${green}SUSFS kernel patch applied successfully.${nocol}"

    # 4) KernelSU-side integration.
    #    SukiSU-Nova's "builtin" branch already contains the SUSFS glue, so
    #    only a stock KernelSU tree needs 10_enable_susfs_for_ksu.patch.
    if [[ "$ENABLE_KSU" == "1" ]]; then
        log_section "Applying SUSFS patches to KernelSU"
        cp susfs4ksu/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch KernelSU/
        ( cd KernelSU && patch -p1 --fuzz=3 < 10_enable_susfs_for_ksu.patch ) \
            || { echo -e "${red}KernelSU SUSFS patch did not apply.${nocol}"; exit 1; }
        rm -f KernelSU/10_enable_susfs_for_ksu.patch
        echo -e "${green}KernelSU SUSFS patch applied.${nocol}"
    elif [[ "$ENABLE_SUKISU" == "1" ]]; then
        echo -e "${blue}Note:${nocol} SukiSU-Nova (${SUKI_BRANCH}) already ships the KernelSU-side SUSFS glue; skipping 10_enable_susfs_for_ksu.patch."
    fi

    if [[ "$ENABLE_BREAKPOINTS" == "1" ]]; then
        read -p "Breakpoint after applying SUSFS patch. Press Enter to continue..."
    fi

    echo -e "${yellow}Removing susfs4ksu directory ...${nocol}"
    rm -rf susfs4ksu "$susfs_patch"
    echo -e "${green}SUSFS patch applied and cleaned up.${nocol}"
}


# Clone and set up the KernelSU‑Next framework itself
Enable_KernelSU-Next() {
    cd $KERNELDIR
    if [[ "$ENABLE_KSU_NEXT" == "1" ]]; then
        if [[ "$PATCH_SUSFS" == "1" ]]; then

            if [[ "$KSU_NEXT_STABLE" == "1" ]]; then
                echo -e "${blue}Cloning KernelSU-Next (SUSFS Stable Branch) ...…${nocol}"
                curl -LSs "https://raw.githubusercontent.com/rifsxd/KernelSU-Next/next-susfs/kernel/setup.sh" | bash -s next-susfs
                if [[ -n "$KSUN_CHECKOUT_HASH" ]]; then
                    echo -e "${blue}[KernelSU-Next SUSFS Stable: Checkout hash set, Switching to detached head..] Checking out commit $KSUN_CHECKOUT_HASH…${nocol}"
                    (cd KernelSU-Next && git checkout "$KSUN_CHECKOUT_HASH") \
                        || { echo -e "${red}[KernelSU-Next_Stable] Checkout $KSUN_CHECKOUT_HASH failed${nocol}"; exit 1; }
                    cd "$KERNELDIR" || exit 1
                fi
            else
                echo -e "${blue}Cloning KernelSU-Next (SUSFS Development Branch) ...…${nocol}"
                curl -LSs "https://raw.githubusercontent.com/rifsxd/KernelSU-Next/next-susfs/kernel/setup.sh" | bash -s next-susfs-dev
                if [[ -n "$KSUN_CHECKOUT_HASH" ]]; then
                    echo -e "${blue}[KernelSU-Next SUSFS Development: Checkout hash set, Switching to detached head..] Checking out commit $KSUN_CHECKOUT_HASH…${nocol}"
                    (cd KernelSU-Next && git checkout "$KSUN_CHECKOUT_HASH") \
                        || { echo -e "${red}[KernelSU-Next_Development] Checkout $KSUN_CHECKOUT_HASH failed${nocol}"; exit 1; }
                    cd "$KERNELDIR" || exit 1
                fi
            fi
            echo -e "${green}KernelSU-Next (SUSFS) framework clonning and setup done!.${nocol}"
            if [[ "$ENABLE_BREAKPOINTS" == "1" ]]; then
                read -p "Breakpoint after Cloning KernelSU-Next SUSFS Detected! Press Enter to continue..."
            fi
        else
            if [[ "$KSU_NEXT_STABLE" == "1" ]]; then
                echo -e "${blue}Cloning KernelSU-Next Latest release.... …${nocol}"
                curl -LSs "https://raw.githubusercontent.com/rifsxd/KernelSU-Next/next/kernel/setup.sh" | bash -
                if [[ -n "$KSUN_CHECKOUT_HASH" ]]; then
                    echo -e "${blue}[KernelSU-Next Stable: Checkout hash set, Switching to detached head..] Checking out commit $KSUN_CHECKOUT_HASH…${nocol}"
                    (cd KernelSU-Next && git checkout "$KSUN_CHECKOUT_HASH") \
                        || { echo -e "${red}[KernelSU-Next_Stable] Checkout $KSUN_CHECKOUT_HASH failed${nocol}"; exit 1; }
                    cd "$KERNELDIR" || exit 1
                fi
            else
                echo -e "${blue}Cloning KernelSU-Next Next Development release.... …${nocol}"
                curl -LSs "https://raw.githubusercontent.com/rifsxd/KernelSU-Next/next/kernel/setup.sh" | bash -s next
                if [[ -n "$KSUN_CHECKOUT_HASH" ]]; then
                    echo -e "${blue}[KernelSU-Next Development: Checkout hash set, Switching to detached head..] Checking out commit $KSUN_CHECKOUT_HASH…${nocol}"
                    (cd KernelSU-Next && git checkout "$KSUN_CHECKOUT_HASH") \
                        || { echo -e "${red}[KernelSU-Next_Development] Checkout $KSUN_CHECKOUT_HASH failed${nocol}"; exit 1; }
                    cd "$KERNELDIR" || exit 1
                fi
            fi
            echo -e "${green}KernelSU-Next framework clonning and setup done!.${nocol}"
            if [[ "$ENABLE_BREAKPOINTS" == "1" ]]; then
                read -p "Breakpoint after Cloning KernelSU-Next Detected! Press Enter to continue..."
            fi
        fi
        if [[ "$KSU_NEXT_MANUAL_HOOKS" == "1" ]]; then
            log_section "Started Applying KernelSU-Next Manual Hook Patches "
            if ! cp KSUN_Manual-Hooks.diff KSUN_Manual-Hooks.patch; then
                echo -e "${red}Manual hook patch not found in $KERNELDIR ! Aborting.${nocol}"
                exit 1
            fi
            if patch -p1 --fuzz=3 < KSUN_Manual-Hooks.patch; then
                echo -e "${green}KernelSU-Next Manual Hook Patch applied successfully.${nocol}"
                rm -f KSUN_Manual-Hooks.patch
                echo -e "${blue}Disabling KSU_KPROBES_HOOK and other configs in defconfig .... …${nocol}"
                ./scripts/config \
                    --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" \
                    --disable KSU_KPROBES_HOOK
                if [[ "$PATCH_SUSFS" == "1" ]]; then
                    ./scripts/config \
                        --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" \
                        --disable KSU_SUSFS_SUS_SU
                    ./scripts/config \
                        --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" \
                        --disable KSU_SUSFS_ENABLE_LOG
                fi
            else
                echo -e "${red}ERROR: KernelSU-Next Manual Hook Patch did not apply cleanly. Aborting.${nocol}"
                exit 1
            fi
        fi
    fi

}


Enable_KernelSU() {
    cd $KERNELDIR
    if [[ "$ENABLE_KSU" == "1" ]]; then
        echo -e "${blue}Cloning KernelSU .... …${nocol}"
        curl -LSs "https://raw.githubusercontent.com/tiann/KernelSU/main/kernel/setup.sh" | bash -
        if [[ -n "$KSU_CHECKOUT_HASH" ]]; then
            echo -e "${blue}[KernelSU: Checkout hash set, Switching to detached head..] Checking out commit $KSU_CHECKOUT_HASH…${nocol}"
            (cd KernelSU && git checkout "$KSU_CHECKOUT_HASH") \
                || { echo -e "${red}[KernelSU] Checkout $KSU_CHECKOUT_HASH failed${nocol}"; exit 1; }
            cd "$KERNELDIR" || exit 1
        fi
        echo -e "${green}KernelSU framework clonning and setup done!.${nocol}"
        if [[ "$ENABLE_BREAKPOINTS" == "1" ]]; then
            read -p "Breakpoint after Cloning KernelSU Detected! Press Enter to continue..."
        fi
    fi
}

# Remove the build-time KernelSU symlink and the drivers/Makefile + Kconfig
# hooks created by Enable_SUKISU_Nova().  Safe to call repeatedly.
cleanup_ksu_integration() {
    cd "$KERNELDIR" || return 0
    rm -rf drivers/kernelsu
    if [ -f drivers/Makefile ]; then
        sed -i '/kernelsu/d' drivers/Makefile
    fi
    if [ -f drivers/Kconfig ]; then
        sed -i '\|drivers/kernelsu/Kconfig|d' drivers/Kconfig
    fi
    rm -rf KernelSU
}

# SukiSU-Nova (https://github.com/SukiSU-Nova/SukiSU-Nova)
#
# Unlike SukiSU-Ultra, Nova no longer needs the KernelSU manual-hook or
# tracepoint source patches: its kernel implements syscall hooks itself.
# For SUSFS we use the "builtin-new" branch, which already contains the
# KernelSU-side SUSFS glue (static-key ABI used by the inline hooks);
# only the susfs4ksu kernel patch is needed.
Enable_SUKISU_Nova() {
    cd "$KERNELDIR" || exit 1
    if [[ "$ENABLE_SUKISU" != "1" ]]; then
        return 0
    fi

    log_section "Setting up SukiSU-Nova (${SUKI_BRANCH})"

    cleanup_ksu_integration

    echo -e "${blue}Cloning ${SUKI_REPO} (${SUKI_BRANCH}) ...${nocol}"
    # Full clone: Nova's Kbuild derives its version from git history/tags.
    if ! git clone --branch "$SUKI_BRANCH" "$SUKI_REPO" KernelSU; then
        echo -e "${red}Failed to clone SukiSU-Nova branch '${SUKI_BRANCH}'.${nocol}"
        exit 1
    fi

    if [[ -n "$SUKI_CHECKOUT_HASH" ]]; then
        echo -e "${blue}Checking out ${SUKI_CHECKOUT_HASH} ...${nocol}"
        ( cd KernelSU && git fetch origin "$SUKI_CHECKOUT_HASH" && git checkout --detach "$SUKI_CHECKOUT_HASH" ) \
            || { echo -e "${red}Checkout ${SUKI_CHECKOUT_HASH} failed${nocol}"; exit 1; }
    fi

    if [ ! -d "$KERNELDIR/KernelSU/kernel" ]; then
        echo -e "${red}KernelSU/kernel not found in the cloned repository.${nocol}"
        exit 1
    fi

    # Wire the kernel module into the tree exactly like SukiSU's setup.sh.
    ln -sfn "$KERNELDIR/KernelSU/kernel" "$KERNELDIR/drivers/kernelsu"
    grep -q "kernelsu" drivers/Makefile || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> drivers/Makefile
    grep -q 'drivers/kernelsu/Kconfig' drivers/Kconfig \
        || sed -i '/^endmenu$/i source "drivers/kernelsu/Kconfig"' drivers/Kconfig

    echo -e "${blue}Enabling SukiSU-Nova options in ${KERNEL_DEFCONFIG} ...${nocol}"
    ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" --enable KSU
    ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" --disable KSU_DEBUG
    # Nova's unity build is warning-clean on its own trees, but vendor
    # (Samsung) code and the SUSFS series can emit warnings on 5.15.185.
    # Do not let a cosmetic warning abort the build with CONFIG_WERROR=y.
    ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" --disable WERROR

    if [[ "$PATCH_SUSFS" == "1" ]]; then
        for opt in \
            KSU_SUSFS \
            KSU_SUSFS_INLINE_HOOK \
            KSU_SUSFS_SUS_PATH \
            KSU_SUSFS_SUS_MOUNT \
            KSU_SUSFS_SUS_KSTAT \
            KSU_SUSFS_SPOOF_UNAME \
            KSU_SUSFS_ENABLE_LOG \
            KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS \
            KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
            KSU_SUSFS_OPEN_REDIRECT \
            KSU_SUSFS_SUS_MAP \
            KSU_SUSFS_PRIORITY_UID_FILTER
        do
            ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" --enable "$opt"
        done
    fi

    if [[ "$ENABLE_KPM" == "1" ]]; then
        echo -e "${blue}Enabling in-tree KPM (CONFIG_KPM) ...${nocol}"
        ./scripts/config --file "arch/${ARCH}/configs/${KERNEL_DEFCONFIG}" --enable KPM
    fi

    if [[ "$ENABLE_BREAKPOINTS" == "1" ]]; then
        read -p "Breakpoint after setting up SukiSU-Nova. Press Enter to continue..."
    fi

    echo -e "${green}SukiSU-Nova ${SUKI_BRANCH} framework setup done.${nocol}"
}

KPM_Patch() {
    log_section "Now applying KPM patch"
    cd $KERNELDIR

    echo -e "$yellow**** Copying generated Image to anykernel 3 folder ****$nocol"
    cp "$KERNELDIR/out/arch/arm64/boot/Image" "$ANYKERNEL3_DIR/"
    cd $ANYKERNEL3_DIR/

    echo -e "$yellow**** Cloning KPM patch binary ****$nocol"
    wget --tries=3 "https://github.com/SukiSU-Nova/SukiSU_KernelPatch_patch/releases/download/${KPM_VERSION}/patch_linux"
    chmod +x patch_linux
    echo -e "$yellow**** Now patching the Kernel Binary with KPM****$nocol"
    echo  # Blank line
    ./patch_linux
    rm -rf Image patch_linux
    mv oImage Image

    if [[ "$ARTIFACT" == "Image.gz" ]]; then
        echo "Compressing Image -> Image.gz"
        gzip -n -k -f -9 ./Image > ./Image.gz
        rm -rf Image
    fi
    cd $KERNELDIR
}

APATCH() {
    log_section "Now applying apatch patches"
    cd $KERNELDIR

    echo -e "$yellow**** Copying generated Image to anykernel 3 folder ****$nocol"
    cp "$KERNELDIR/out/arch/arm64/boot/Image" "$ANYKERNEL3_DIR/"
    cd $ANYKERNEL3_DIR/

    echo -e "$yellow**** Cloning apatch and other needed binaries ****$nocol"
    wget --tries=3 "https://github.com/bmax121/KernelPatch/releases/download/${KPTOOLS_VER}/kptools-linux"
    wget --tries=3 "https://github.com/bmax121/KernelPatch/releases/download/${APATCH_VER}/kpimg-android"
    chmod +x kptools-linux
    echo -e "$yellow**** Now patching the Kernel Binary with APATCH****$nocol"
    echo  # Blank line
    read -rp "Enter a strong SUPERKEY for apatch (atleast 8 characters with letters and numbers): " SUPER_KEY
    echo  # Blank line
    export SUPER_KEY
    ./kptools-linux -p --image Image --skey "${SUPER_KEY}" --kpimg kpimg-android --out oImage
    rm -rf Image kptools-linux kpimg-android
    mv oImage Image

    if [[ "$ARTIFACT" == "Image.gz" ]]; then
        echo "Compressing Image -> Image.gz"
        gzip -n -k -f -9 ./Image > ./Image.gz
        rm -rf Image
    fi
    cd $KERNELDIR
}

Final_CLEANUP() {
    cd "$KERNELDIR" || exit 1

    if [[ "$ENABLE_KSU" == "1" ]]; then
        log_section "Final Clean: Removing KernelSU Framework"
        curl -fsSL \
          "https://raw.githubusercontent.com/tiann/KernelSU/main/kernel/setup.sh" \
          | bash -s -- --cleanup \
          || { echo -e "${red}KernelSU cleanup failed!${nocol}"; exit 1; }
    fi

    if [[ "$ENABLE_KSU_NEXT" == "1" ]]; then
        log_section "Final Clean: Removing KernelSU-Next Framework"
        curl -fsSL \
          "https://raw.githubusercontent.com/rifsxd/KernelSU-Next/next-susfs/kernel/setup.sh" \
          | bash -s -- --cleanup \
          || { echo -e "${red}KernelSU-Next cleanup failed!${nocol}"; exit 1; }
    fi

    if [[ "$ENABLE_SUKISU" == "1" ]]; then
        log_section "Final Clean: Removing SukiSU-Nova Framework"
        # Local cleanup: removes the symlink, the drivers/Makefile hook, the
        # drivers/Kconfig source line and the cloned KernelSU tree.  No
        # network call is needed.
        cleanup_ksu_integration
    fi

    log_section "To reset repository to pristine state and clean SUSFS patches, run the following command:"
    echo -e "${blue}Warning! Running this command will also reset any uncommited changes that haven't been pushed yet!${nocol}"
    echo
    echo -e "${yellow}git reset --hard HEAD && git clean -xfd${nocol}"
}

# ------------------- # Call and test functions as needed # ------------------------------- # 

main() {
    start
    # Clean previous build artifacts
    clean_kernel
    # Setup the enviroment
    setup_env
    # Apply patches in correct order
    APPLY_PATCHES
    build_kernel
    zip_kernel
    if [ "$BUILD_MODULES" == "y" ]; then
        build_modules
    fi
    # Final summary and cleanup
    summary
    Final_CLEANUP
}

# Invoke main
main
