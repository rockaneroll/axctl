PREFIX ?= /usr/local
BIN := .build/axctl

.PHONY: build release install uninstall test check clean

build:
	./scripts/build.sh

release:
	./scripts/build.sh release

install: release
	install -d $(PREFIX)/bin
	install -m 755 $(BIN) $(PREFIX)/bin/axctl

uninstall:
	rm -f $(PREFIX)/bin/axctl

test:
	./Tests/run_tests.sh

check:
	./scripts/check.sh

clean:
	rm -rf .build
