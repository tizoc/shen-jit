# Included from the repository root for explicit reference targets only.
REF := $(BUILD)/legacy
.PHONY: legacy bootstrap-c test-legacy test-legacy-jit test-legacy-stress test-san test-x86 measure load-kernel bench-legacy
legacy bootstrap-c: $(REF)/c-shen-jit

$(REF):
	mkdir -p $@

test-legacy: legacy test-legacy-runtime test-legacy-jit $(REF)/test_ops $(REF)/test_kl $(BUILD)/kl/ops.sbc
	cd $(BUILD) && ./legacy/test_ops kl/ops.sbc
	cd $(BUILD) && ./legacy/test_kl stage0 ../tests/kl/eval-cases.kl
	$(call FRAME_TESTS,$(REF)/c-shen-jit)

# Also run runtime_input here to compare with headers omitted from the archive.
.PHONY: test-legacy-shen0
test-legacy-shen0: legacy all bootstrap $(REF)/pack-runtime $(FFI_TEST_LIB)
	python3 -B tests/shen0/runtime/runtime_input.py
	python3 -B tests/shen0/runtime/values.py
	python3 -B tests/shen0/runtime/xxhash.py
	python3 -B tests/shen0/runtime/pack.py
	python3 -B tests/shen0/runtime/cli_parity.py
	python3 -B src/runtime/build.py --checked --reference
	python3 -B tests/shen0/runtime/fragments.py
	python3 -B tests/shen0/runtime/memory_parity.py
	python3 -B tests/shen0/runtime/service_parity.py
	python3 -B tests/shen0/runtime/image_parity.py
	python3 -B tests/shen0/runtime/closed_parity.py
	python3 -B tests/shen0/runtime/jit_parity.py
	python3 -B tests/shen0/runtime/stops.py --rounds 3 $(BUILD)/shen-jit $(REF)/c-shen-jit

# In a full checkout also compare the same inputs against the C launcher.
test-differential: legacy
test-differential: export SHEN_REFERENCE := $(abspath $(BUILD)/legacy/c-shen-jit$(EXE))

test-legacy-stress: $(REF)/test_kl $(BUILD)/stage0/.done
	cd $(BUILD) && ./legacy/test_kl stage0 ../tests/kl/eval-cases.kl --stress

bench-legacy: legacy all $(REF)/collector$(EXE)
	python3 -B tests/shen0/runtime/performance.py --independent --bench-dir "$(BENCH_DIR)"

# SLJIT without its debug checks and verbose output, which made the runtime a
# quarter larger at the same speed. Its compiler struct changes with them, so
# everything that includes its header gets the same flags. test-san and
# test-x86 compile everything with SLJIT's defaults, so its assertions still
# run there.
SLJIT_FLAGS := -DSLJIT_DEBUG=0 -DSLJIT_VERBOSE=0
# MAP_ANON, which glibc hides under -std=c11: without it SLJIT maps /dev/zero
# for its code, which fails where /dev is mounted noexec, as on Ubuntu. Empty,
# as the runtime sources define it, so test-x86, which compiles them
# in one command, sees no redefinition.
SLJIT_SRC_FLAGS := -D_DEFAULT_SOURCE=
RUNTIME_SRC := legacy/runtime/heap.c legacy/runtime/objects.c legacy/runtime/image.c legacy/runtime/closed.c legacy/runtime/prims.c \
               legacy/runtime/reader.c legacy/runtime/loader.c legacy/runtime/jit.c legacy/runtime/dict.c \
               legacy/runtime/profile.c legacy/runtime/ffi.c legacy/runtime/win32.c \
               legacy/runtime/program.c legacy/runtime/isolate.c
RUNTIME_HDR := legacy/runtime/track.h legacy/runtime/delta.h legacy/runtime/value.h legacy/runtime/vm.h legacy/runtime/ops.h legacy/runtime/reader.h legacy/runtime/jit.h legacy/runtime/win32.h legacy/runtime/file.h src/lowerer/stage0.h include/shen.h
SLJIT_OBJ := $(REF)/sljitLir.o
RUNTIME_OBJ := $(patsubst legacy/runtime/%.c,$(REF)/%.o,$(RUNTIME_SRC))

