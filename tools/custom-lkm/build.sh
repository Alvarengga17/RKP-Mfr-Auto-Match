#!/usr/bin/env bash
# Build rkpvb.ko for one phone's kernel, from the kernel info that phone dumped
# (WebUI: Settings > Kernel patch > Dump kernel info) and that kernel's source.
# Run by .github/workflows/custom-lkm.yml in your fork; see docs/custom-lkm.md.
#
#   build.sh plan   read the dump and settings, check them, pick the toolchain;
#                   prints key=value lines (TOOLCHAIN_ID for the cache, ...)
#   build.sh build  fetch the source and toolchain, configure, build, check;
#                   leaves out/rkpvb.ko and out/build-info.txt
#
# Settings come from custom-lkm/build.conf, and the workflow's inputs (IN_*)
# override them. Nothing from the dump or the settings is ever run as code: the
# dump is read as key=value text and MAKE_ARGS only as NAME=value words.
#
# Why each step is what it is:
#   * The config is the phone's own /proc/config.gz when it has one: struct
#     layouts follow it, and a module built with another layout reads the wrong
#     fields. The module checks this at load (layout_ok) and refuses to start.
#   * Only modules_prepare runs, never a kernel build, so there is no
#     Module.symvers: the object carries no symbol CRCs (not even
#     module_layout), which the kernel accepts with a warning, so CRCs that a
#     slightly different source would compute differently cannot stop it.
#   * UTS_RELEASE is set to the phone's uname -r, so the vermagic matches
#     exactly and the loader can tell the object belongs to this kernel.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=${WORK:-$ROOT/.custom-lkm}
OUT=${OUT:-$ROOT/out}
TC_DIR=${TC_DIR:-$WORK/toolchains}
CONF=${CONF:-$ROOT/custom-lkm/build.conf}

note()  { echo "::notice::$*"; }
warn()  { echo "::warning::$*"; WARNINGS+=("$*"); }
die()   { echo "::error::$*"; exit 1; }
WARNINGS=()

