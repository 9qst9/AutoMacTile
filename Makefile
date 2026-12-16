SWIFTC := $(shell [ -x /usr/bin/swiftc ] && echo /usr/bin/swiftc || which swiftc)
SOURCES := src/Layout.swift src/Animator.swift src/Config.swift src/MacOS.swift src/WM.swift src/Main.swift
FLAGS := -O -whole-module-optimization -parse-as-library -framework AppKit -framework ApplicationServices -framework Carbon -framework CoreGraphics

.PHONY: build test check clean

build: automactile

automactile: $(SOURCES)
	$(SWIFTC) $(FLAGS) -o $@ $(SOURCES)

test: automactile
	./automactile --self-test

check: automactile
	./automactile --check

clean:
	rm -f automactile