# An image loads only into the build that wrote it.
BUILD_ID = $(shell cat $(RUNTIME_SRC) $(RUNTIME_HDR) | $(SHA256) | cut -c1-16)
$(REF)/c-runtime: legacy/runtime/main.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR) VERSION
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) $(MAIN_FLAGS) -DSJ_VERSION='"$(VERSION)"' -o $@ legacy/runtime/main.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

$(REF)/c-shen-jit.img: $(REF)/c-runtime $(BUILD)/stage0/.done
	$(REF)/c-runtime --stage1 $(BUILD)/stage0 $@

# The executable: the runtime with the image appended, which it reads from the
# end of its own file. On macOS the
# linker's ad-hoc signature still runs, though strict verification
# (codesign --verify) rejects the appended data.
# A new file, not the old one rewritten: macOS caches a signature by file, and kills a
# binary whose contents changed under it.
$(REF)/c-shen-jit: $(REF)/c-runtime $(REF)/c-shen-jit.img
	rm -f $@
	cat $^ > $@
	chmod +x $@
	$(call AS_EXE,$@)

# Link the closed runner in the same order, omitting the closed builder and symbolic loader.
# Only main, prims, jit and image need recompiling. Section collection drops
# the unused image writer. Strip before computing offsets.
ifeq ($(shell uname -s),Darwin)
RUNNER_LDFLAGS := -Wl,-dead_strip
else
RUNNER_LDFLAGS := -Wl,--gc-sections
endif
RUNNER_OBJ := $(filter-out $(REF)/closed.o $(REF)/loader.o,$(RUNTIME_OBJ))
RUNNER_OBJ := $(subst $(REF)/prims.o,$(REF)/prims-runner.o,$(RUNNER_OBJ))
RUNNER_OBJ := $(subst $(REF)/jit.o,$(REF)/jit-runner.o,$(RUNNER_OBJ))
RUNNER_OBJ := $(subst $(REF)/image.o,$(REF)/image-runner.o,$(RUNNER_OBJ))

$(REF)/image-runner.o: CFLAGS += -ffunction-sections -fdata-sections
$(REF)/%-runner.o: legacy/runtime/%.c $(RUNTIME_HDR) Makefile | $(REF)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -DSJ_RUNNER=1 -DSJ_BUILD_ID='"$(BUILD_ID)"' -c $< -o $@

$(REF)/runner: legacy/runtime/main.c $(RUNNER_OBJ) $(SLJIT_OBJ) VERSION Makefile
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) $(MAIN_FLAGS) -DSJ_VERSION='"$(VERSION)"' -DSJ_RUNNER=1 \
	  $(RUNNER_LDFLAGS) -o $@ legacy/runtime/main.c $(RUNNER_OBJ) $(SLJIT_OBJ) $(LDLIBS)

$(REF)/pack-runtime: legacy/tools/pack-runtime.c legacy/runtime/delta.h | $(REF)
	$(CC) $(CFLAGS) -o $@ $<

$(REF)/%.o: legacy/runtime/%.c $(RUNTIME_HDR) | $(REF)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -c $< -o $@

# Switching profiles also changes foreign-library support in the seed.
$(REF)/ffi.o: $(BUILD)/shen0-profile
ifdef STATIC
$(REF)/ffi.o: CFLAGS += -DSHEN_JIT_STATIC
endif

# The build identifier covers every runtime source.
$(REF)/image.o $(REF)/image-runner.o: $(REF)/image.id

# Differential tests compile a Shen/0 launcher for the C build's images.
$(REF)/image.id: $(RUNTIME_SRC) $(RUNTIME_HDR) | $(REF)
	printf '%s' '$(BUILD_ID)' > $@
$(REF)/objects.o: legacy/vendor/xxhash/xxhash.h