# ---- the dump ----------------------------------------------------------------
DUMP=${DUMP:-}
if [[ -z "$DUMP" ]]; then
  DUMP=$(grep -l '^RKPVB_DUMP=1' "$ROOT"/custom-lkm/*.txt 2>/dev/null | head -n 1 || true)
fi
dval() { sed -n "s/^$1=//p" "$DUMP" | head -n 1 | tr -d '\r'; }
cval() { [[ -f "$CONF" ]] || return 0; sed -n "s/^[[:space:]]*$1[[:space:]]*=//p" "$CONF" | head -n 1 | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }

load_settings() {
  RELEASE=$(dval RELEASE); VERSION=$(dval VERSION); MACHINE=$(dval MACHINE)
  BLOCKERS=$(dval BLOCKERS); DONOR_VERMAGIC=$(dval DONOR_VERMAGIC); MODEL=$(dval MODEL)
  KERNEL_SOURCE=${IN_KERNEL_SOURCE:-$(cval KERNEL_SOURCE)}
  KERNEL_REF=${IN_KERNEL_REF:-$(cval KERNEL_REF)}
  KERNEL_DIR=${IN_KERNEL_DIR:-$(cval KERNEL_DIR)}
  DEFCONFIG=${IN_DEFCONFIG:-$(cval DEFCONFIG)}
  MAKE_ARGS=${IN_MAKE_ARGS:-$(cval MAKE_ARGS)}
  CONFIG_OVERRIDES=${IN_CONFIG_OVERRIDES:-$(cval CONFIG_OVERRIDES)}
  TOOLCHAIN=${IN_TOOLCHAIN:-$(cval TOOLCHAIN)}; TOOLCHAIN=${TOOLCHAIN:-auto}
}

# What the phone's kernel was compiled with, from /proc/version:
#   "... (Android (6443078 based on r383902) clang version 11.0.1 (...), LLD 11.0.1) #1 SMP PREEMPT ..."
#   "... (gcc version 4.9.x 20150123 (prerelease) (GCC) ) #1 SMP PREEMPT ..."
pick_toolchain() {
  CC_FAMILY=gcc; CLANG_REV=""; USES_LLD=0
  [[ "$VERSION" == *"clang version"* ]] && CC_FAMILY=clang
  [[ "$VERSION" =~ based\ on\ (r[0-9]+[a-z0-9]*) ]] && CLANG_REV=${BASH_REMATCH[1]}
  [[ "$VERSION" =~ LLD\ [0-9] ]] && USES_LLD=1
  case "$TOOLCHAIN" in
    auto)   if [[ $CC_FAMILY == clang ]]; then
              TOOLCHAIN_ID=${CLANG_REV:+aosp-clang-$CLANG_REV}
              # "Proton clang version 13.0.0 (...)" has no "based on rNNNNNN": it is kdrag0n's Proton clang build
              [[ -z "$TOOLCHAIN_ID" && "$VERSION" == *"Proton clang"* ]] && TOOLCHAIN_ID=proton-clang
              TOOLCHAIN_ID=${TOOLCHAIN_ID:-system-clang}
            else TOOLCHAIN_ID=aosp-gcc-4.9; fi ;;
    proton|proton-clang) CC_FAMILY=clang; TOOLCHAIN_ID=proton-clang ;;
    system|system-clang) CC_FAMILY=clang; TOOLCHAIN_ID=system-clang ;;
    gcc|system-gcc)      CC_FAMILY=gcc;   TOOLCHAIN_ID=system-gcc ;;
    clang-r*|r*)         CC_FAMILY=clang; CLANG_REV=r${TOOLCHAIN#*r}; TOOLCHAIN_ID=aosp-clang-$CLANG_REV ;;
    *) die "TOOLCHAIN must be auto, proton-clang, system-clang, system-gcc or clang-rNNNNNN (got '$TOOLCHAIN')" ;;
  esac
}

# MAKE_ARGS are handed to make as separate NAME=value words: no $ (make would expand $(shell ...)), no quotes, no
# shell or make metacharacters.
check_make_args() {
  local w re='^[A-Za-z_][A-Za-z0-9_]*=[^;&|`$<>()"'"'"'\\*?]*$' words=()
  read -r -a words <<< "$MAKE_ARGS"            # split on blanks, no globbing
  for w in "${words[@]}"; do
    [[ "$w" =~ $re ]] || die "MAKE_ARGS takes NAME=value words only, without \$, quotes or brackets (got '$w')"
  done
}

# CONFIG_OVERRIDES: NAME=y or NAME=n words (CONFIG_NAME=y / CONFIG_NAME=n) applied to the phone's config before it is
# resolved. For when the phone's /proc/config.gz does not describe the kernel that really runs (the struct layouts the
# object reads follow the config). Nothing else is accepted: no values, quotes or shell characters.
check_config_overrides() {
  local w words=()
  read -r -a words <<< "$CONFIG_OVERRIDES"
  for w in "${words[@]}"; do
    [[ "$w" =~ ^CONFIG_[A-Z0-9_]+=[yn]$ ]] || die "CONFIG_OVERRIDES takes CONFIG_NAME=y or CONFIG_NAME=n words only (got '$w')"
  done
}

apply_config_overrides() {
  local w n v words=()
  [[ -n "$CONFIG_OVERRIDES" ]] || return 0
  check_config_overrides
  read -r -a words <<< "$CONFIG_OVERRIDES"
  for w in "${words[@]}"; do
    n=${w%%=*}; v=${w#*=}
    sed -i -E "/^(# )?$n(=| is not set)/d" "$O/.config"
    if [[ $v == y ]]; then echo "$n=y" >> "$O/.config"; else echo "# $n is not set" >> "$O/.config"; fi
    note "config override: $n=$v (not what the base config says)"
  done
}

# olddefconfig may silently undo an override (a dependency it cannot meet): the object would then have the wrong layout.
verify_config_overrides() {
  local w n v words=()
  [[ -n "$CONFIG_OVERRIDES" ]] || return 0
  read -r -a words <<< "$CONFIG_OVERRIDES"
  for w in "${words[@]}"; do
    n=${w%%=*}; v=${w#*=}
    if [[ $v == y ]]; then grep -qx "$n=y" "$O/.config" || die "override $n=y did not survive olddefconfig"
    else ! grep -qx "$n=y" "$O/.config" || die "override $n=n did not survive olddefconfig"; fi
  done
}

# Why a kernel cannot take any module like this one; the phone wrote these.
explain_blocker() {
  case "$1" in
    arch)           echo "the kernel is not arm64" ;;
    modules)        echo "the kernel was built without loadable module support (CONFIG_MODULES)" ;;
    signed-only)    echo "the kernel only loads modules signed with its own key (module.sig_enforce)" ;;
    lkmauth)        echo "Samsung's LKM authentication (CONFIG_TIMA_LKMAUTH) only lets Samsung's modules load" ;;
    hw-breakpoints) echo "the kernel has no hardware breakpoint support (CONFIG_HAVE_HW_BREAKPOINT / PERF_EVENTS)" ;;
    hooks)          echo "the kernel has neither kprobes nor tracepoints to hook" ;;
    *)              echo "$1" ;;
  esac
}

cmd_plan() {
  if [[ -z "$DUMP" || ! -f "$DUMP" ]]; then
    note "No kernel info yet: upload rkpvb-kernel-info.txt (WebUI: Settings > Kernel patch > Dump kernel info) to the custom-lkm folder, then this builds."
    echo "READY=0"; return 0
  fi
  load_settings
  [[ -n "$RELEASE" ]] || die "$DUMP has no RELEASE line: dump it again from the WebUI."
  [[ "$MACHINE" == aarch64 ]] || die "This phone's kernel is '$MACHINE'; the object is arm64 only."
  if [[ -n "$BLOCKERS" ]]; then
    for b in $BLOCKERS; do echo "::error::No module can load on this kernel: $(explain_blocker "$b")."; done
    die "Building would not help on this kernel (see docs/custom-lkm.md, 'Kernels that cannot load it')."
  fi
  [[ -n "$KERNEL_SOURCE" ]] || die "Set KERNEL_SOURCE in custom-lkm/build.conf (or the workflow input) to your kernel's source: see docs/custom-lkm.md, 'Find your kernel source'."
  if [[ "$(dval CONFIG)" != gzip-base64 && -z "$DEFCONFIG" ]]; then
    die "This kernel has no /proc/config.gz, so set DEFCONFIG in custom-lkm/build.conf (the defconfig your kernel is built from)."
  fi
  check_make_args
  check_config_overrides
  pick_toolchain
  echo "READY=1"
  echo "RELEASE=$RELEASE"
  echo "TOOLCHAIN_ID=$TOOLCHAIN_ID"
}

# ---- toolchains --------------------------------------------------------------
# AOSP clang by the revision in /proc/version (r383902, r416183b, ...). The
# prebuilts repository keeps only current revisions on main, so release
# branches are tried too, and suffix-less names (r383902b1 -> r383902b -> r383902).
get_aosp_clang() {
  local rev=$1 dir="$TC_DIR/clang-$1" r ref url
  [[ -x "$dir/bin/clang" ]] && { echo "$dir"; return 0; }
  local revs=("$rev") base=$rev
  while [[ "$base" =~ ^(r[0-9]+[a-z0-9]*)[a-z0-9]$ ]]; do base=${BASH_REMATCH[1]}; revs+=("$base"); done
  for r in "${revs[@]}"; do
    for ref in main master android16-release android15-release android14-release android13-release \
               android12L-release android12-release android11-release android10-release; do
      url="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/$ref/clang-$r.tar.gz"
      if curl -fsSL --retry 2 --connect-timeout 20 -o "$WORK/clang.tgz" "$url" 2>/dev/null; then
        mkdir -p "$dir" && tar -xzf "$WORK/clang.tgz" -C "$dir" && rm -f "$WORK/clang.tgz"
        if [[ -x "$dir/bin/clang" ]]; then echo "::notice::AOSP clang $r from $ref" >&2; echo "$dir"; return 0; fi
      fi
    done
  done
  rm -rf "$dir" "$WORK/clang.tgz"
  return 1
}

# Proton clang (kdrag0n): what many community 4.x kernels are built with. Kept in $WORK, not in the cached toolchain
# folder, so the big checkout is not saved to the cache on every run.
get_proton_clang() {
  local dir="$WORK/proton-clang" f
  if [[ ! -x "$dir/bin/clang" ]]; then
    rm -rf "$dir"
    if git clone -q --depth 1 https://github.com/kdrag0n/proton-clang "$dir" 2>/dev/null && [[ -x "$dir/bin/clang" ]]; then
      rm -rf "$dir/.git"
    else
      rm -rf "$dir"; return 1
    fi
  fi
  # Only the LLVM tools go on PATH. Proton's own GNU ld/as are old and cannot read this runner's glibc
  # ("unknown type [0x13] section .relr.dyn"), which breaks the kernel's host tools if they come first.
  rm -rf "$dir/llvm-bin"; mkdir -p "$dir/llvm-bin"
  for f in "$dir"/bin/clang* "$dir"/bin/ld.lld "$dir"/bin/lld* "$dir"/bin/llvm-*; do
    [[ -e "$f" ]] && ln -sf "$f" "$dir/llvm-bin/${f##*/}"
  done
  echo "$dir"
}

