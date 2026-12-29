TARGET := build/ComicViewer
NX := $(DEVKITPRO)/libnx
DEVKITA64 ?= $(DEVKITPRO)/devkitA64
CXX := $(DEVKITA64)/bin/aarch64-none-elf-g++
TOOLS := $(DEVKITPRO)/tools/bin
FLAGS := -march=armv8-a+crc+crypto -mtune=cortex-a57 -mtp=soft -fPIE -D__SWITCH__

all: $(TARGET).nro

build:
	mkdir -p $@

$(TARGET).elf: source/main.cpp source/menu.hpp Makefile | build
	$(CXX) $(FLAGS) -std=c++17 -O2 -Wall -Wextra -Werror -isystem $(NX)/include -specs=$(NX)/switch.specs $< -L$(NX)/lib -lnx -o $@

$(TARGET).nacp: Makefile | build
	$(TOOLS)/nacptool --create "Comic Viewer" "buranko-kun" "0.1.0" $@

$(TARGET).nro: $(TARGET).elf $(TARGET).nacp
	$(TOOLS)/elf2nro $< $@ --nacp=$(TARGET).nacp

.PHONY: all
