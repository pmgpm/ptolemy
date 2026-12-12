#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-15.0}   # the oldest macOS Ptolemy runs on (also build-optics.sh)
E=${E:-./epicycle}   # G4-capable isolated engine; do not point at an unpatched G3 engine
mkdir -p build
case "${1-}" in
""|--test) ;;
*) echo "Usage: $0 [--test]" >&2; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then
    echo "Usage: $0 [--test]" >&2
    exit 2
fi
CF="-std=c11 -D_DARWIN_C_SOURCE -O2 -Wall -Wextra -Werror -Iinclude"
clang $CF src/platform.c tests/devices.c -o build/test-devices -pthread
clang $CF src/platform.c src/block.c tests/block.c -o build/test-block -pthread
clang -std=c11 -O2 -Wall -Wextra -Werror -I"$E" \
    "$E"/mmu.c tests/memory.c -o build/test-memory
clang -std=c11 -O2 -Wall -Wextra -Werror -Iinclude tests/boot-mode.c -o build/test-boot-mode
clang -std=c11 -D_DARWIN_C_SOURCE -O2 -Wall -Wextra -Werror -Iinclude src/lan_switch.c src/net_user.c src/platform.c -pthread -o build/ptolemy-lan
clang -std=c11 -D_DARWIN_C_SOURCE -O2 -Wall -Wextra -Werror tests/lan-switch.c -o build/test-lan-switch
clang -std=c11 -O2 -Wall -Wextra -Werror tests/dsp-game-kind.c -o build/test-dsp-game-kind
# The About window's puzzle: Mars by the Almagest and its plate of one bit (the plain C of guest/agent/about.h).
clang -std=c11 -O2 -Wall -Wextra -Werror tests/about-plate.c -o build/test-about-plate -lm
# CPU model unit tests (G4 system registers, decode coverage, AltiVec runner).
clang -O2 -std=gnu11 -Iepicycle tests/g4-system.c epicycle/interp.c epicycle/mmu.c epicycle/altivec.c -o build/test-g4-system
clang -O2 -std=gnu11 -Iepicycle tests/cpu-7455.c epicycle/interp.c epicycle/mmu.c epicycle/altivec.c -o build/test-cpu-7455
clang -O2 -std=gnu11 -Iepicycle tests/idle-sc-lookbehind.c epicycle/interp.c epicycle/mmu.c epicycle/altivec.c -o build/test-idle-sc-lookbehind
clang -O2 -std=gnu11 -Iepicycle tests/cpu-750-vmx.c epicycle/interp.c epicycle/mmu.c epicycle/altivec.c -o build/test-cpu-750-vmx
clang -std=gnu11 -O2 -Wall -Wextra -Werror -Iinclude tests/disppc.c -o build/test-disppc
clang -std=c11 -O2 -Wall -Wextra -Werror -Iinclude src/dis68k.c tests/dis68k.c -o build/test-dis68k
# The Voodoo Graphics reference (CPU): Astra's fixtures and the coverage property.
clang -std=c11 -O2 -Wall -Wextra -Werror -Iinclude src/voodoo1.c tests/voodoo1.c -o build/test-voodoo1
clang -std=c11 -O2 -Wall -Wextra -Werror -Iinclude src/voodoo1.c tests/voodoo1-fan.c -o build/test-voodoo1-fan
# The Voodoo5 (VSA-100 pair): Astra's host checks.
# PT_VSA_TEXTURE_ORACLE: the texture arithmetic on doubles the model had before the integer path, for pipe and texmath.
for t in core pair of 2d 3d texture overlay cmdfifo cmdfifo-wrap lfb-alias pipe gpu texmath view; do
    clang -std=c11 -O2 -Wall -Wextra -Werror -DPT_VSA_TEXTURE_ORACLE -Iinclude -Isrc tests/vsa100-$t.c src/vsa100*.c \
        -o build/test-vsa100-$t
done
# The 3D scenes once more with the triangles in batches (drawn on the CPU here; on Metal by tools/build-optics.sh).
clang -std=c11 -O2 -Wall -Wextra -Werror -DPT_VSA_GPU=1 -Iinclude -Isrc tests/vsa100-3d.c src/vsa100*.c -o build/test-vsa100-3d-batches
clang -O2 -std=gnu11 -Iepicycle tests/g4-decode-runner.c epicycle/interp.c epicycle/mmu.c epicycle/altivec.c -o build/test-g4-decode
clang -O2 -std=gnu11 -Iepicycle tests/altivec-runner.c epicycle/altivec.c -o build/test-altivec-runner
# The sign of an exact zero from vmaddfp and vnmsubfp, with the interpreter built as the engine builds it.
clang -O2 -std=gnu11 -Iepicycle tests/vnmsubfp-zero.c epicycle/altivec.c -o build/test-vnmsubfp-zero
# The engine with Optics, its tests and the link audit.
# build-optics also runs the host device protocol/sanitizer contracts and device tests (tools/check_S4.py).
sh tools/build-optics.sh
# Linked against build-optics' device library, agent and diagnostics objects.
O=${O:-build/optics}
clang $CF tests/input.c "$O"/dev/libptdevices.a -o build/test-input -pthread
clang $CF tests/agent-transfer.c src/export.c "$O"/dev/agent.o "$O"/diagnostics.o -o build/test-agent-transfer -pthread
if [ "${1-}" = "--test" ]; then
    sh tools/check-nvram.sh
    python3 tests/classic-soak.py
    sh tools/check-leopard-closeout.sh
    if [ "${PT_G5_TESTS:-0}" != 0 ]; then
        sh experimental/g5/tools/check.sh
        sh experimental/g5/tools/check-runtime.sh
        python3 experimental/g5/tools/negative_controls.py
        sh tools/check-g5-core.sh
        python3 tools/check-g5-gpu-wait.py
    fi
    python3 tools/test-optics-contracts.py
    ./build/test-devices
    ./build/test-block
    ./build/test-memory
    ./build/test-input
    ./build/test-boot-mode
    ./build/test-lan-switch build/ptolemy-lan
    ./build/test-dsp-game-kind
    ./build/test-about-plate
    ./build/test-agent-transfer
    ./build/test-g4-system
    ./build/test-cpu-7455
    ./build/test-idle-sc-lookbehind
    ./build/test-cpu-750-vmx
    ./build/test-vnmsubfp-zero
    ./build/test-disppc
    ./build/test-dis68k
    ./build/test-voodoo1
    ./build/test-voodoo1-fan
    for t in core pair of 2d 3d texture overlay cmdfifo cmdfifo-wrap lfb-alias pipe gpu texmath view 3d-batches; do ./build/test-vsa100-$t || exit 1; done
    PYTHONDONTWRITEBYTECODE=1 python3 tests/g4-coverage.py build/test-g4-decode
fi