# AOSP GCC 4.9 (what pre-clang Android kernels were built with), from LineageOS' copy on GitHub.
get_aosp_gcc() {
  local dir="$TC_DIR/aarch64-linux-android-4.9"
  [[ -x "$dir/bin/aarch64-linux-android-gcc" ]] && { echo "$dir"; return 0; }
  rm -rf "$dir"
  git clone -q --depth 1 -b lineage-19.1 \
    https://github.com/LineageOS/android_prebuilts_gcc_linux-x86_aarch64_aarch64-linux-android-4.9 "$dir" 2>/dev/null \
    && [[ -x "$dir/bin/aarch64-linux-android-gcc" ]] && { echo "$dir"; return 0; }
  rm -rf "$dir"; return 1
}

system_clang_dir() {
  local v
  for v in 20 19 18 17 16 15 14; do [[ -x /usr/lib/llvm-$v/bin/clang ]] && { echo "/usr/lib/llvm-$v"; return 0; }; done
  command -v clang >/dev/null && { dirname "$(dirname "$(command -v clang)")"; return 0; }
  return 1
}

# GNU binutils for clang builds, in a folder of their own. Kernels before 5.10 point clang at the folder of
# $(CROSS_COMPILE)elfedit with --prefix, and a newer clang takes a plain "as" from there first: in /usr/bin that is
# the runner's x86 assembler ("unrecognized option '-EL'"). A folder holding only the prefixed tools leaves it the
# cross assembler.
cross_dir() {
  local d="$WORK/cross" f
  mkdir -p "$d"
  for f in /usr/bin/aarch64-linux-gnu-* /usr/bin/arm-linux-gnueabi-*; do
    [[ -e "$f" ]] && ln -sf "$f" "$d/${f##*/}"
  done
  echo "$d"
}

