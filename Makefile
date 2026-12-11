#==============================================================================
# NakedCore — Formally Verifiable Bare-Metal Infrastructure Framework
# Developer & CI Command Interface (Phase 1 x86_64 + Phase 2 aarch64)
#==============================================================================

SHELL := /bin/bash

GNAT_NATIVE_BIN  := $(shell find "$(HOME)/.local/share/alire/toolchains" -maxdepth 1 -name "gnat_native*" 2>/dev/null | sort | tail -n 1)/bin
GNAT_X86_BIN     := $(shell find "$(HOME)/.local/share/alire/toolchains" -maxdepth 1 -name "gnat_x86_64_elf*" 2>/dev/null | sort | tail -n 1)/bin
GNAT_AARCH64_BIN := $(shell find "$(HOME)/.local/share/alire/toolchains" -maxdepth 1 -name "gnat_aarch64_elf*" 2>/dev/null | sort | tail -n 1)/bin
GPRBUILD_BIN     := $(shell find "$(HOME)/.local/share/alire/toolchains" -maxdepth 1 -name "gprbuild*" 2>/dev/null | sort | tail -n 1)/bin
GNATPROVE_BIN    := $(shell find "$(HOME)/.local/share/alire/releases" "$(HOME)/.alire" -maxdepth 2 -name "gnatprove*" -type d 2>/dev/null | sort | tail -n 1)/bin
TLA_JAR          ?= $(shell if [ -f "$(HOME)/Downloads/tla2tools.jar" ]; then echo "$(HOME)/Downloads/tla2tools.jar"; elif [ -f "$(HOME)/tla-cache/tla2tools.jar" ]; then echo "$(HOME)/tla-cache/tla2tools.jar"; else echo "tla2tools.jar"; fi)

TOOL_PATH := $(GNATPROVE_BIN):$(GNAT_NATIVE_BIN):$(GNAT_X86_BIN):$(GNAT_AARCH64_BIN):$(GPRBUILD_BIN):$(HOME)/.alire/bin:$(PATH)
RUN_ENV   := PATH="$(TOOL_PATH)"
ifeq ($(shell uname -s),Darwin)
RUN_ENV   := MACOSX_DEPLOYMENT_TARGET=15.0 PATH="$(TOOL_PATH)"
endif

SPARK_UNITS := \
	nakedcore-memory-arena.adb \
	nakedcore-memory-page_tables.adb \
	nakedcore-memory-pools.adb \
	nakedcore-memory-pages.adb \
	nakedcore-synchronization-rings.adb \
	nakedcore-scheduling.adb \
	nakedcore-drivers-virtio-split_ring.adb \
	nakedcore-networking.adb \
	nakedcore-networking-ethernet.adb \
	nakedcore-networking-arp.adb \
	nakedcore-networking-ipv4.adb \
	nakedcore-networking-udp.adb \
	nakedcore-networking-tcp.adb \
	nakedcore-networking-stack.adb \
	nakedcore-storage.adb \
	nakedcore-security.adb \
	nakedcore-tenancy.adb \
	nakedcore-observability.adb

TLA_SPECS := \
	MulticoreStartup.tla \
	ConcurrentRingAndOwnership.tla \
	DMADescriptorLifecycle.tla \
	SchedulerAndTenancy.tla

.PHONY: all setup rts build build-x86_64 build-aarch64 image run run-aarch64 prove flow model-check test test-qemu test-qemu-x86_64 test-qemu-aarch64 verify-modularity verify-reproducible benchmark clean

all: build test prove model-check test-qemu

setup:
	@echo "[SETUP] Verifying Bare-Metal (x86_64 + aarch64), Native, Proof, QEMU & TLA+ Toolchains..."
	@$(RUN_ENV) x86_64-elf-gcc --version | head -n 1
	@if $(RUN_ENV) command -v aarch64-elf-gcc >/dev/null 2>&1; then $(RUN_ENV) aarch64-elf-gcc --version | head -n 1; fi
	@$(RUN_ENV) gprbuild --version | head -n 1
	@$(RUN_ENV) gnatprove --version | head -n 1
	@$(RUN_ENV) qemu-system-x86_64 --version | head -n 1
	@if command -v qemu-system-aarch64 >/dev/null 2>&1; then qemu-system-aarch64 --version | head -n 1; fi
	@$(RUN_ENV) java -version 2>&1 | head -n 1
	@test -f "$(TLA_JAR)" && echo "TLA+ TLC JAR: $(TLA_JAR)"
	@$(RUN_ENV) ./tools/build_rts.sh all

rts:
	$(RUN_ENV) ./tools/build_rts.sh all

build-x86_64:
	$(RUN_ENV) ./tools/build_rts.sh x86_64
	./tools/build_image.sh examples/hello/hello.gpr no -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=minimal
	./tools/build_image.sh examples/memory/memory.gpr no -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=minimal -XNC_MOD_MEMORY=true
	./tools/build_image.sh examples/multicore/multicore.gpr no -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=multicore -XNC_MOD_MULTICORE=true -XNC_MOD_SCHEDULING=true
	./tools/build_image.sh examples/udp_echo/udp_echo.gpr no -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=networked -XNC_MOD_NETWORKING=true
	./tools/build_image.sh examples/tcp_echo/tcp_echo.gpr no -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=networked -XNC_MOD_NETWORKING=true
	./tools/build_image.sh examples/http_server/http_server.gpr no -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=multicore -XNC_MOD_MEMORY=true -XNC_MOD_MULTICORE=true -XNC_MOD_NETWORKING=true -XNC_MOD_OBSERVABILITY=true
	./tools/build_image.sh examples/template/app_template.gpr no -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=minimal

