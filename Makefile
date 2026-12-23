PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
SRC = $(filter-out %_test.v,$(wildcard src/*.v src/gsadv/*.v))
HEADERS = $(wildcard src/*.h)
PROMPTS = $(wildcard src/prompts/*.txt)
BIN = gsadv
# Embed the version and prompts so they travel with each successful build.
VFLAGS ?= -prod
CFABRIC ?= cfabric
CFABRIC_FLAGS ?= --grow-buffers

all: $(BIN)

$(BIN): $(SRC) $(HEADERS) $(PROMPTS) VERSION Makefile
	@set -e; \
	build_dir=$$(mktemp -d "$(BIN).build.XXXXXX"); \
	trap 'rm -rf "$$build_dir"' 0; \
	trap 'exit 1' HUP INT TERM; \
	v $(VFLAGS) -o "$$build_dir/$(notdir $(BIN))" src; \
	mv -f "$$build_dir/$(notdir $(BIN))" "$(BIN)"

cfabric: $(SRC) $(HEADERS) $(PROMPTS) VERSION Makefile
	@set -e; \
	build_dir=$$(mktemp -d "$(BIN).build.XXXXXX"); \
	trap 'rm -rf "$$build_dir"' 0; \
	trap 'exit 1' HUP INT TERM; \
	$(CFABRIC) $(CFABRIC_FLAGS) --exe -o "$$build_dir/$(notdir $(BIN))" src; \
	mv -f "$$build_dir/$(notdir $(BIN))" "$(BIN)"

install: $(BIN)
	mkdir -p "$(BINDIR)"
	@cd "$(BINDIR)" && if [ "$$(pwd -P)/$(notdir $(BIN))" != "$(abspath $(BIN))" ]; then \
		dest="./$(notdir $(BIN))"; \
		if [ -d "$$dest" ] && [ ! -L "$$dest" ]; then \
			echo "Cannot install over directory: $(BINDIR)/$(notdir $(BIN))" >&2; exit 1; \
		fi; \
		ln -sfn "$(abspath $(BIN))" "$$dest"; \
	fi

uninstall:
	rm -f "$(BINDIR)/$(notdir $(BIN))"

clean:
	rm -f "$(BIN)"

.PHONY: all cfabric install uninstall clean
