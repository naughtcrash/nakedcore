#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

APP_GPR="${1:-examples/hello/hello.gpr}"
MAKE_IMAGE="${2:-yes}"
shift $(( $# >= 1 ? 1 : 0 ))
shift $(( $# >= 1 ? 1 : 0 ))
EXTRA_GPR_ARGS=("$@")

ARCH="x86_64"
for arg in ${EXTRA_GPR_ARGS[@]+"${EXTRA_GPR_ARGS[@]}"}; do
  if [[ "${arg}" == "-XNAKEDCORE_ARCH=aarch64" ]]; then
    ARCH="aarch64"
  elif [[ "${arg}" == "-XNAKEDCORE_ARCH=x86_64" ]]; then
    ARCH="x86_64"
  fi
done

if [[ "${ARCH}" == "aarch64" ]]; then
  TARGET_TRIPLE="aarch64-elf"
  RTS_DIR="${REPO_ROOT}/runtime_aarch64"
  OUT_PREFIX="${REPO_ROOT}/build/aarch64/examples"
else
  TARGET_TRIPLE="x86_64-elf"
  RTS_DIR="${REPO_ROOT}/runtime"
  OUT_PREFIX="${REPO_ROOT}/build/examples"
fi

TC_DIR=""
if [[ -d "${HOME}/.local/share/alire/toolchains" ]]; then
  TC_DIR="$(find "${HOME}/.local/share/alire/toolchains" -maxdepth 1 -name "gnat_${ARCH}_elf*" | sort | tail -n 1)"
fi
GPRBUILD_DIR=""
if [[ -d "${HOME}/.local/share/alire/toolchains" ]]; then
  GPRBUILD_DIR="$(find "${HOME}/.local/share/alire/toolchains" -maxdepth 1 -name "gprbuild*" | sort | tail -n 1)"
fi

if [[ -n "${TC_DIR}" ]]; then
  export PATH="${TC_DIR}/bin:${PATH}"
fi
if [[ -n "${GPRBUILD_DIR}" ]]; then
  export PATH="${GPRBUILD_DIR}/bin:${PATH}"
fi

if [[ ! -f "${RTS_DIR}/adalib/libgnat.a" ]]; then
  "${REPO_ROOT}/tools/build_rts.sh" "${ARCH}"
fi

echo "[BUILD:${ARCH}] Compiling bare-metal image for ${APP_GPR} ${EXTRA_GPR_ARGS[*]:-}..."
gprbuild -p -P "${REPO_ROOT}/${APP_GPR}" \
  "--target=${TARGET_TRIPLE}" \
  "--RTS=${RTS_DIR}" \
  -XNAKEDCORE_TARGET=baremetal \
  "-XNAKEDCORE_ARCH=${ARCH}" \
  -j0 \
  ${EXTRA_GPR_ARGS[@]+"${EXTRA_GPR_ARGS[@]}"}

APP_DIR="$(dirname "${REPO_ROOT}/${APP_GPR}")"
APP_NAME="$(basename "${APP_DIR}")"
if [[ "${APP_NAME}" == "template" ]]; then
  ELF_NAME="template.elf"
else
  ELF_NAME="${APP_NAME}.elf"
fi
ELF_PATH="${OUT_PREFIX}/${APP_NAME}/${ELF_NAME}"

python3 "${REPO_ROOT}/tools/audit_baremetal_elf.py" "${ELF_PATH}"

if [[ "${ARCH}" == "x86_64" ]]; then
  GRUB_FILE="$(command -v x86_64-elf-grub-file || command -v grub-file || true)"
  GRUB_MKRESCUE="$(command -v x86_64-elf-grub-mkrescue || command -v grub-mkrescue || true)"

  if [[ -n "${GRUB_FILE}" ]]; then
    "${GRUB_FILE}" --is-x86-multiboot2 "${ELF_PATH}"
  fi

  if [[ "${MAKE_IMAGE}" == "yes" && -n "${GRUB_MKRESCUE}" ]]; then
    ISO_PATH="${ELF_PATH%.elf}.iso"
    ISO_ROOT="${ELF_PATH%.elf}_isoroot"
    rm -rf "${ISO_ROOT}"
    mkdir -p "${ISO_ROOT}/boot/grub"
    cp "${ELF_PATH}" "${ISO_ROOT}/boot/app.elf"
    cat > "${ISO_ROOT}/boot/grub/grub.cfg" << 'EOF'
serial --unit=0 --speed=115200
terminal_input serial console
terminal_output serial console
set timeout=0
set default=0

menuentry "NakedCore Bare-Metal Application" {
    multiboot2 /boot/app.elf
    boot
}
EOF
    "${GRUB_MKRESCUE}" -o "${ISO_PATH}" "${ISO_ROOT}" 2>/dev/null
    rm -rf "${ISO_ROOT}"
    ls -lh "${ELF_PATH}" "${ISO_PATH}"
  else
    ls -lh "${ELF_PATH}"
  fi
else
  OBJCOPY="$(command -v aarch64-elf-objcopy || true)"
  if [[ "${MAKE_IMAGE}" == "yes" && -n "${OBJCOPY}" ]]; then
    IMG_PATH="${ELF_PATH%.elf}.img"
    "${OBJCOPY}" -O binary "${ELF_PATH}" "${IMG_PATH}"
    ls -lh "${ELF_PATH}" "${IMG_PATH}"
  else
    ls -lh "${ELF_PATH}"
  fi
fi