# Fills MAKEV (the make variables) and PATH for the chosen toolchain.
setup_toolchain() {
  local d
  MAKEV=(ARCH=arm64 "HOSTCFLAGS=-fcommon")
  if [[ $CC_FAMILY == clang ]]; then
    d=""
    if [[ $TOOLCHAIN_ID == aosp-clang-* ]]; then
      d=$(get_aosp_clang "$CLANG_REV") || { warn "AOSP clang $CLANG_REV could not be downloaded; using the runner's clang instead (fine for most kernels)."; d=""; }
    elif [[ $TOOLCHAIN_ID == proton-clang ]]; then
      d=$(get_proton_clang) || { warn "Proton clang could not be downloaded; using the runner's clang instead."; d=""; }
    fi
    if [[ -z "$d" ]]; then d=$(system_clang_dir) || die "no clang on this runner"; TOOLCHAIN_USED="system clang ($("$d/bin/clang" --version | head -n 1))"
    elif [[ $TOOLCHAIN_ID == proton-clang ]]; then TOOLCHAIN_USED="Proton clang ($("$d/bin/clang" --version | head -n 1))"
    else TOOLCHAIN_USED="AOSP clang $CLANG_REV"; fi
    if [[ -d "$d/llvm-bin" ]]; then export PATH="$d/llvm-bin:$PATH"; else export PATH="$d/bin:$PATH"; fi
    # GNU binutils for kernels that still assemble and link with them (most 4.x clang kernels)
    local x; x=$(cross_dir)
    MAKEV+=(CC=clang CLANG_TRIPLE=aarch64-linux-gnu- "CROSS_COMPILE=$x/aarch64-linux-gnu-")
    if (( USES_LLD )); then
      if (( KVER >= 507 )); then MAKEV=(ARCH=arm64 "HOSTCFLAGS=-fcommon" LLVM=1 CLANG_TRIPLE=aarch64-linux-gnu- "CROSS_COMPILE=$x/aarch64-linux-gnu-")
      else MAKEV+=(LD=ld.lld AR=llvm-ar NM=llvm-nm OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump STRIP=llvm-strip); fi
    fi
    STRIP_BIN=llvm-strip
  else
    if [[ $TOOLCHAIN_ID == aosp-gcc-4.9 ]] && d=$(get_aosp_gcc); then
      export PATH="$d/bin:$PATH"; MAKEV+=(CROSS_COMPILE=aarch64-linux-android-); STRIP_BIN=aarch64-linux-android-strip
      TOOLCHAIN_USED="AOSP GCC 4.9"
    else
      [[ $TOOLCHAIN_ID == aosp-gcc-4.9 ]] && warn "AOSP GCC 4.9 could not be downloaded; using the runner's GCC instead."
      MAKEV+=(CROSS_COMPILE=aarch64-linux-gnu-); STRIP_BIN=aarch64-linux-gnu-strip
      TOOLCHAIN_USED="system GCC ($(aarch64-linux-gnu-gcc --version | head -n 1))"
    fi
  fi
  # No 32-bit (compat) vDSO: a module never needs it, and a compiler newer than the tree's fails on it. Left unset,
  # CROSS_COMPILE_ARM32 / CROSS_COMPILE_COMPAT make the kernel skip it with a warning; MAKE_ARGS can still set them.
  # Vendor trees add -Werror; a newer compiler than theirs must not fail on their own warnings.
  # No stack protector in the module: the object must not need __stack_chk_guard / __stack_chk_fail from the kernel.
  # The phone's config has CONFIG_STACKPROTECTOR_STRONG=y, so the module would otherwise be compiled with it; on a
  # kernel that does not export those two symbols, "Load now" then fails with "Unknown symbol __stack_chk_guard".
  # KCFLAGS comes after the kernel's own stack-protector flag, so this one wins.
  MAKEV+=("KCFLAGS=-Wno-error -fno-stack-protector")
  # MAKE_ARGS: extra NAME=value variables some trees need (Samsung: ANDROID_MAJOR_VERSION=..., PLATFORM_VERSION=...)
  check_make_args
  local words=()
  read -r -a words <<< "$MAKE_ARGS"
  MAKEV+=("${words[@]}")
}

