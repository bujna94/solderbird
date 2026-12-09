# Build stepconvert against Homebrew's OpenCascade (brew install opencascade).
#
#   make            build ./build/stepconvert
#   make clean      remove build output
#
# Override OCCT_PREFIX to use another OpenCascade installation (7.8 or newer).

OCCT_PREFIX ?= $(shell brew --prefix opencascade 2>/dev/null)
ifeq ($(OCCT_PREFIX),)
$(error OpenCascade not found. Install it with `brew install opencascade` or set OCCT_PREFIX)
endif

CXX      ?= clang++
CXXFLAGS ?= -O2
CXXFLAGS += -std=c++17 -Wall -Wextra -Wno-unused-parameter -isystem $(OCCT_PREFIX)/include/opencascade
LDFLAGS  += -L$(OCCT_PREFIX)/lib -Wl,-rpath,$(OCCT_PREFIX)/lib
LDLIBS   += -lTKDESTEP -lTKDE -lTKXSBase -lTKRWMesh -lTKXCAF -lTKVCAF -lTKV3d -lTKService -lTKCAF -lTKLCAF \
            -lTKCDF -lTKMesh -lTKTopAlgo -lTKGeomAlgo -lTKBRep -lTKGeomBase -lTKG3d -lTKG2d -lTKMath -lTKernel

BUILD := build
BIN   := $(BUILD)/stepconvert

all: $(BIN)

$(BIN): stepconvert.cpp Makefile
	@mkdir -p $(BUILD)
	$(CXX) $(CXXFLAGS) stepconvert.cpp -o $@ $(LDFLAGS) $(LDLIBS)

clean:
	rm -rf $(BUILD)

.PHONY: all clean
