#!/usr/bin/env bash
# Builds bubblewrap from the pinned upstream release tarball (checked
# against BWRAP_SHA256) and installs `bwrap` into ${CODEWARS_BIN_DIR}.
# `lake comparator` runs dependency resolution, both builds, the exports
# and the kernel replay inside it.
#
# Needs: curl, xz, meson, ninja, a C compiler, pkg-config, libcap-dev.
# Adapted from leanprover/lean-eval's scripts/install_bwrap.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../versions.env
source "${REPO_ROOT}/versions.env"

mkdir -p "${CODEWARS_TOOLS_DIR}" "${CODEWARS_BIN_DIR}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

echo ">>> Fetching bubblewrap ${BWRAP_VERSION}"
curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 \
    --output "${work}/bubblewrap.tar.xz" \
    "https://github.com/containers/bubblewrap/releases/download/v${BWRAP_VERSION}/bubblewrap-${BWRAP_VERSION}.tar.xz"
echo "${BWRAP_SHA256}  ${work}/bubblewrap.tar.xz" | sha256sum --check --quiet
tar -xJf "${work}/bubblewrap.tar.xz" -C "${work}"

echo ">>> Building bubblewrap"
(
    cd "${work}/bubblewrap-${BWRAP_VERSION}"
    meson setup build -Dselinux=disabled -Dman=disabled -Dbash_completion=disabled \
        -Dzsh_completion=disabled -Dtests=false >/dev/null
    ninja -C build >/dev/null
)
# Installed as an ordinary (not setuid) binary: comparator uses
# unprivileged user namespaces, and the judge never runs as root.
install -m 0755 "${work}/bubblewrap-${BWRAP_VERSION}/build/bwrap" "${CODEWARS_BIN_DIR}/bwrap"

echo ">>> bwrap installed: ${CODEWARS_BIN_DIR}/bwrap ($("${CODEWARS_BIN_DIR}/bwrap" --version))"

# Ubuntu 24.04 restricts unprivileged user namespaces through AppArmor.
# bwrap then cannot start, and the judge fails with exit 2 (it never
# silently skips the sandbox). See docs/trust-model.md, "Host requirements".
if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo 0)" = 1 ]; then
    echo "NOTE: kernel.apparmor_restrict_unprivileged_userns=1 on this host;" >&2
    echo "      bwrap needs an AppArmor profile granting it 'userns' (see docs/trust-model.md)." >&2
fi