build-aarch64:
	$(RUN_ENV) ./tools/build_rts.sh aarch64
	./tools/build_image.sh examples/hello/hello.gpr yes -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=minimal
	./tools/build_image.sh examples/memory/memory.gpr no -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=minimal -XNC_MOD_MEMORY=true
	./tools/build_image.sh examples/multicore/multicore.gpr no -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=multicore -XNC_MOD_MULTICORE=true -XNC_MOD_SCHEDULING=true
	./tools/build_image.sh examples/udp_echo/udp_echo.gpr no -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=networked -XNC_MOD_NETWORKING=true
	./tools/build_image.sh examples/tcp_echo/tcp_echo.gpr no -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=networked -XNC_MOD_NETWORKING=true
	./tools/build_image.sh examples/http_server/http_server.gpr yes -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=multicore -XNC_MOD_MEMORY=true -XNC_MOD_MULTICORE=true -XNC_MOD_NETWORKING=true -XNC_MOD_OBSERVABILITY=true
	./tools/build_image.sh examples/template/app_template.gpr no -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=minimal

build: build-x86_64
	@if $(RUN_ENV) command -v aarch64-elf-gcc >/dev/null 2>&1; then $(MAKE) build-aarch64; fi

image: rts
	./tools/build_image.sh examples/hello/hello.gpr yes -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=minimal
	./tools/build_image.sh examples/http_server/http_server.gpr yes -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=multicore -XNC_MOD_MEMORY=true -XNC_MOD_MULTICORE=true -XNC_MOD_NETWORKING=true -XNC_MOD_OBSERVABILITY=true
	@if $(RUN_ENV) command -v aarch64-elf-gcc >/dev/null 2>&1; then \
		./tools/build_image.sh examples/hello/hello.gpr yes -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=minimal; \
		./tools/build_image.sh examples/http_server/http_server.gpr yes -XNAKEDCORE_ARCH=aarch64 -XNAKEDCORE_PROFILE=multicore -XNC_MOD_MEMORY=true -XNC_MOD_MULTICORE=true -XNC_MOD_NETWORKING=true -XNC_MOD_OBSERVABILITY=true; \
	fi

run: build-x86_64
	qemu-system-x86_64 -machine pc -cpu qemu64 -smp 1 -m 128M \
		-kernel build/examples/hello/hello.elf \
		-device isa-debug-exit,iobase=0xf4,iosize=0x04 \
		-display none -serial stdio -monitor none -no-reboot || test $$? -eq 1

run-aarch64: build-aarch64
	qemu-system-aarch64 -M virt -cpu cortex-a57 -smp 1 -m 128M \
		-kernel build/aarch64/examples/hello/hello.elf \
		-display none -serial stdio -monitor none -no-reboot

flow:
	$(RUN_ENV) gnatprove -P verification/spark/nakedcore_spark.gpr --mode=flow -j0 --report=fail -u $(SPARK_UNITS)

prove:
	$(RUN_ENV) gnatprove -P verification/spark/nakedcore_spark.gpr -j0 --report=fail -u $(SPARK_UNITS)
	@head -n 30 verification/spark/obj/gnatprove/gnatprove.out
	@awk '/^Total/ { if ($$NF != ".") { print "ERROR: Unproved VCs remain!"; exit 1 } }' verification/spark/obj/gnatprove/gnatprove.out
	@echo "[SPARK PROOF PASS] 100% of VCs proved (zero unproved)."

model-check:
	@cd verification/tla && for spec in $(TLA_SPECS); do \
		echo "=== TLC: $$spec ==="; \
		$(RUN_ENV) java -XX:+UseParallelGC -cp "$(TLA_JAR)" tlc2.TLC -workers auto -cleanup "$$spec"; \
	done

test:
	$(RUN_ENV) gprbuild -p -P tests/nakedcore_host_tests.gpr -j0
	./build/host_tests/bin/test_unit_suite
	./build/host_tests/bin/test_property_suite
	./build/host_tests/bin/test_fuzz_parsers
	./build/host_tests/bin/test_fault_injection

test-qemu-x86_64: build-x86_64
	./tools/build_image.sh examples/hello/hello.gpr yes -XNAKEDCORE_ARCH=x86_64 -XNAKEDCORE_PROFILE=minimal
	python3 tests/integration/test_qemu_suite.py --arch x86_64

test-qemu-aarch64: build-aarch64
	python3 tests/integration/test_qemu_suite.py --arch aarch64

test-qemu: build image
	python3 tests/integration/test_qemu_suite.py --arch all
	python3 tests/integration/verify_modularity.py

verify-modularity: build
	python3 tests/integration/verify_modularity.py

verify-reproducible:
	python3 tests/integration/verify_modularity.py --repro

benchmark: build
	python3 benchmarks/run_benchmarks.py

clean:
	rm -rf build verification/spark/obj verification/tla/states
