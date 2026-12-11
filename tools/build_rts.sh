#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET_REQ="${1:-all}"

NATIVE_TOOLCHAIN_DIR=""
if [[ -d "${HOME}/.local/share/alire/toolchains" ]]; then
  NATIVE_TOOLCHAIN_DIR="$(find "${HOME}/.local/share/alire/toolchains" -maxdepth 1 -name "gnat_native*" | sort | tail -n 1)"
fi

build_arch_rts() {
  local arch="$1"
  local prefix=""
  local rts_dir=""
  local extra_flags=()

  if [[ "${arch}" == "x86_64" ]]; then
    prefix="x86_64-elf"
    rts_dir="${REPO_ROOT}/runtime"
    extra_flags=(-mno-red-zone)
  elif [[ "${arch}" == "aarch64" ]]; then
    prefix="aarch64-elf"
    rts_dir="${REPO_ROOT}/runtime_aarch64"
    extra_flags=()
  else
    echo "ERROR: Unsupported RTS architecture '${arch}'" >&2
    exit 1
  fi

  local tc_dir=""
  if [[ -d "${HOME}/.local/share/alire/toolchains" ]]; then
    tc_dir="$(find "${HOME}/.local/share/alire/toolchains" -maxdepth 1 -name "gnat_${arch}_elf*" | sort | tail -n 1)"
  fi

  local bin_dir=""
  if [[ -n "${tc_dir}" ]]; then
    bin_dir="${tc_dir}/bin"
  elif command -v "${prefix}-gcc" >/dev/null 2>&1; then
    bin_dir="$(dirname "$(command -v "${prefix}-gcc")")"
  else
    if [[ "${TARGET_REQ}" == "all" ]]; then
      echo "[RTS] Skipping ${arch} (${prefix}-gcc not installed)."
      return 0
    fi
    echo "ERROR: gnat_${arch}_elf toolchain not found" >&2
    exit 1
  fi

  local adainc="${rts_dir}/adainclude"
  local adalib="${rts_dir}/adalib"
  mkdir -p "${adainc}" "${adalib}"

  # Share architecture-neutral LP64 custom RTS units from runtime/adainclude
  if [[ "${arch}" != "x86_64" ]]; then
    for shared_unit in system.ads s-parame.ads s-secsta.ads s-secsta.adb gnat_mem_builtins.ads gnat_mem_builtins.adb; do
      cp "${REPO_ROOT}/runtime/adainclude/${shared_unit}" "${adainc}/${shared_unit}"
      chmod 644 "${adainc}/${shared_unit}"
    done
  fi

  # Copy pure target-independent GNAT intrinsic specs (GPL-3.0-or-later WITH GCC-exception-3.1)
  local src_inc=""
  if [[ -n "${tc_dir}" ]]; then
    src_inc="$(find "${tc_dir}" -name "interfac.ads" -exec dirname {} \; 2>/dev/null | head -n 1 || true)"
  fi
  if [[ -z "${src_inc}" && -n "${NATIVE_TOOLCHAIN_DIR}" ]]; then
    src_inc="$(find "${NATIVE_TOOLCHAIN_DIR}" -name "interfac.ads" -exec dirname {} \; 2>/dev/null | head -n 1 || true)"
  fi
  if [[ -n "${src_inc}" ]]; then
    for unit in ada.ads interfac.ads a-unccon.ads s-stoele.ads s-stoele.adb s-maccod.ads s-atacco.ads s-atacco.adb s-unstyp.ads; do
      if [[ ! -f "${adainc}/${unit}" && -f "${src_inc}/${unit}" ]]; then
        cp "${src_inc}/${unit}" "${adainc}/${unit}"
        chmod 644 "${adainc}/${unit}"
      fi
    done
  fi

  chmod -f 644 "${adalib}"/*.ali 2>/dev/null || true
  rm -f "${adalib}"/*.o "${adalib}"/*.ali "${adalib}/libgnat.a"

  local cc="${bin_dir}/${prefix}-gcc"
  local ar="${bin_dir}/${prefix}-ar"
  local ranlib="${bin_dir}/${prefix}-ranlib"

  local cflags=(-c -gnatg -gnatyN -gnat2022 -O2 ${extra_flags[@]+"${extra_flags[@]}"} -fno-pic -fno-pie -ffunction-sections -fdata-sections -nostdinc -I"${adainc}")
  local app_flags=(-c -gnat2022 -O2 ${extra_flags[@]+"${extra_flags[@]}"} -fno-pic -fno-pie -ffunction-sections -fdata-sections -nostdinc "-gnatec=${rts_dir}/gnat.adc" -I"${adainc}")

  echo "[RTS] Building NakedCore zero-footprint SMP-safe runtime (${prefix})..."
  (
    cd "${adalib}"
    "${cc}" "${cflags[@]}" "${adainc}/ada.ads"
    "${cc}" "${cflags[@]}" "${adainc}/system.ads"
    "${cc}" "${cflags[@]}" "${adainc}/interfac.ads"
    "${cc}" "${cflags[@]}" "${adainc}/s-stoele.adb"
    "${cc}" "${cflags[@]}" "${adainc}/s-maccod.ads"
    "${cc}" "${cflags[@]}" "${adainc}/a-unccon.ads"
    "${cc}" "${cflags[@]}" "${adainc}/s-unstyp.ads"
    "${cc}" "${cflags[@]}" "${adainc}/s-parame.ads"
    "${cc}" "${app_flags[@]}" "${adainc}/last_chance_handler.adb"
    "${cc}" "${cflags[@]}" "-gnatec=${rts_dir}/gnat.adc" "${adainc}/s-secsta.adb"
    "${cc}" "${app_flags[@]}" "${adainc}/gnat_mem_builtins.adb"

    "${ar}" rcs libgnat.a ./*.o
    "${ranlib}" libgnat.a
    chmod 444 ./*.ali
  )

  "${bin_dir}/${prefix}-gnatls" -v "--RTS=${rts_dir}" >/dev/null
  echo "[RTS] Built ${adalib}/libgnat.a successfully."
}

case "${TARGET_REQ}" in
  x86_64)  build_arch_rts x86_64 ;;
  aarch64) build_arch_rts aarch64 ;;
  all)
    build_arch_rts x86_64
    build_arch_rts aarch64
    ;;
  *)
    echo "Usage: $0 [x86_64|aarch64|all]" >&2
    exit 2
    ;;
esac
