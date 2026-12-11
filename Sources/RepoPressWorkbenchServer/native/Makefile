# Optional macOS Node-API module. Headers come with the Node binary distribution.
NODE ?= node
ARCH := $(shell "$(NODE)" -p 'process.arch')
NODE_INCLUDE ?= $(shell "$(NODE)" -p 'require("node:path").resolve(process.execPath, "../../include/node")')
DARWIN_ARCH := $(if $(filter x64,$(ARCH)),x86_64,$(ARCH))
TARGET := .build/$(ARCH)/directory-attributes.node

$(TARGET): directory-attributes.c open-batch.c checked-header.c Makefile
	@mkdir -p "$(@D)"
	@set -e; tmp="$@.$$$$"; trap 'rm -f "$$tmp"' EXIT; \
	$(CC) -std=c11 -O2 -Wall -Wextra -Werror -arch $(DARWIN_ARCH) -I"$(NODE_INCLUDE)" \
	  -bundle -undefined dynamic_lookup $(filter %.c,$^) -o "$$tmp"; mv -f "$$tmp" "$@"