$(SLJIT_OBJ): legacy/vendor/sljit/sljit_src/sljitLir.c | $(REF)
	$(CC) -std=c11 -O2 -g -w $(SLJIT_FLAGS) $(SLJIT_SRC_FLAGS) -c $< -o $@

.PHONY: test-legacy-runtime
$(REF)/test_runtime: legacy/tests/test_runtime.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ legacy/tests/test_runtime.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

$(REF)/test_jit: legacy/tests/test_jit.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ legacy/tests/test_jit.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

test-legacy-jit: $(REF)/test_jit $(BUILD)/bench/programs.sbc
	cd $(BUILD) && ./legacy/test_jit bench/programs.sbc

$(REF)/test_ops: legacy/tests/test_ops.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ legacy/tests/test_ops.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

$(REF)/test_kl: legacy/tests/test_kl.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ legacy/tests/test_kl.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

measure: $(REF)/test_jit $(BUILD)/bench/programs.sbc
	cd $(BUILD) && ./legacy/test_jit bench/programs.sbc --measure

ifeq ($(OS),Windows_NT)
$(REF)/test_win_heap.exe: legacy/tests/test_win_heap.c $(REF)/win32.o legacy/runtime/win32.h
	$(CC) $(CFLAGS) -o $@ legacy/tests/test_win_heap.c $(REF)/win32.o $(LDLIBS)

.PHONY: test-legacy-win-heap
test-legacy-win-heap: $(REF)/test_win_heap.exe
	./$<

test-legacy: test-legacy-win-heap
endif

test-legacy-runtime: $(REF)/test_runtime
	cd $(BUILD) && ./legacy/test_runtime

# The same tests under AddressSanitizer and UndefinedBehaviorSanitizer, and as
# x86-64 code (under Rosetta on Apple silicon).
SAN_FLAGS := -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer
TESTS := test_runtime test_jit test_ops test_kl
TEST_ARGS_test_runtime :=
TEST_ARGS_test_jit := bench/programs.sbc
TEST_ARGS_test_ops := kl/ops.sbc
TEST_ARGS_test_kl := stage0 ../tests/kl/eval-cases.kl