# ---- source ------------------------------------------------------------------
fetch_source() {
  SRC="$WORK/src"
  if [[ -d "$KERNEL_SOURCE" ]]; then
    SRC=$KERNEL_SOURCE                                   # a local tree (testing)
  elif [[ "$KERNEL_SOURCE" =~ \.(tar\.gz|tgz|tar\.xz|txz|tar\.bz2|tbz2|tar|zip)(\?.*)?$ ]]; then
    rm -rf "$SRC"; mkdir -p "$SRC"
    curl -fL --retry 3 -o "$WORK/src.arc" "$KERNEL_SOURCE" || die "could not download $KERNEL_SOURCE"
    case "$KERNEL_SOURCE" in
      *.zip*) unzip -q "$WORK/src.arc" -d "$SRC" ;;
      *)      tar -xf "$WORK/src.arc" -C "$SRC" ;;
    esac
    rm -f "$WORK/src.arc"
    # OEM bundles (Samsung) wrap the kernel in its own Kernel.tar.gz next to the platform part
    if ! find "$SRC" -maxdepth 3 -name Makefile -exec grep -l '^PATCHLEVEL = ' {} + >/dev/null 2>&1; then
      local inner; inner=$(find "$SRC" -maxdepth 2 -iname 'kernel*.tar*' | head -n 1)
      [[ -n "$inner" ]] && tar -xf "$inner" -C "$SRC"
    fi
  else
    rm -rf "$SRC"
    if ! git clone -q --depth 1 ${KERNEL_REF:+--branch "$KERNEL_REF"} "$KERNEL_SOURCE" "$SRC" 2>/dev/null; then
      [[ -n "$KERNEL_REF" ]] || die "could not clone $KERNEL_SOURCE"
      # KERNEL_REF may be a commit rather than a branch or tag
      rm -rf "$SRC"; git init -q "$SRC"
      git -C "$SRC" fetch -q --depth 1 "$KERNEL_SOURCE" "$KERNEL_REF" && git -C "$SRC" checkout -q FETCH_HEAD \
        || die "could not fetch $KERNEL_REF from $KERNEL_SOURCE"
    fi
  fi
  if [[ -n "$KERNEL_DIR" ]]; then
    KSRC="$SRC/$KERNEL_DIR"
  else
    # the top Makefile of a kernel tree says VERSION / PATCHLEVEL; take the shallowest
    KSRC=$(find "$SRC" -maxdepth 3 -name Makefile -print0 | xargs -0 grep -l '^PATCHLEVEL = ' 2>/dev/null \
      | awk '{ print length($0) " " $0 }' | sort -n | head -n 1 | cut -d' ' -f2-)
    KSRC=${KSRC%/Makefile}
  fi
  [[ -n "$KSRC" && -f "$KSRC/Makefile" ]] || die "no kernel Makefile found in the source; set KERNEL_DIR in custom-lkm/build.conf"
  local v p s
  v=$(sed -n 's/^VERSION = //p' "$KSRC/Makefile"); p=$(sed -n 's/^PATCHLEVEL = //p' "$KSRC/Makefile"); s=$(sed -n 's/^SUBLEVEL = //p' "$KSRC/Makefile")
  SRC_VER="$v.$p.$s"; KVER=$(( v * 100 + p ))
  local rel=${RELEASE%%[-+]*}
  if [[ "${rel%.*}" != "$v.$p" ]]; then
    die "The source is Linux $SRC_VER but the phone runs $RELEASE: that is another kernel. Check KERNEL_SOURCE / KERNEL_REF."
  elif [[ "$rel" != "$SRC_VER" ]]; then
    warn "The source is Linux $SRC_VER, the phone runs $rel: close, but structures can differ between the two. Use the exact source if the object does not load."
  fi
}

