# Builds libchoverwin.a from the sources one folder up and runs the tests. `make CC=clang` for clang.
SRC_DIR := ..
CC ?= cc
LIBS :=
PKGS := libcurl libjpeg libpng libwebp x11 xfixes xcomposite freetype2 fontconfig tesseract atspi-2 gobject-2.0 xcb
CFLAGS ?= -std=c11 -O1 -g -Wall -Wextra -fno-omit-frame-pointer
SAN ?= -fsanitize=address,undefined
LDFLAGS ?= -fuse-ld=bfd  # Swift's clang defaults to gold, which warns about ASan symbols
CPPFLAGS += -I$(SRC_DIR)/include $(if $(PKGS),$(shell pkg-config --cflags $(PKGS)))
LDLIBS += $(if $(PKGS),$(shell pkg-config --libs $(PKGS))) $(LIBS) -lpthread -lm

SOURCES := $(wildcard $(SRC_DIR)/*.c)
OBJECTS := $(patsubst $(SRC_DIR)/%.c,build/%.o,$(SOURCES))
TESTS := $(patsubst %.c,build/%,$(wildcard test_*.c))

all: build/libchoverwin.a $(TESTS)

build/%.o: $(SRC_DIR)/%.c $(wildcard $(SRC_DIR)/*.h) | build
	$(CC) $(CPPFLAGS) $(CFLAGS) $(SAN) -c $< -o $@

build/libchoverwin.a: $(OBJECTS)
	ar rcs $@ $^

build/test_%: test_%.c build/libchoverwin.a | build
	$(CC) $(CPPFLAGS) $(CFLAGS) $(SAN) $(LDFLAGS) $< build/libchoverwin.a $(LDLIBS) -o $@

build:
	mkdir -p build

check: all
	./run.sh

clean:
	rm -rf build

.PHONY: all check clean
