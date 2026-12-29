TARGET := build/ComicViewer
NX := $(DEVKITPRO)/libnx
PORTS := $(DEVKITPRO)/portlibs/switch
DEVKITA64 ?= $(DEVKITPRO)/devkitA64
CXX := $(DEVKITA64)/bin/aarch64-none-elf-g++
TOOLS := $(DEVKITPRO)/tools/bin
FLAGS := -march=armv8-a+crc+crypto -mtune=cortex-a57 -mtp=soft -fPIE -D__SWITCH__

all: $(TARGET).nro

build:
	mkdir -p $@

$(TARGET).elf: $(wildcard source/*.cpp source/*.hpp) Makefile | build
	$(CXX) $(FLAGS) -std=c++17 -O2 -Wall -Wextra -Werror -isystem $(NX)/include -isystem $(PORTS)/include -isystem $(PORTS)/include/freetype2 -specs=$(NX)/switch.specs source/*.cpp -L$(PORTS)/lib -L$(NX)/lib -lturbojpeg -Wl,--start-group -lfreetype -lharfbuzz -Wl,--end-group -lpng -lbz2 -lz -ljson-c -lmbedtls -lmbedx509 -lmbedcrypto -lnx -o $@

$(TARGET).nacp: Makefile | build
	$(TOOLS)/nacptool --create "Comic Viewer" "buranko-kun" "0.7.0" $@

$(TARGET).nro: $(TARGET).elf $(TARGET).nacp
	$(TOOLS)/elf2nro $< $@ --nacp=$(TARGET).nacp

.PHONY: all