# ---- configure, build, check -------------------------------------------------
# Some trees get KernelSU linked in by their own build workflow: drivers/Kconfig already says
# source "drivers/kernelsu/Kconfig", but the folder only exists after that workflow's symlink, so kconfig stops with
# "can't open file". This build never compiles KernelSU; it needs the option names to exist so the phone's own
# CONFIG_KSU* values stay in the config. Make each missing Kconfig a stub that declares those (and nothing else).
# $1 is the make target to run (olddefconfig, or the DEFCONFIG).
KCONFIG_STUBS=()
run_kconfig() {
  local tgt=$1 i out f src t
  for i in 1 2 3 4 5 6 7 8; do
    if out=$(make -s -C "$KSRC" O="$O" "${MAKEV[@]}" "$tgt" 2>&1 </dev/null); then return 0; fi
    f=$(printf '%s\n' "$out" | sed -n "s/.*can't open file \"\([^\"]*\)\".*/\1/p" | head -n 1)
    if [[ -z "$f" || -e "$KSRC/$f" || "$f" == /* || "$f" == *..* ]]; then printf '%s\n' "$out" | tail -n 15 >&2; return 1; fi
    mkdir -p "$(dirname "$KSRC/$f")"
    src=$O/.config; [[ -f "$WORK/config.phone" ]] && src=$WORK/config.phone
    {
      echo "# stub made by build.sh: $f is not in the source tree (the tree's own build workflow links it in)"
      case "$f" in
        *kernelsu*|*ksu*|*KernelSU*)
          { grep -hoE '^(# )?CONFIG_KSU[A-Z0-9_]*(=.*| is not set)$' "$src" 2>/dev/null || true; } | while IFS= read -r l; do
            n=${l#\# }; n=${n#CONFIG_}; n=${n%% *}; n=${n%%=*}
            case "$l" in
              *=\"*) t=string ;;
              *=[0-9]*) t=int ;;
              *) t=bool ;;
            esac
            printf 'config %s\n\t%s "%s"\n' "$n" "$t" "$n"
          done | awk '!seen[$0]++' ;;
      esac
    } > "$KSRC/$f"
    KCONFIG_STUBS+=("$f")
    echo "kconfig: $f is not in the source tree, made a stub for it" >&2
  done
  return 1
}

build_config() {
  local w
  O="$WORK/obj"; rm -rf "$O"; mkdir -p "$O"
  # A DEFCONFIG set in build.conf wins over the phone's /proc/config.gz: on some kernels config.gz is a stock copy that is
  # not the config the running kernel was built from (here it is a hard-coded copy of the stock defconfig).
  if [[ -z "$DEFCONFIG" && "$(dval CONFIG)" == gzip-base64 ]]; then
    sed -n '/^-----BEGIN CONFIG-----$/,/^-----END CONFIG-----$/p' "$DUMP" | sed '1d;$d' | tr -d '\r' | base64 -d | gunzip > "$O/.config" \
      || die "the config in the dump is damaged: dump it again"
    cp "$O/.config" "$WORK/config.phone"
    CONFIG_FROM="the phone (/proc/config.gz)"
  else
    run_kconfig "$DEFCONFIG" || die "make $DEFCONFIG failed"
    CONFIG_FROM="$DEFCONFIG"
  fi
  apply_config_overrides
  run_kconfig olddefconfig || make -s -C "$KSRC" O="$O" "${MAKEV[@]}" oldconfig </dev/null >/dev/null 2>&1 || true
  verify_config_overrides
  # Options the toolchain here could not keep (olddefconfig drops what a compiler cannot do): any that shape
  # task_struct or the calling convention can make the object refuse to load (layout check) or misbehave.
  if [[ -f "$WORK/config.phone" ]]; then
    CONFIG_CHANGED=$(diff <(grep -E '^CONFIG_[A-Z0-9_]+=' "$WORK/config.phone" | grep -vE '^CONFIG_(CC_|CLANG_|GCC_|LD_|AS_|LLD_|TOOLS_|PAHOLE_|RUSTC_|RUST|PLUGIN_|KASAN_STACK)' | sort) \
                         <(grep -E '^CONFIG_[A-Z0-9_]+=' "$O/.config" | grep -vE '^CONFIG_(CC_|CLANG_|GCC_|LD_|AS_|LLD_|TOOLS_|PAHOLE_|RUSTC_|RUST|PLUGIN_|KASAN_STACK)' | sort) \
                    | sed -n 's/^< //p' | head -n 40 || true)
    for w in $CONFIG_OVERRIDES; do CONFIG_CHANGED=$(printf '%s\n' "$CONFIG_CHANGED" | grep -v "^${w%%=*}=" || true); done
    if [[ -n "$CONFIG_CHANGED" ]]; then
      warn "Some of the phone's config did not survive this toolchain (first ones: $(echo "$CONFIG_CHANGED" | head -n 5 | tr '\n' ' ')). If the object does not load, set TOOLCHAIN to the exact clang revision."
    fi
  fi
}

build_module() {
  make -s -C "$KSRC" O="$O" "${MAKEV[@]}" -j"$(nproc)" modules_prepare || die "modules_prepare failed (see the log above); MAKE_ARGS or TOOLCHAIN may need setting"
  # vermagic = this exact kernel: UTS_RELEASE is what modules_prepare generated from the source; use the phone's
  printf '#define UTS_RELEASE "%s"\n' "$RELEASE" > "$O/include/generated/utsrelease.h"
  printf '%s\n' "$RELEASE" > "$O/include/config/kernel.release"
  MOD="$WORK/mod"; rm -rf "$MOD"; cp -r "$ROOT/lkm/kernel" "$MOD"
  # CC_FLAGS_SCS= (on the command line, so it beats the Makefile): the object is compiled WITHOUT shadow-call-stack
  # instrumentation. With it, the object's first instruction is "str x30, [x18], #8"; on a kernel that does not run a
  # shadow call stack, x18 is not a stack pointer and that store crashes the phone the moment the object loads.
  # -ffixed-x18 (from the phone's config, when SCS is on there) stays, so the object never touches x18 either way.
  make -C "$KSRC" O="$O" "${MAKEV[@]}" CC_FLAGS_SCS= M="$MOD" -j"$(nproc)" modules 2>&1 | grep -vE 'WARNING: modpost: .* undefined!|Module.symvers is missing|unresolved symbol warnings|may not have dependencies|suppressed [0-9]+ unresolved' || true
  [[ -f "$MOD/rkpvb.ko" ]] || die "the module did not build (see the log above)"
  $STRIP_BIN --strip-debug "$MOD/rkpvb.ko" 2>/dev/null || true
}

check_module() {
  local info vm name
  local oc
  for oc in aarch64-linux-gnu-objcopy llvm-objcopy objcopy; do command -v "$oc" >/dev/null && break; done
  info=$("$oc" -O binary -j .modinfo "$MOD/rkpvb.ko" /dev/stdout 2>/dev/null | tr '\0' '\n' || true)
  [[ -n "$info" ]] || info=$(strings -a "$MOD/rkpvb.ko")
  vm=$(printf '%s\n' "$info" | sed -n 's/^vermagic=//p' | head -n 1)
  name=$(printf '%s\n' "$info" | sed -n 's/^name=//p' | head -n 1)
  [[ "$vm" == "$RELEASE "* ]] || die "the object's vermagic '$vm' does not start with '$RELEASE'"
  [[ -z "$name" || "$name" == rkpvb ]] || die "the object is named '$name', not rkpvb"
  VERMAGIC=$vm
  # Undefined symbols the kernel must provide: list them, and refuse the two stack-protector ones.
  local nm_bin und
  for nm_bin in llvm-nm aarch64-linux-gnu-nm nm; do command -v "$nm_bin" >/dev/null && break; done
  und=$("$nm_bin" -u "$MOD/rkpvb.ko" 2>/dev/null | awk '{print $NF}' | sort -u || true)
  if [[ -n "$und" ]]; then
    echo "undefined symbols the kernel must export:"; printf '  %s\n' $und
    if printf '%s\n' "$und" | grep -qE '^__stack_chk_(guard|fail)$'; then
      die "the object still needs __stack_chk_guard/__stack_chk_fail (stack protector on); the running kernel may not export them"
    fi
  fi
  # No shadow-call-stack push/pop in the object: the instructions that use x18 as a stack pointer.
  local od
  for od in llvm-objdump aarch64-linux-gnu-objdump objdump; do command -v "$od" >/dev/null && break; done
  if "$od" -d "$MOD/rkpvb.ko" > "$WORK/rkpvb.dis" 2>/dev/null && grep -q 'x30' "$WORK/rkpvb.dis"; then
    if grep -qE 'x30, \[x18|x30, \[x18, #-' "$WORK/rkpvb.dis"; then
      die "the object still pushes to the shadow call stack (x18): it would crash a kernel that does not run SCS"
    fi
    SCS_CHECK="no shadow-call-stack instructions in the object (checked with $od)"
  else
    warn "could not disassemble the object to check for shadow-call-stack instructions"
    SCS_CHECK="shadow-call-stack check skipped (no arm64 disassembler)"
  fi
  if [[ -n "$DONOR_VERMAGIC" && "${DONOR_VERMAGIC#* }" != "${vm#* }" ]]; then
    warn "This kernel's own modules say '${DONOR_VERMAGIC#* }' after the release, this object '${vm#* }': the module loader patches the vermagic, but the difference means the config is not the phone's."
  fi
}

write_output() {
  mkdir -p "$OUT"
  cp "$MOD/rkpvb.ko" "$OUT/rkpvb.ko"
  {
    echo "rkpvb.ko for $RELEASE${MODEL:+ ($MODEL)}"
    echo "vermagic: $VERMAGIC"
    echo "source: $KERNEL_SOURCE${KERNEL_REF:+ @ $KERNEL_REF}${KERNEL_DIR:+ ($KERNEL_DIR)}, Linux $SRC_VER"
    echo "config: $CONFIG_FROM"
    echo "layout: CONFIG_SHADOW_CALL_STACK=$(grep -qx 'CONFIG_SHADOW_CALL_STACK=y' "$O/.config" && echo y || echo n) CONFIG_STACKPROTECTOR=$(grep -qx 'CONFIG_STACKPROTECTOR=y' "$O/.config" && echo y || echo n) CONFIG_THREAD_INFO_IN_TASK=$(grep -qx 'CONFIG_THREAD_INFO_IN_TASK=y' "$O/.config" && echo y || echo n)${CONFIG_OVERRIDES:+ (overrides: $CONFIG_OVERRIDES)}"
    echo "scs: $SCS_CHECK"
    echo "toolchain: $TOOLCHAIN_USED"
    ((${#KCONFIG_STUBS[@]})) && echo "kconfig stubs: ${KCONFIG_STUBS[*]}"
    echo "module source: $(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo '?')"
    if ((${#WARNINGS[@]})); then echo "warnings:"; printf '  - %s\n' "${WARNINGS[@]}"; fi
  } > "$OUT/build-info.txt"
  cat "$OUT/build-info.txt"
  sha256sum "$OUT/rkpvb.ko"
}

cmd_build() {
  [[ -n "$DUMP" && -f "$DUMP" ]] || { note "No kernel info to build from."; return 0; }
  load_settings
  pick_toolchain
  mkdir -p "$WORK" "$TC_DIR"
  fetch_source
  setup_toolchain
  echo "Linux $SRC_VER from $KSRC, phone runs $RELEASE; toolchain: $TOOLCHAIN_USED"
  echo "make variables: ${MAKEV[*]}"
  build_config
  build_module
  check_module
  write_output
}

case "${1:-}" in
  plan)  cmd_plan ;;
  build) cmd_build ;;
  *) echo "usage: build.sh plan|build" >&2; exit 2 ;;
esac