# Share instrumented objects across the four test drivers and the executable.
# Keep them separate from release objects, including SLJIT with assertions on.
SAN_OBJ := $(RUNTIME_OBJ:.o=-san.o) $(REF)/sljitLir-san.o
$(REF)/%-san.o: legacy/runtime/%.c $(RUNTIME_HDR) Makefile | $(REF)
	$(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -c $< -o $@

$(REF)/image-san.o: $(RUNTIME_SRC)
$(REF)/objects-san.o: legacy/vendor/xxhash/xxhash.h
$(REF)/sljitLir-san.o: legacy/vendor/sljit/sljit_src/sljitLir.c Makefile | $(REF)
	$(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -c $< -o $@

test-san: $(SAN_OBJ) $(BUILD)/bench/programs.sbc $(BUILD)/kl/ops.sbc $(BUILD)/stage0/.done $(FFI_TEST_LIB) | $(REF)
	for t in $(TESTS); do \
	  $(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -o $(REF)/$$t-san legacy/tests/$$t.c $(SAN_OBJ) $(LDLIBS) || exit 1; done
	cd $(BUILD) && ./legacy/test_runtime-san && ./legacy/test_jit-san $(TEST_ARGS_test_jit) && ./legacy/test_ops-san $(TEST_ARGS_test_ops) && ./legacy/test_kl-san $(TEST_ARGS_test_kl)
	$(CC) $(SAN_FLAGS) $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -DSJ_VERSION='"$(VERSION)"' -o $(REF)/shen-jit-san legacy/runtime/main.c $(SAN_OBJ) $(LDLIBS)
	cd $(BUILD) && ./legacy/shen-jit-san --stage1 stage0 legacy/shen-jit-san.img && \
	  $(call FFI_SUITES,ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=legacy/shen-jit-san.img ./legacy/shen-jit-san)
	cd $(BUILD) && ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=legacy/shen-jit-san.img \
	  ./legacy/shen-jit-san eval -l ../tests/isolates.shen | $(FFI_RESULT)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(REF)/shen-jit-san.img) \
	  $(REF)/shen-jit-san eval -l tests/typed.shen | $(FFI_RESULT)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(REF)/shen-jit-san.img) \
	  sh tests/closed.sh $(abspath $(REF)/shen-jit-san$(EXE)) $(abspath $(FFI_TEST_LIB)) legacy
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(REF)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/curl.sh $(REF)/shen-jit-san$(EXE)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(REF)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/fs.sh $(REF)/shen-jit-san$(EXE)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(REF)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/process.sh $(REF)/shen-jit-san$(EXE)
	ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 SHEN_JIT_IMAGE=$(abspath $(REF)/shen-jit-san.img) \
	  CC="$(CC)" CFLAGS="$(SAN_FLAGS)" sh tests/tree_sitter.sh $(REF)/shen-jit-san$(EXE)

test-x86: $(BUILD)/bench/programs.sbc $(BUILD)/kl/ops.sbc $(BUILD)/stage0/.done | $(REF)
	for t in $(TESTS); do \
	  $(CC) -arch x86_64 -std=c11 -O2 -w $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -o $(REF)/$$t-x86 legacy/tests/$$t.c $(RUNTIME_SRC) legacy/vendor/sljit/sljit_src/sljitLir.c $(LDLIBS) || exit 1; done
	cd $(BUILD) && ./legacy/test_runtime-x86 && ./legacy/test_jit-x86 $(TEST_ARGS_test_jit) && ./legacy/test_ops-x86 $(TEST_ARGS_test_ops) && ./legacy/test_kl-x86 $(TEST_ARGS_test_kl)
	$(CC) -arch x86_64 -std=c11 -O2 -w $(SLJIT_SRC_FLAGS) -DSJ_BUILD_ID='"$(BUILD_ID)"' -DSJ_VERSION='"$(VERSION)"' -o $(REF)/shen-jit-x86 legacy/runtime/main.c $(RUNTIME_SRC) legacy/vendor/sljit/sljit_src/sljitLir.c $(LDLIBS)
	$(CC) -arch x86_64 -arch arm64 -std=c11 -O1 -w -Iinclude -shared -o $(FFI_TEST_LIB) tests/ffi_lib.c
	cd $(BUILD) && ./legacy/shen-jit-x86 --stage1 stage0 legacy/shen-jit-x86.img && \
	  $(call FFI_SUITES,SHEN_JIT_IMAGE=legacy/shen-jit-x86.img ./legacy/shen-jit-x86)
	SHEN_JIT_IMAGE=$(abspath $(REF)/shen-jit-x86.img) $(REF)/shen-jit-x86 eval -l tests/typed.shen | $(FFI_RESULT)

$(REF)/load_kernel: legacy/tests/load_kernel.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(RUNTIME_HDR)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -o $@ legacy/tests/load_kernel.c $(RUNTIME_OBJ) $(SLJIT_OBJ) $(LDLIBS)

# Loads the lowerer's stage 0 output and checks an image round trip.
load-kernel: $(REF)/load_kernel $(REF)/c-shen-jit.img
	cd $(BUILD) && ./legacy/load_kernel stage0/*.sbc && cmp kernel-code.img kernel-code2.img && echo "image round trip identical"
	cd $(BUILD) && ./legacy/load_kernel --image legacy/c-shen-jit.img && cmp legacy/c-shen-jit.img image2.img && echo "kernel-scale image round trip identical"

$(REF)/collector$(EXE): legacy/tests/collector.c $(RUNTIME_OBJ) $(SLJIT_OBJ)
	$(CC) $(CFLAGS) $(SLJIT_FLAGS) -Ilegacy/runtime -o $@ $^ $(LDLIBS)

.PHONY: check-legacy-roots
check-legacy-roots: $(BUILD)/shen-jit
	CC="$(CC)" sh tools/check-roots.sh $(SHEN_JIT) legacy
